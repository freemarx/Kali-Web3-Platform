// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ReentrancyGuard} from "openzeppelin-contracts/contracts/utils/ReentrancyGuard.sol";

contract Faucet is ReentrancyGuard {
    address public owner;

    uint256 public claimAmount = 0.01 ether;
    uint256 public constant COOLDOWN = 24 hours;
    uint256 public constant MAX_CLAIM_AMOUNT = 0.05 ether;

    bool public paused;

    mapping(address => uint256) public lastClaimAt;
    mapping(address => bool) public hasClaimed;

    error NotOwner();
    error FaucetPaused();
    error CooldownActive(uint256 availableAt);
    error InsufficientBalance();
    error InvalidAmount();
    error InvalidRecipient();
    error TransferFailed();

    event FaucetFunded(address indexed funder, uint256 amount);
    event ETHClaimed(address indexed claimant, uint256 amount);
    event ClaimAmountChanged(uint256 oldAmount, uint256 newAmount);
    event Paused(address indexed account);
    event Unpaused(address indexed account);
    event Withdrawn(address indexed recipient, uint256 amount);

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    constructor() {
        owner = msg.sender;
    }

    receive() external payable {
        emit FaucetFunded(msg.sender, msg.value);
    }

    function claim() external nonReentrant {
        if (paused) revert FaucetPaused();

        uint256 availableAt = lastClaimAt[msg.sender] + COOLDOWN;
        
        // forge-lint: disable-next-line(block-timestamp)
        if (hasClaimed[msg.sender] && block.timestamp < availableAt) {
            revert CooldownActive(availableAt);
        }

        uint256 amount = claimAmount;

        if (address(this).balance < amount) {
            revert InsufficientBalance();
        }

        lastClaimAt[msg.sender] = block.timestamp;
        hasClaimed[msg.sender] = true;

        emit ETHClaimed(msg.sender, amount);

        (bool success,) = payable(msg.sender).call{value: amount}("");

        if (!success) revert TransferFailed();
    }

    function setClaimAmount(uint256 newAmount) external onlyOwner {
        if (newAmount == 0 || newAmount > MAX_CLAIM_AMOUNT) {
            revert InvalidAmount();
        }

        uint256 oldAmount = claimAmount;
        claimAmount = newAmount;

        emit ClaimAmountChanged(oldAmount, newAmount);
    }

    function pause() external onlyOwner {
        if (paused) revert FaucetPaused();

        paused = true;
        emit Paused(msg.sender);
    }

    function unpause() external onlyOwner {
        if (!paused) revert FaucetPaused();

        paused = false;
        emit Unpaused(msg.sender);
    }

    function withdraw(address payable recipient) external nonReentrant onlyOwner {
        if (recipient == address(0)) revert InvalidRecipient();

        uint256 amount = address(this).balance;

        if (amount == 0) revert InsufficientBalance();

        emit Withdrawn(recipient, amount);

        (bool success,) = recipient.call{value: amount}("");

        if (!success) revert TransferFailed();
    }
}

