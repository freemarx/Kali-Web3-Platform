<div align="center">

# Kali Web3 Platform

**A rate-limited Sepolia ETH faucet — built, tested, deployed and verified end to end.**

![Network](https://img.shields.io/badge/network-Sepolia-3ee6c4?style=flat-square)
![Solidity](https://img.shields.io/badge/solidity-0.8.39-363636?style=flat-square&logo=solidity)
![Foundry](https://img.shields.io/badge/built%20with-Foundry-1e1e1e?style=flat-square)
![Tests](https://img.shields.io/badge/tests-32%20passing-3ee6c4?style=flat-square)
![Coverage](https://img.shields.io/badge/Faucet%20coverage-100%25-3ee6c4?style=flat-square)
![Verified](https://img.shields.io/badge/source-verified-3ee6c4?style=flat-square)

</div>

---

## Overview

Kali Web3 Platform is a self-built Ethereum development project centered on one contract: a faucet that distributes Sepolia test ETH under strict, on-chain rules. Every claim is fixed in size, capped by a hard maximum, and limited to once every 24 hours per address. The owner can pause distribution, adjust the claim amount within bounds, and recover funds. Nothing more.

The project covers the full lifecycle: contract design, unit testing to full coverage, scripted deployment through an encrypted keystore, source verification on Etherscan and Sourcify, and a browser dashboard for users and the owner.

## Live deployment

| | |
|---|---|
| **Network** | Ethereum Sepolia (chain ID `11155111`) |
| **Contract** | [`0x291Fb1E7eC8F4CB69367b30EfFC3765012cc3fd4`](https://sepolia.etherscan.io/address/0x291Fb1E7eC8F4CB69367b30EfFC3765012cc3fd4) |
| **Source** | Verified on [Etherscan](https://sepolia.etherscan.io/address/0x291Fb1E7eC8F4CB69367b30EfFC3765012cc3fd4#code) · Sourcify `exact_match` |
| **Deploy block** | `12242302` |
| **Owner** | `0xd50AD0c396b2Ec3e998EB6Bf0400D0d786693818` |
| **Dashboard** | [freemarx.github.io/Kali-Web3-Platform](https://freemarx.github.io/Kali-Web3-Platform/) |

## Contract rules

| Parameter | Value | Mutable |
|---|---|---|
| Claim amount | `0.01 ETH` | Owner only, within `(0, MAX_CLAIM_AMOUNT]` |
| `MAX_CLAIM_AMOUNT` | `0.05 ETH` | No — constant |
| `COOLDOWN` | `24 hours` per address | No — constant |
| Paused | `false` at deploy | Owner only |

### Interface

| Function | Access | Purpose |
|---|---|---|
| `claim()` | Anyone | Receive `claimAmount` if not paused, not in cooldown, and the faucet is funded |
| `receive()` | Anyone | Fund the faucet by sending ETH directly to the contract |
| `setClaimAmount(uint256)` | Owner | Change the per-claim amount, bounded by `MAX_CLAIM_AMOUNT` |
| `pause()` / `unpause()` | Owner | Halt or resume all claims |
| `withdraw(address)` | Owner | Send the faucet balance to a non-zero recipient |

**Events:** `ETHClaimed` · `FaucetFunded` · `ClaimAmountChanged` · `Paused` · `Unpaused` · `Withdrawn`

**Custom errors:** `CooldownActive(availableAt)` · `FaucetPaused` · `InsufficientBalance` · `InvalidAmount` · `InvalidRecipient` · `NotOwner` · `TransferFailed`

## Security model

- **Reentrancy** — `claim()` is guarded by OpenZeppelin `ReentrancyGuard` and follows checks-effects-interactions.
- **Cooldown integrity** — a failed transfer reverts the whole claim; it never consumes the user's cooldown.
- **Bounded authority** — the owner cannot raise a claim above `MAX_CLAIM_AMOUNT` or shorten the cooldown. Both are compile-time constants.
- **Safe withdrawal** — rejects the zero address and surfaces failed transfers instead of silently losing funds.
- **Emergency stop** — `pause()` halts distribution immediately without touching funds.
- **Timestamp use** — cooldown relies on `block.timestamp`. Validator drift of a few seconds is irrelevant against a 24-hour window.

> [!WARNING]
> This contract has **not** been independently audited. It is designed for testnet use only. Do not deploy it to mainnet or use it to hold real value.

## Repository layout

```
Kali-Web3-Platform/
├── contracts/foundry/
│   ├── src/Faucet.sol              # the faucet contract
│   ├── test/Faucet.t.sol           # 30 unit tests, incl. reentrancy & rejecting-recipient cases
│   ├── script/DeployFaucet.s.sol   # deployment with owner assertion
│   ├── foundry.toml
│   └── lib/                        # forge-std v1.17.0, OpenZeppelin v5.7.0 (pinned submodules)
├── frontend/index.html             # single-file MetaMask dashboard
├── scripts/check_network.py        # RPC / network sanity check
└── .github/workflows/test.yml      # CI: build + test on every push
```

## Getting started

**Requirements:** [Foundry](https://getfoundry.sh), Git, and a Sepolia RPC endpoint.

```bash
git clone --recursive https://github.com/freemarx/Kali-Web3-Platform.git
cd Kali-Web3-Platform/contracts/foundry

forge build
forge test
forge coverage --match-contract Faucet
```

> [!IMPORTANT]
> Clone with `--recursive`. OpenZeppelin's nested submodules affect Foundry's auto-detected remappings, which are part of the compiler metadata. Without them, the build will not match the verified bytecode.

### Reproduce the deployed bytecode

The repository reproduces the on-chain contract byte for byte:

```bash
forge inspect Faucet deployedBytecode > local.hex
cast code 0x291Fb1E7eC8F4CB69367b30EfFC3765012cc3fd4 --rpc-url "$RPC_URL" > onchain.hex
diff <(tr 'A-F' 'a-f' < local.hex) <(tr 'A-F' 'a-f' < onchain.hex) && echo "identical"
```

Compiler settings: Solidity `0.8.39`, EVM `osaka`, optimizer **disabled**. Changing any of these, or editing `Faucet.sol` (including comments), alters the metadata hash and breaks the match.

## Dashboard

`frontend/index.html` is a dependency-free page (ethers v6 via CDN) that provides:

- MetaMask connection with automatic Sepolia network switching
- Live faucet balance, claim amount, cooldown and status
- One-click claim with a real-time cooldown countdown
- Owner-only admin panel: pause, adjust claim amount, withdraw
- Recent on-chain activity with explorer links
- Contract errors decoded into readable messages

MetaMask does not inject into `file://` pages, so serve it locally:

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
ETHERSCAN_API_KEY=<optional, for verification>
```

Import the deployer key into an encrypted Foundry keystore. Keep private keys out of commands and files:

```bash
cast wallet import my-deployer --interactive
```

Simulate first, then broadcast and verify in one step:

```bash
set -a; source ../../.env; set +a

forge script script/DeployFaucet.s.sol:DeployFaucet \
  --rpc-url "$RPC_URL" --account my-deployer --sender "$WALLET_ADDRESS"

forge script script/DeployFaucet.s.sol:DeployFaucet \
  --rpc-url "$RPC_URL" --account my-deployer --sender "$WALLET_ADDRESS" \
  --broadcast --verify --etherscan-api-key "$ETHERSCAN_API_KEY"
```

Fund the faucet by sending Sepolia ETH to the deployed address.

## Roadmap

- [x] Faucet contract with cooldown, cap, pause and withdrawal
- [x] Full unit-test coverage
- [x] Sepolia deployment and source verification
- [x] On-chain claim, cooldown and pause tests
- [x] MetaMask dashboard
- [x] Public hosting for the dashboard
- [ ] Multi-wallet end-to-end testing
- [ ] Independent security review

## Disclaimer

Testnet software. Sepolia ETH has no monetary value. Provided as-is, without warranty of any kind.
