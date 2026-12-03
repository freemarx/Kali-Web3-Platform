// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";

/// @title FaucetV3 — FaucetV2 plus gasless claims through trusted relayers
/// @notice Everything from v2, plus `claimFor(recipient)`: an approved relayer (a backend that
///         checks captcha etc.) sends the transaction and pays the gas, so a brand-new wallet
///         with 0 ETH can still receive its first claim. Cooldown, daily cap and pause apply as usual,
///         so even a compromised relayer can never drain more than `dailyCap * claimAmount` per day.
/// @notice From v1/v2 (fixed claim, 24h cooldown per address, pause, withdraw):
///         1. a global daily claim cap that bounds the worst-case drain per day,
///         2. EOA-only claims, so one contract cannot batch claims for many addresses,
///         3. an optional EIP-712 signature gate. While `signer` is zero, `claim()` is open.
///            Once the owner sets a signer (a backend that checks captcha, account age, etc.),
///            only `claimWithSignature()` works.
contract FaucetV3 is ReentrancyGuard, EIP712 {
    // ─── Constants ───────────────────────────────────────────────
    uint256 public constant COOLDOWN = 24 hours;
    uint256 public constant MAX_CLAIM_AMOUNT = 0.05 ether;
    uint256 public constant MAX_DAILY_CAP = 1000;
    bytes32 public constant CLAIM_TYPEHASH = keccak256("Claim(address claimant,uint256 nonce,uint256 deadline)");

    // ─── State ───────────────────────────────────────────────────
    // Named `owner` (not OWNER) to keep the same `owner()` interface as v1.
    // forge-lint: disable-next-line(screaming-snake-case-immutable)
    address public immutable owner;

    uint256 public claimAmount;
    uint256 public dailyCap;
    address public signer;
    bool public paused;

    uint256 public currentDay; // block.timestamp / 1 days of the last counted claim
    uint256 public claimsToday; // claims counted in `currentDay`

    mapping(address => bool) public hasClaimed;
    mapping(address => uint256) public lastClaimAt;
    mapping(address => uint256) public nonces;
    mapping(address => bool) public isRelayer;

    // ─── Events ──────────────────────────────────────────────────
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

    // ─── Errors ──────────────────────────────────────────────────
    error NotOwner();
    error FaucetPaused();
    error FaucetNotPaused();
    error CooldownActive(uint256 availableAt);
    error DailyCapReached(uint256 resetsAt);
    error InsufficientBalance();
    error InvalidAmount();
    error InvalidRecipient();
    error TransferFailed();
    error ContractCallerNotAllowed();
    error SignatureRequired();
    error SignatureNotEnabled();
    error SignatureExpired(uint256 deadline);
    error InvalidSignature();
    error NotRelayer();
    error RecipientNotEOA();

    modifier onlyOwner() {
        _onlyOwner();
        _;
    }

    function _onlyOwner() private view {
        if (msg.sender != owner) revert NotOwner();
    }

    constructor() EIP712("Kali Web3 Faucet", "3") {
        owner = msg.sender;
        claimAmount = 0.01 ether;
        dailyCap = 20;
    }

    receive() external payable {
        emit FaucetFunded(msg.sender, msg.value);
    }

    // ─── Claiming ────────────────────────────────────────────────

    /// @notice Open claim. Only available while no signer is configured.
    function claim() external nonReentrant {
        if (signer != address(0)) revert SignatureRequired();
        _checkCaller(msg.sender);
        _claim(msg.sender);
    }

    /// @notice Claim with a backend-issued EIP-712 permit:
    ///         Claim(address claimant, uint256 nonce, uint256 deadline)
    function claimWithSignature(uint256 deadline, bytes calldata signature) external nonReentrant {
        address expected = signer;
        if (expected == address(0)) revert SignatureNotEnabled();
        // forge-lint: disable-next-line(block-timestamp)
        if (block.timestamp > deadline) revert SignatureExpired(deadline);

        uint256 nonce = nonces[msg.sender];
        bytes32 digest = _hashTypedDataV4(keccak256(abi.encode(CLAIM_TYPEHASH, msg.sender, nonce, deadline)));
        (address recovered, ECDSA.RecoverError err,) = ECDSA.tryRecover(digest, signature);
        if (err != ECDSA.RecoverError.NoError || recovered != expected) revert InvalidSignature();

        nonces[msg.sender] = nonce + 1;
        _checkCaller(msg.sender);
        _claim(msg.sender);
    }

    /// @notice Gasless claim: an approved relayer pays the gas and `recipient` receives `claimAmount`.
    function claimFor(address recipient) external nonReentrant {
        if (!isRelayer[msg.sender]) revert NotRelayer();
        if (recipient == address(0)) revert InvalidRecipient();
        if (!_isEoa(recipient)) revert RecipientNotEOA();
        _claim(recipient);
        emit RelayedClaim(msg.sender, recipient);
    }

    /// @dev Direct claims: msg.sender must be the transaction origin (no batching contracts).
    function _checkCaller(address claimant) private view {
        // forge-lint: disable-next-line(tx-origin)
        if (claimant != tx.origin) revert ContractCallerNotAllowed();
    }

    /// @dev An EOA has no code, or only an EIP-7702 delegation designator (0xef0100 + 20-byte address).
    function _isEoa(address account) private view returns (bool) {
        bytes memory code = account.code;
        if (code.length == 0) return true;
        return code.length == 23 && code[0] == 0xef && code[1] == 0x01 && code[2] == 0x00;
    }

    function _claim(address claimant) private {
        if (paused) revert FaucetPaused();

        uint256 availableAt = lastClaimAt[claimant] + COOLDOWN;
        // forge-lint: disable-next-line(block-timestamp)
        if (hasClaimed[claimant] && block.timestamp < availableAt) revert CooldownActive(availableAt);

        uint256 today = block.timestamp / 1 days;
        if (today != currentDay) {
            currentDay = today;
            claimsToday = 0;
        }
        if (claimsToday >= dailyCap) revert DailyCapReached((today + 1) * 1 days);

        uint256 amount = claimAmount;
        if (address(this).balance < amount) revert InsufficientBalance();

        // effects
        claimsToday += 1;
        hasClaimed[claimant] = true;
        lastClaimAt[claimant] = block.timestamp;

        // interaction
        (bool ok,) = payable(claimant).call{value: amount}("");
        if (!ok) revert TransferFailed();

        emit ETHClaimed(claimant, amount);
    }

    // ─── Views ───────────────────────────────────────────────────

    function claimsRemainingToday() external view returns (uint256) {
        if (block.timestamp / 1 days != currentDay) return dailyCap;
        return claimsToday >= dailyCap ? 0 : dailyCap - claimsToday;
    }

    /// @return 0 if the address has never claimed, otherwise the timestamp it may claim again.
    function nextClaimAt(address account) external view returns (uint256) {
        return hasClaimed[account] ? lastClaimAt[account] + COOLDOWN : 0;
    }

    // solhint-disable-next-line func-name-mixedcase
    function DOMAIN_SEPARATOR() external view returns (bytes32) {
        return _domainSeparatorV4();
    }

    // ─── Owner ───────────────────────────────────────────────────

    function setClaimAmount(uint256 newAmount) external onlyOwner {
        if (newAmount == 0 || newAmount > MAX_CLAIM_AMOUNT) revert InvalidAmount();
        emit ClaimAmountChanged(claimAmount, newAmount);
        claimAmount = newAmount;
    }

    function setDailyCap(uint256 newCap) external onlyOwner {
        if (newCap == 0 || newCap > MAX_DAILY_CAP) revert InvalidAmount();
        emit DailyCapChanged(dailyCap, newCap);
        dailyCap = newCap;
    }

    /// @notice Set to a backend signer to require signed claims; set to address(0) to reopen `claim()`.
    /// @notice Approve or remove a relayer (a backend hot wallet that pays gas for claimFor).
    function setRelayer(address relayer, bool allowed) external onlyOwner {
        if (relayer == address(0)) revert InvalidRecipient();
        isRelayer[relayer] = allowed;
        emit RelayerSet(relayer, allowed);
    }

    function setSigner(address newSigner) external onlyOwner {
        emit SignerChanged(signer, newSigner);
        signer = newSigner;
    }

    function pause() external onlyOwner {
        if (paused) revert FaucetPaused();
        paused = true;
        emit Paused(msg.sender);
    }

    function unpause() external onlyOwner {
        if (!paused) revert FaucetNotPaused();
        paused = false;
        emit Unpaused(msg.sender);
    }

    function withdraw(address payable recipient) external onlyOwner nonReentrant {
        if (recipient == address(0)) revert InvalidRecipient();
        uint256 balance = address(this).balance;
        if (balance == 0) revert InsufficientBalance();

        (bool ok,) = recipient.call{value: balance}("");
        if (!ok) revert TransferFailed();

        emit Withdrawn(recipient, balance);
    }
}
