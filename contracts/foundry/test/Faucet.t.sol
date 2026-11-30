// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {Faucet} from "../src/Faucet.sol";

contract RejectingClaimer {
    Faucet public faucet;

    constructor(Faucet _faucet) {
        faucet = _faucet;
    }

    function claim() external {
        faucet.claim();
    }

    receive() external payable {
        revert("ETH rejected");
    }
}

contract ReentrantClaimer {
    Faucet public faucet;
    bool public reentryBlocked;

    constructor(Faucet _faucet) {
        faucet = _faucet;
    }

    function attack() external {
        faucet.claim();
    }

    receive() external payable {
        (bool success,) = address(faucet).call(abi.encodeWithSelector(Faucet.claim.selector));

        reentryBlocked = !success;
    }
}

contract FaucetTest is Test {
    Faucet public faucet;

    address public owner;
    address public user;
    address public anotherUser;

    uint256 public constant CLAIM_AMOUNT = 0.01 ether;
    uint256 public constant COOLDOWN = 24 hours;

    function testFirstClaimAtTimestampZeroEnforcesCooldown() public {
        vm.warp(0);

        vm.prank(user);
        faucet.claim();

        assertTrue(faucet.hasClaimed(user));
        assertEq(faucet.lastClaimAt(user), 0);

        vm.expectRevert(abi.encodeWithSelector(Faucet.CooldownActive.selector, COOLDOWN));

        vm.prank(user);
        faucet.claim();
    }

    function setUp() public {
        owner = address(this);
        user = makeAddr("user");
        anotherUser = makeAddr("anotherUser");

        // Start with a realistic nonzero timestamp.
        vm.warp(100 days);

        faucet = new Faucet();

        // Fund the faucet.
        vm.deal(address(faucet), 10 ether);
    }

    function testClaimAmountCannotExceedMaximum() public {
        vm.expectRevert(Faucet.InvalidAmount.selector);

        faucet.setClaimAmount(0.06 ether);
    }

    function testOwnerCanSetMaximumClaimAmount() public {
        faucet.setClaimAmount(faucet.MAX_CLAIM_AMOUNT());

        assertEq(faucet.claimAmount(), faucet.MAX_CLAIM_AMOUNT());
    }

    // --------------------------------------------------
    // DEPLOYMENT
    // --------------------------------------------------

    function testOwnerIsDeployer() public view {
        assertEq(faucet.owner(), owner);
    }

    function testInitialClaimAmount() public view {
        assertEq(faucet.claimAmount(), CLAIM_AMOUNT);
    }

    function testInitialStateIsNotPaused() public view {
        assertFalse(faucet.paused());
    }

    // --------------------------------------------------
    // CLAIMING
    // --------------------------------------------------

    function testUserCanClaim() public {
        uint256 balanceBefore = user.balance;

        vm.prank(user);
        faucet.claim();

        assertEq(user.balance, balanceBefore + CLAIM_AMOUNT);
        assertEq(faucet.lastClaimAt(user), block.timestamp);
    }

    function testClaimReducesFaucetBalance() public {
        uint256 balanceBefore = address(faucet).balance;

        vm.prank(user);
        faucet.claim();

        assertEq(address(faucet).balance, balanceBefore - CLAIM_AMOUNT);
    }

    function testSecondClaimRevertsDuringCooldown() public {
        vm.prank(user);
        faucet.claim();

        vm.expectRevert(abi.encodeWithSelector(Faucet.CooldownActive.selector, block.timestamp + COOLDOWN));

        vm.prank(user);
        faucet.claim();
    }

    function testUserCanClaimAfterCooldown() public {
        vm.prank(user);
        faucet.claim();

        vm.warp(block.timestamp + COOLDOWN);

        vm.prank(user);
        faucet.claim();

        assertEq(user.balance, CLAIM_AMOUNT * 2);
    }

    function testDifferentUsersCanClaim() public {
        vm.prank(user);
        faucet.claim();

        vm.prank(anotherUser);
        faucet.claim();

        assertEq(user.balance, CLAIM_AMOUNT);
        assertEq(anotherUser.balance, CLAIM_AMOUNT);
    }

    function testClaimRevertsWhenFaucetEmpty() public {
        vm.deal(address(faucet), 0);

        vm.expectRevert(Faucet.InsufficientBalance.selector);

        vm.prank(user);
        faucet.claim();
    }

    // --------------------------------------------------
    // CLAIM AMOUNT ADMINISTRATION
    // --------------------------------------------------

    function testOwnerCanChangeClaimAmount() public {
        uint256 newAmount = 0.02 ether;

        faucet.setClaimAmount(newAmount);

        assertEq(faucet.claimAmount(), newAmount);
    }

    function testNonOwnerCannotChangeClaimAmount() public {
        vm.expectRevert(Faucet.NotOwner.selector);

        vm.prank(user);
        faucet.setClaimAmount(0.02 ether);
    }

    function testZeroClaimAmountReverts() public {
        vm.expectRevert(Faucet.InvalidAmount.selector);

        faucet.setClaimAmount(0);
    }

    // --------------------------------------------------
    // PAUSE / UNPAUSE
    // --------------------------------------------------

    function testOwnerCanPauseFaucet() public {
        faucet.pause();

        assertTrue(faucet.paused());
    }

    function testPauseRevertsWhenAlreadyPaused() public {
        faucet.pause();

        vm.expectRevert(Faucet.FaucetPaused.selector);
        faucet.pause();
    }

    function testOwnerCanUnpauseFaucet() public {
        faucet.pause();
        faucet.unpause();

        assertFalse(faucet.paused());
    }

    function testUnpauseRevertsWhenAlreadyUnpaused() public {
        vm.expectRevert(Faucet.FaucetPaused.selector);
        faucet.unpause();
    }

    function testClaimRevertsWhenPaused() public {
        faucet.pause();

        vm.expectRevert(Faucet.FaucetPaused.selector);

        vm.prank(user);
        faucet.claim();
    }

    function testNonOwnerCannotPause() public {
        vm.expectRevert(Faucet.NotOwner.selector);

        vm.prank(user);
        faucet.pause();
    }

    function testNonOwnerCannotUnpause() public {
        faucet.pause();

        vm.expectRevert(Faucet.NotOwner.selector);

        vm.prank(user);
        faucet.unpause();
    }

    // --------------------------------------------------
    // FUNDING
    // --------------------------------------------------

    function testFaucetCanReceiveETH() public {
        uint256 amount = 1 ether;

        vm.deal(user, amount);

        vm.prank(user);
        (bool success,) = address(faucet).call{value: amount}("");

        assertTrue(success);
        assertEq(address(faucet).balance, 11 ether);
    }

    // --------------------------------------------------
    // WITHDRAWALS
    // --------------------------------------------------

    function testOwnerCanWithdraw() public {
        address payable recipient = payable(makeAddr("recipient"));

        faucet.withdraw(recipient);

        assertEq(recipient.balance, 10 ether);
        assertEq(address(faucet).balance, 0);
    }

    function testNonOwnerCannotWithdraw() public {
        address payable recipient = payable(makeAddr("recipient"));

        vm.expectRevert(Faucet.NotOwner.selector);

        vm.prank(user);
        faucet.withdraw(recipient);
    }

    function testWithdrawToZeroAddressReverts() public {
        vm.expectRevert(Faucet.InvalidRecipient.selector);

        faucet.withdraw(payable(address(0)));
    }

    function testWithdrawRevertsWhenFaucetEmpty() public {
        vm.deal(address(faucet), 0);

        vm.expectRevert(Faucet.InsufficientBalance.selector);
        faucet.withdraw(payable(user));
    }

    function testWithdrawRevertsWhenRecipientRejectsETH() public {
        RejectingClaimer rejector = new RejectingClaimer(faucet);

        vm.expectRevert(Faucet.TransferFailed.selector);
        faucet.withdraw(payable(address(rejector)));
    }

    // --------------------------------------------------
    // TRANSFER FAILURE
    // --------------------------------------------------

    function testTransferFailureDoesNotConsumeCooldown() public {
        RejectingClaimer rejector = new RejectingClaimer(faucet);

        vm.expectRevert(Faucet.TransferFailed.selector);

        rejector.claim();

        assertEq(faucet.lastClaimAt(address(rejector)), 0);
    }

    // --------------------------------------------------
    // REENTRANCY PROTECTION
    // --------------------------------------------------

    function testReentrantClaimIsBlocked() public {
        ReentrantClaimer attacker = new ReentrantClaimer(faucet);

        attacker.attack();

        assertTrue(attacker.reentryBlocked());

        assertEq(faucet.lastClaimAt(address(attacker)), block.timestamp);
    }
}
