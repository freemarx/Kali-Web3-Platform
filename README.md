<div align="center">

# Kali Web3 Platform

**A rate-limited, bot-resistant Sepolia ETH faucet — built, tested, deployed and verified end to end.**

![Network](https://img.shields.io/badge/network-Sepolia-3ee6c4?style=flat-square)
![Solidity](https://img.shields.io/badge/solidity-0.8.39-363636?style=flat-square&logo=solidity)
![Foundry](https://img.shields.io/badge/built%20with-Foundry-1e1e1e?style=flat-square)
![Tests](https://img.shields.io/badge/tests-69%20passing-3ee6c4?style=flat-square)
![Coverage](https://img.shields.io/badge/FaucetV2%20coverage-100%25-3ee6c4?style=flat-square)
![Verified](https://img.shields.io/badge/source-verified-3ee6c4?style=flat-square)
[![CI](https://github.com/freemarx/Kali-Web3-Platform/actions/workflows/test.yml/badge.svg)](https://github.com/freemarx/Kali-Web3-Platform/actions/workflows/test.yml)

**[Open the dashboard →](https://freemarx.github.io/Kali-Web3-Platform/)**

</div>

---

## Overview

Kali Web3 Platform is a self-built Ethereum development project centered on one contract: a faucet that distributes Sepolia test ETH under strict, on-chain rules. Every claim has a fixed size and a hard maximum. Each address can claim once every 24 hours, and the faucet as a whole can serve only a limited number of claims per day. Only externally owned accounts can claim. An optional signature gate can require a backend-issued permit for every claim.

The project covers the full lifecycle: contract design, unit testing to full coverage, scripted deployment through an encrypted keystore, source verification, CI, and a public browser dashboard for users and the owner.

## Live deployment

| | |
|---|---|
| **Network** | Ethereum Sepolia (chain ID `11155111`) |
| **Contract (v2, active)** | [`0xAC89d973fB383107dbA4d273399f5b0ECFd24ce7`](https://sepolia.etherscan.io/address/0xAC89d973fB383107dbA4d273399f5b0ECFd24ce7) |
| **Source** | Verified on [Etherscan](https://sepolia.etherscan.io/address/0xAC89d973fB383107dbA4d273399f5b0ECFd24ce7#code) |
| **Deploy block** | `12250993` |
| **Owner** | `0xd50AD0c396b2Ec3e998EB6Bf0400D0d786693818` |
| **Dashboard** | [freemarx.github.io/Kali-Web3-Platform](https://freemarx.github.io/Kali-Web3-Platform/) |

> [!NOTE]
> **v1 is retired.** The original faucet at [`0x291Fb1E7…3fd4`](https://sepolia.etherscan.io/address/0x291Fb1E7eC8F4CB69367b30EfFC3765012cc3fd4#code) remains on-chain and verified (Etherscan + Sourcify `exact_match`). Its balance has been withdrawn and moved to v2.

## Contract rules (v2)

| Parameter | Value | Mutable |
|---|---|---|
| Claim amount | `0.01 ETH` | Owner only, within `(0, MAX_CLAIM_AMOUNT]` |
| `MAX_CLAIM_AMOUNT` | `0.05 ETH` | No — constant |
| `COOLDOWN` | `24 hours` per address | No — constant |
| Daily cap | `20` claims per UTC day, across all addresses | Owner only, within `[1, 1000]` |
| Caller | Externally owned accounts only | No |
| Signature gate | Off (`signer = address(0)`) | Owner only |
| Paused | `false` at deploy | Owner only |

### Anti-bot design

A faucet's cooldown is per address, and new addresses cost nothing. v2 adds three layers on top of the cooldown:

1. **Daily cap.** A hard ceiling on total claims per UTC day. A bot controlling any number of addresses can drain at most `dailyCap × claimAmount` per day (0.2 ETH at the defaults). The ceiling bounds the damage but does not tell bots from people.
2. **EOA-only claims.** `msg.sender` must equal `tx.origin`, so a single contract cannot claim for many addresses in one transaction. EIP-7702 smart accounts still work, because they call from their own address.
3. **Signature gate (optional).** When the owner sets a `signer`, `claim()` is closed and only `claimWithSignature(deadline, signature)` works. The signature is an EIP-712 permit, `Claim(address claimant, uint256 nonce, uint256 deadline)`, issued by a backend after it checks the requester (captcha, account age, mainnet activity). Per-address nonces stop replay, and deadlines keep permits short-lived. The owner can turn this on or off without redeploying.

### Interface

| Function | Access | Purpose |
|---|---|---|
| `claim()` | Anyone (EOA) | Receive `claimAmount`. Works only while no signer is set |
| `claimWithSignature(uint256, bytes)` | Anyone (EOA) | Receive `claimAmount` with a valid backend permit |
| `receive()` | Anyone | Fund the faucet by sending ETH directly to the contract |
| `claimsRemainingToday()` | View | Claims left in the current UTC day |
| `nextClaimAt(address)` | View | When an address may claim again (`0` if never claimed) |
| `setClaimAmount(uint256)` | Owner | Change the per-claim amount |
| `setDailyCap(uint256)` | Owner | Change the daily claim ceiling |
| `setSigner(address)` | Owner | Enable (non-zero) or disable (`address(0)`) the signature gate |
| `pause()` / `unpause()` | Owner | Halt or resume all claims |
| `withdraw(address)` | Owner | Send the full faucet balance to a non-zero recipient |

**Events:** `ETHClaimed` · `FaucetFunded` · `ClaimAmountChanged` · `DailyCapChanged` · `SignerChanged` · `Paused` · `Unpaused` · `Withdrawn`

**Custom errors:** `CooldownActive(availableAt)` · `DailyCapReached(resetsAt)` · `ContractCallerNotAllowed` · `SignatureRequired` · `SignatureNotEnabled` · `SignatureExpired(deadline)` · `InvalidSignature` · `FaucetPaused` · `FaucetNotPaused` · `InsufficientBalance` · `InvalidAmount` · `InvalidRecipient` · `NotOwner` · `TransferFailed`

## Security model

- **Reentrancy.** Claims and withdrawals are guarded by OpenZeppelin `ReentrancyGuard` and follow checks-effects-interactions. The test suite reproduces a re-entering EIP-7702-style account.
- **Atomic claims.** A failed transfer reverts the whole claim. It never consumes the user's cooldown or a slot of the daily cap.
- **Bounded authority.** The owner cannot exceed `MAX_CLAIM_AMOUNT`, set the daily cap outside `[1, 1000]`, or shorten the cooldown. The owner address is immutable.
- **Signature safety.** Permits are bound to the claimant, a per-address nonce, a deadline, and the contract's EIP-712 domain (name, version, chain ID, address). They cannot be replayed, transferred to another address, or reused on another chain or contract.
- **Emergency stop.** `pause()` halts distribution immediately without touching funds.
- **Timestamps.** Cooldown and day boundaries use `block.timestamp`. Validator drift of a few seconds does not matter against 24-hour windows.

> [!WARNING]
> This contract has **not** been independently audited. It is designed for testnet use only. Do not deploy it to mainnet or use it to hold real value.

## Repository layout

```
Kali-Web3-Platform/
├── contracts/foundry/
│   ├── src/
│   │   ├── FaucetV2.sol            # active faucet
│   │   └── Faucet.sol              # v1 (retired, kept for reproducibility)
│   ├── test/
│   │   ├── FaucetV2.t.sol          # 37 tests: cap, EOA-only, signatures, reentrancy, fuzzing
│   │   └── Faucet.t.sol            # 30 v1 tests
│   ├── script/
│   │   ├── DeployFaucetV2.s.sol    # v2 deployment with owner and signer assertions
│   │   └── DeployFaucet.s.sol      # v1 deployment
│   ├── foundry.toml
│   └── lib/                        # forge-std v1.17.0, OpenZeppelin v5.7.0 (pinned submodules)
├── frontend/index.html             # single-file MetaMask dashboard (v2)
├── scripts/check_network.py        # RPC / network sanity check
└── .github/workflows/
    ├── test.yml                    # CI: build + test on every push
    └── pages.yml                   # deploys frontend/ to GitHub Pages
```

## Getting started

**Requirements:** [Foundry](https://getfoundry.sh), Git, and a Sepolia RPC endpoint.

```bash
git clone --recursive https://github.com/freemarx/Kali-Web3-Platform.git
cd Kali-Web3-Platform/contracts/foundry

forge build
forge test
forge coverage --match-contract FaucetV2
```

> [!IMPORTANT]
> Clone with `--recursive`. OpenZeppelin's nested submodules affect Foundry's auto-detected remappings, which are part of the compiler metadata. Without them, builds will not match the verified bytecode.

Compiler settings: Solidity `0.8.39`, EVM `osaka`, optimizer **disabled**. Changing any of these, or editing a deployed contract's source (including comments), changes the metadata hash and breaks verification.

### Reproduce the v1 bytecode

v1 has no immutables, so its runtime bytecode can be compared byte for byte:

```bash
forge inspect Faucet deployedBytecode > local.hex
cast code 0x291Fb1E7eC8F4CB69367b30EfFC3765012cc3fd4 --rpc-url "$RPC_URL" > onchain.hex
diff <(tr 'A-F' 'a-f' < local.hex) <(tr 'A-F' 'a-f' < onchain.hex) && echo "identical"
```

v2 stores `owner` as an immutable that is written at deploy time, so a raw diff will differ in those bytes. Etherscan's verification accounts for this.

## Dashboard

[`frontend/index.html`](frontend/index.html) is a dependency-free page (ethers v6 via CDN), live at **[freemarx.github.io/Kali-Web3-Platform](https://freemarx.github.io/Kali-Web3-Platform/)**:

- MetaMask connection with automatic Sepolia network switching
- Live faucet balance, claim amount, **claims remaining today**, and status
- One-click claim with a real-time cooldown countdown
- Signature-gate support: when enabled, the page requests a permit from the configured backend before claiming
- Owner-only admin panel: pause, claim amount, daily cap, signer, withdraw
- Recent on-chain activity with explorer links
- Contract errors decoded into readable messages

To run it locally (MetaMask does not inject into `file://` pages):

```bash
cd frontend
python3 -m http.server 8090 --bind 127.0.0.1
# open http://localhost:8090
```

## Deploy your own

Create a `.env` at the repository root (never commit it):

```bash
RPC_URL=<your Sepolia RPC endpoint>
WALLET_ADDRESS=<deployer address>
ETHERSCAN_API_KEY=<for verification>
```

Import the deployer key into an encrypted Foundry keystore. Keep private keys out of commands and files:

```bash
cast wallet import my-deployer --interactive
```

Simulate first, then broadcast and verify in one step:

```bash
set -a; source ../../.env; set +a

forge script script/DeployFaucetV2.s.sol:DeployFaucetV2 \
  --rpc-url "$RPC_URL" --account my-deployer --sender "$WALLET_ADDRESS"

forge script script/DeployFaucetV2.s.sol:DeployFaucetV2 \
  --rpc-url "$RPC_URL" --account my-deployer --sender "$WALLET_ADDRESS" \
  --broadcast --verify --etherscan-api-key "$ETHERSCAN_API_KEY"
```

Fund the faucet by sending Sepolia ETH to the deployed address. Then set `CONTRACT` and `DEPLOY_BLOCK` at the top of the dashboard script.

## Roadmap

- [x] Faucet contract with cooldown, cap, pause and withdrawal
- [x] Full unit-test coverage
- [x] Sepolia deployment and source verification
- [x] On-chain claim, cooldown and pause tests
- [x] MetaMask dashboard, hosted on GitHub Pages
- [x] Multi-wallet end-to-end testing
- [x] v2: daily cap and EOA-only claims
- [x] v2: EIP-712 signature gate (contract side)
- [ ] Permit backend (captcha and requester checks) to enable the signature gate
- [ ] Independent security review

## Disclaimer

Testnet software. Sepolia ETH has no monetary value. Provided as-is, without warranty of any kind.
