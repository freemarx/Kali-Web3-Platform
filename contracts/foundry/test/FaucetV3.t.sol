// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {FaucetV3} from "../src/FaucetV3.sol";

/// Reverts on any incoming ETH.
contract RejectingReceiver {
    receive() external payable {
        revert("no ETH");
    }
}

/// Tries to claim again from inside its receive hook.
contract ReentrantReceiver {
    receive() external payable {
        FaucetV3(payable(msg.sender)).claim();
    }
}

/// A contract that claims on someone's behalf (the batch-bot pattern).
contract ClaimProxy {
    function doClaim(FaucetV3 faucet) external {
        faucet.claim();
    }

    receive() external payable {}
}

contract FaucetV3Test is Test {
    FaucetV3 internal faucet;

    address internal owner = makeAddr("owner");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    address internal signerAddr;
    uint256 internal signerKey;

    event FaucetFunded(address indexed funder, uint256 amount);
    event ETHClaimed(address indexed claimant, uint256 amount);
    event ClaimAmountChanged(uint256 oldAmount, uint256 newAmount);
    event DailyCapChanged(uint256 oldCap, uint256 newCap);
    event SignerChanged(address indexed oldSigner, address indexed newSigner);
    event Paused(address indexed account);
    event Unpaused(address indexed account);
    event Withdrawn(address indexed recipient, uint256 amount);
    event RelayerSet(address indexed relayer, bool allowed);
    event RelayedClaim(address indexed relayer, address indexed recipient);

    address internal relayer = makeAddr("relayer");

    function setUp() public {
        vm.warp(1_800_000_000); // a realistic timestamp
        vm.prank(owner);
        faucet = new FaucetV3();
        vm.deal(address(faucet), 1 ether);
        (signerAddr, signerKey) = makeAddrAndKey("backend-signer");
    }

    // ─── helpers ─────────────────────────────────────────────────

    function _claimAs(address who) internal {
        vm.prank(who, who); // msg.sender and tx.origin
        faucet.claim();
    }

    function _sign(address claimant, uint256 nonce, uint256 deadline, uint256 key)
        internal
        view
        returns (bytes memory)
    {
        bytes32 structHash = keccak256(abi.encode(faucet.CLAIM_TYPEHASH(), claimant, nonce, deadline));
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", faucet.DOMAIN_SEPARATOR(), structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        return abi.encodePacked(r, s, v);
    }

    function _enableSigner() internal {
        vm.prank(owner);
        faucet.setSigner(signerAddr);
    }

    // ─── initial state ───────────────────────────────────────────

    function testInitialState() public view {
        assertEq(faucet.owner(), owner);
        assertEq(faucet.claimAmount(), 0.01 ether);
        assertEq(faucet.dailyCap(), 20);
        assertEq(faucet.signer(), address(0));
        assertFalse(faucet.paused());
        assertEq(faucet.claimsRemainingToday(), 20);
        assertEq(faucet.nextClaimAt(alice), 0);
    }

    function testReceiveEmitsFunded() public {
        vm.deal(bob, 1 ether);
        vm.expectEmit(true, false, false, true);
        emit FaucetFunded(bob, 0.3 ether);
        vm.prank(bob);
        (bool ok,) = address(faucet).call{value: 0.3 ether}("");
        assertTrue(ok);
        assertEq(address(faucet).balance, 1.3 ether);
    }

    // ─── basic claim (v1 behaviour) ──────────────────────────────

    function testClaimTransfersAndRecords() public {
        vm.expectEmit(true, false, false, true);
        emit ETHClaimed(alice, 0.01 ether);
        _claimAs(alice);

        assertEq(alice.balance, 0.01 ether);
        assertEq(address(faucet).balance, 0.99 ether);
        assertTrue(faucet.hasClaimed(alice));
        assertEq(faucet.lastClaimAt(alice), block.timestamp);
        assertEq(faucet.nextClaimAt(alice), block.timestamp + 24 hours);
        assertEq(faucet.claimsToday(), 1);
        assertEq(faucet.claimsRemainingToday(), 19);
    }

    function testSecondClaimRevertsDuringCooldown() public {
        _claimAs(alice);
        uint256 availableAt = block.timestamp + 24 hours;
        vm.warp(block.timestamp + 24 hours - 1);
        vm.expectRevert(abi.encodeWithSelector(FaucetV3.CooldownActive.selector, availableAt));
        _claimAs(alice);
    }

    function testClaimAgainAfterCooldown() public {
        _claimAs(alice);
        vm.warp(block.timestamp + 24 hours);
        _claimAs(alice);
        assertEq(alice.balance, 0.02 ether);
    }

    function testFirstClaimAtTimestampZeroEnforcesCooldown() public {
        vm.warp(0);
        _claimAs(alice);
        vm.expectRevert(abi.encodeWithSelector(FaucetV3.CooldownActive.selector, 24 hours));
        _claimAs(alice);
    }

    function testDifferentUsersCanClaim() public {
        _claimAs(alice);
        _claimAs(bob);
        assertEq(alice.balance, 0.01 ether);
        assertEq(bob.balance, 0.01 ether);
    }

    function testClaimRevertsWhenPaused() public {
        vm.prank(owner);
        faucet.pause();
        vm.expectRevert(FaucetV3.FaucetPaused.selector);
        _claimAs(alice);
    }

    function testClaimRevertsWhenFaucetEmpty() public {
        vm.deal(address(faucet), 0.001 ether);
        vm.expectRevert(FaucetV3.InsufficientBalance.selector);
        _claimAs(alice);
    }

    function testTransferFailureDoesNotConsumeCooldownOrCap() public {
        address rejecting = makeAddr("rejecting-eoa");
        vm.etch(rejecting, address(new RejectingReceiver()).code);

        vm.expectRevert(FaucetV3.TransferFailed.selector);
        _claimAs(rejecting);

        assertFalse(faucet.hasClaimed(rejecting));
        assertEq(faucet.claimsToday(), 0);
        assertEq(address(faucet).balance, 1 ether);
    }

    function testReentrantClaimIsBlocked() public {
        // An EOA with delegated code (EIP-7702 style) that re-enters on receive.
        address attacker = makeAddr("reentrant-eoa");
        vm.etch(attacker, address(new ReentrantReceiver()).code);

        vm.expectRevert(FaucetV3.TransferFailed.selector);
        _claimAs(attacker);

        assertEq(attacker.balance, 0);
        assertEq(address(faucet).balance, 1 ether);
    }

    // ─── anti-bot: EOA only ──────────────────────────────────────

    function testContractCallerIsRejected() public {
        ClaimProxy proxy = new ClaimProxy();
        vm.prank(alice, alice); // tx.origin = alice, msg.sender at faucet = proxy
        vm.expectRevert(FaucetV3.ContractCallerNotAllowed.selector);
        proxy.doClaim(faucet);
    }

    // ─── anti-bot: daily cap ─────────────────────────────────────

    function testDailyCapStopsClaims() public {
        vm.prank(owner);
        faucet.setDailyCap(3);

        for (uint256 i; i < 3; i++) {
            _claimAs(makeAddr(string(abi.encode("user", i))));
        }
        assertEq(faucet.claimsRemainingToday(), 0);

        uint256 resetsAt = (block.timestamp / 1 days + 1) * 1 days;
        vm.expectRevert(abi.encodeWithSelector(FaucetV3.DailyCapReached.selector, resetsAt));
        _claimAs(alice);
    }

    function testDailyCapResetsNextDay() public {
        vm.prank(owner);
        faucet.setDailyCap(1);
        _claimAs(alice);

        vm.expectRevert();
        _claimAs(bob);

        uint256 nextDay = (block.timestamp / 1 days + 1) * 1 days;
        vm.warp(nextDay);
        assertEq(faucet.claimsRemainingToday(), 1);
        _claimAs(bob);
        assertEq(bob.balance, 0.01 ether);
        assertEq(faucet.claimsToday(), 1);
    }

    function testLoweringCapBelowTodaysClaims() public {
        _claimAs(alice);
        _claimAs(bob);
        vm.prank(owner);
        faucet.setDailyCap(1);
        assertEq(faucet.claimsRemainingToday(), 0);
        vm.expectRevert();
        _claimAs(makeAddr("carol"));
    }

    function testSetDailyCap() public {
        vm.expectEmit(false, false, false, true);
        emit DailyCapChanged(20, 50);
        vm.prank(owner);
        faucet.setDailyCap(50);
        assertEq(faucet.dailyCap(), 50);
    }

    function testSetDailyCapBounds() public {
        vm.startPrank(owner);
        vm.expectRevert(FaucetV3.InvalidAmount.selector);
        faucet.setDailyCap(0);
        vm.expectRevert(FaucetV3.InvalidAmount.selector);
        faucet.setDailyCap(1001);
        faucet.setDailyCap(1000);
        vm.stopPrank();
        assertEq(faucet.dailyCap(), 1000);
    }

    function testNonOwnerCannotSetDailyCap() public {
        vm.prank(alice);
        vm.expectRevert(FaucetV3.NotOwner.selector);
        faucet.setDailyCap(5);
    }

    // ─── anti-bot: signature gate ────────────────────────────────

    function testOpenClaimBlockedWhenSignerSet() public {
        _enableSigner();
        vm.expectRevert(FaucetV3.SignatureRequired.selector);
        _claimAs(alice);
    }

    function testClaimWithValidSignature() public {
        _enableSigner();
        uint256 deadline = block.timestamp + 10 minutes;
        bytes memory sig = _sign(alice, 0, deadline, signerKey);

        vm.prank(alice, alice);
        faucet.claimWithSignature(deadline, sig);

        assertEq(alice.balance, 0.01 ether);
        assertEq(faucet.nonces(alice), 1);
    }

    function testSignatureFromWrongKeyRejected() public {
        _enableSigner();
        (, uint256 wrongKey) = makeAddrAndKey("not-the-signer");
        uint256 deadline = block.timestamp + 10 minutes;
        bytes memory sig = _sign(alice, 0, deadline, wrongKey);

        vm.prank(alice, alice);
        vm.expectRevert(FaucetV3.InvalidSignature.selector);
        faucet.claimWithSignature(deadline, sig);
    }

    function testSignatureForAnotherClaimantRejected() public {
        _enableSigner();
        uint256 deadline = block.timestamp + 10 minutes;
        bytes memory sigForAlice = _sign(alice, 0, deadline, signerKey);

        vm.prank(bob, bob);
        vm.expectRevert(FaucetV3.InvalidSignature.selector);
        faucet.claimWithSignature(deadline, sigForAlice);
    }

    function testExpiredSignatureRejected() public {
        _enableSigner();
        uint256 deadline = block.timestamp + 10 minutes;
        bytes memory sig = _sign(alice, 0, deadline, signerKey);

        vm.warp(deadline + 1);
        vm.prank(alice, alice);
        vm.expectRevert(abi.encodeWithSelector(FaucetV3.SignatureExpired.selector, deadline));
        faucet.claimWithSignature(deadline, sig);
    }

    function testSignatureCannotBeReplayed() public {
        _enableSigner();
        uint256 deadline = block.timestamp + 30 days;
        bytes memory sig = _sign(alice, 0, deadline, signerKey);

        vm.prank(alice, alice);
        faucet.claimWithSignature(deadline, sig);

        vm.warp(block.timestamp + 24 hours); // cooldown over, signature still "valid" by deadline
        vm.prank(alice, alice);
        vm.expectRevert(FaucetV3.InvalidSignature.selector);
        faucet.claimWithSignature(deadline, sig);
    }

    function testMalformedSignatureRejected() public {
        _enableSigner();
        vm.prank(alice, alice);
        vm.expectRevert(FaucetV3.InvalidSignature.selector);
        faucet.claimWithSignature(block.timestamp + 1, hex"1234");
    }

    function testSignedClaimStillRespectsCooldownAndCap() public {
        _enableSigner();
        vm.prank(owner);
        faucet.setDailyCap(1);
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sigAlice = _sign(alice, 0, deadline, signerKey); // sign before prank

        vm.prank(alice, alice);
        faucet.claimWithSignature(deadline, sigAlice);

        bytes memory sigBob = _sign(bob, 0, deadline, signerKey);
        vm.prank(bob, bob);
        vm.expectRevert();
        faucet.claimWithSignature(deadline, sigBob);
    }

    function testClaimWithSignatureWhenDisabled() public {
        vm.prank(alice, alice);
        vm.expectRevert(FaucetV3.SignatureNotEnabled.selector);
        faucet.claimWithSignature(block.timestamp + 1, "");
    }

    function testSetSignerAndDisable() public {
        vm.expectEmit(true, true, false, false);
        emit SignerChanged(address(0), signerAddr);
        _enableSigner();
        assertEq(faucet.signer(), signerAddr);

        vm.prank(owner);
        faucet.setSigner(address(0));
        _claimAs(alice); // open claim works again
        assertEq(alice.balance, 0.01 ether);
    }

    function testNonOwnerCannotSetSigner() public {
        vm.prank(alice);
        vm.expectRevert(FaucetV3.NotOwner.selector);
        faucet.setSigner(alice);
    }

    // ─── owner functions (v1 behaviour) ──────────────────────────

    function testOwnerCanChangeClaimAmount() public {
        vm.expectEmit(false, false, false, true);
        emit ClaimAmountChanged(0.01 ether, 0.02 ether);
        vm.prank(owner);
        faucet.setClaimAmount(0.02 ether);
        _claimAs(alice);
        assertEq(alice.balance, 0.02 ether);
    }

    function testClaimAmountBounds() public {
        vm.startPrank(owner);
        vm.expectRevert(FaucetV3.InvalidAmount.selector);
        faucet.setClaimAmount(0);
        vm.expectRevert(FaucetV3.InvalidAmount.selector);
        faucet.setClaimAmount(0.05 ether + 1);
        faucet.setClaimAmount(0.05 ether);
        vm.stopPrank();
    }

    function testFuzzClaimAmount(uint256 amount) public {
        vm.prank(owner);
        if (amount == 0 || amount > 0.05 ether) {
            vm.expectRevert(FaucetV3.InvalidAmount.selector);
            faucet.setClaimAmount(amount);
        } else {
            faucet.setClaimAmount(amount);
            assertEq(faucet.claimAmount(), amount);
        }
    }

    function testNonOwnerCannotChangeClaimAmount() public {
        vm.prank(alice);
        vm.expectRevert(FaucetV3.NotOwner.selector);
        faucet.setClaimAmount(0.02 ether);
    }

    function testPauseAndUnpause() public {
        vm.startPrank(owner);
        vm.expectEmit(true, false, false, false);
        emit Paused(owner);
        faucet.pause();
        assertTrue(faucet.paused());

        vm.expectRevert(FaucetV3.FaucetPaused.selector);
        faucet.pause();

        vm.expectEmit(true, false, false, false);
        emit Unpaused(owner);
        faucet.unpause();
        assertFalse(faucet.paused());

        vm.expectRevert(FaucetV3.FaucetNotPaused.selector);
        faucet.unpause();
        vm.stopPrank();
    }

    function testNonOwnerCannotPauseOrUnpause() public {
        vm.prank(alice);
        vm.expectRevert(FaucetV3.NotOwner.selector);
        faucet.pause();

        vm.prank(owner);
        faucet.pause();
        vm.prank(alice);
        vm.expectRevert(FaucetV3.NotOwner.selector);
        faucet.unpause();
    }

    function testOwnerCanWithdraw() public {
        vm.expectEmit(true, false, false, true);
        emit Withdrawn(bob, 1 ether);
        vm.prank(owner);
        faucet.withdraw(payable(bob));
        assertEq(bob.balance, 1 ether);
        assertEq(address(faucet).balance, 0);
    }

    function testWithdrawGuards() public {
        vm.prank(alice);
        vm.expectRevert(FaucetV3.NotOwner.selector);
        faucet.withdraw(payable(alice));

        vm.prank(owner);
        vm.expectRevert(FaucetV3.InvalidRecipient.selector);
        faucet.withdraw(payable(address(0)));

        RejectingReceiver rejecting = new RejectingReceiver();
        vm.prank(owner);
        vm.expectRevert(FaucetV3.TransferFailed.selector);
        faucet.withdraw(payable(address(rejecting)));

        vm.deal(address(faucet), 0);
        vm.prank(owner);
        vm.expectRevert(FaucetV3.InsufficientBalance.selector);
        faucet.withdraw(payable(bob));
    }

    // ─── v3: gasless claims through a relayer ────────────────────

    function _enableRelayer() internal {
        vm.prank(owner);
        faucet.setRelayer(relayer, true);
    }

    function testRelayerClaimsForFreshWallet() public {
        _enableRelayer();
        address fresh = makeAddr("fresh-wallet");
        assertEq(fresh.balance, 0); // a brand-new wallet with no gas

        vm.expectEmit(true, true, false, false);
        emit RelayedClaim(relayer, fresh);
        vm.prank(relayer, relayer);
        faucet.claimFor(fresh);

        assertEq(fresh.balance, 0.01 ether);
        assertTrue(faucet.hasClaimed(fresh));
        assertEq(faucet.claimsToday(), 1);
        assertEq(relayer.balance, 0); // relayer paid gas only, received nothing
    }

    function testOnlyRelayerCanClaimFor() public {
        vm.prank(alice, alice);
        vm.expectRevert(FaucetV3.NotRelayer.selector);
        faucet.claimFor(alice);
    }

    function testRemovedRelayerCannotClaimFor() public {
        _enableRelayer();
        vm.expectEmit(true, false, false, true);
        emit RelayerSet(relayer, false);
        vm.prank(owner);
        faucet.setRelayer(relayer, false);

        vm.prank(relayer, relayer);
        vm.expectRevert(FaucetV3.NotRelayer.selector);
        faucet.claimFor(alice);
    }

    function testClaimForRespectsCooldownAcrossPaths() public {
        _enableRelayer();
        _claimAs(alice); // direct claim first
        uint256 availableAt = block.timestamp + 24 hours;

        vm.prank(relayer, relayer);
        vm.expectRevert(abi.encodeWithSelector(FaucetV3.CooldownActive.selector, availableAt));
        faucet.claimFor(alice);
    }

    function testClaimForRespectsDailyCap() public {
        _enableRelayer();
        vm.prank(owner);
        faucet.setDailyCap(2);

        vm.startPrank(relayer, relayer);
        faucet.claimFor(makeAddr("w1"));
        faucet.claimFor(makeAddr("w2"));
        vm.expectRevert();
        faucet.claimFor(makeAddr("w3"));
        vm.stopPrank();
        assertEq(address(faucet).balance, 0.98 ether); // a compromised relayer is bounded by the cap
    }

    function testClaimForRespectsPause() public {
        _enableRelayer();
        vm.prank(owner);
        faucet.pause();
        vm.prank(relayer, relayer);
        vm.expectRevert(FaucetV3.FaucetPaused.selector);
        faucet.claimFor(alice);
    }

    function testClaimForWorksWhileSignatureGateIsOn() public {
        _enableRelayer();
        _enableSigner();
        vm.prank(relayer, relayer);
        faucet.claimFor(alice);
        assertEq(alice.balance, 0.01 ether);
    }

    function testClaimForRejectsZeroAddress() public {
        _enableRelayer();
        vm.prank(relayer, relayer);
        vm.expectRevert(FaucetV3.InvalidRecipient.selector);
        faucet.claimFor(address(0));
    }

    function testClaimForRejectsContractRecipient() public {
        _enableRelayer();
        ClaimProxy someContract = new ClaimProxy();
        vm.prank(relayer, relayer);
        vm.expectRevert(FaucetV3.RecipientNotEOA.selector);
        faucet.claimFor(address(someContract));
    }

    function testClaimForAllowsEip7702DelegatedAccount() public {
        _enableRelayer();
        address smartEoa = makeAddr("7702-account");
        // EIP-7702 delegation designator: 0xef0100 ++ delegate address (23 bytes)
        vm.etch(smartEoa, abi.encodePacked(hex"ef0100", address(0xBEEF)));
        vm.prank(relayer, relayer);
        faucet.claimFor(smartEoa);
        assertTrue(faucet.hasClaimed(smartEoa));
    }

    function testClaimForRejectsLookalike23ByteContract() public {
        _enableRelayer();
        address fake = makeAddr("fake");
        vm.etch(fake, abi.encodePacked(hex"ef0200", address(0xBEEF))); // 23 bytes, wrong prefix
        vm.prank(relayer, relayer);
        vm.expectRevert(FaucetV3.RecipientNotEOA.selector);
        faucet.claimFor(fake);
    }

    function testSetRelayerGuards() public {
        vm.prank(alice);
        vm.expectRevert(FaucetV3.NotOwner.selector);
        faucet.setRelayer(alice, true);

        vm.prank(owner);
        vm.expectRevert(FaucetV3.InvalidRecipient.selector);
        faucet.setRelayer(address(0), true);
    }
}
