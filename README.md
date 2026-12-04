<div align="center">

# Kali Web3 Platform

**A bot-resistant Sepolia ETH faucet with gasless claims: built, tested, deployed and verified end to end.**

![Network](https://img.shields.io/badge/network-Sepolia-3ee6c4?style=flat-square)
![Solidity](https://img.shields.io/badge/solidity-0.8.39-363636?style=flat-square&logo=solidity)
![Foundry](https://img.shields.io/badge/built%20with-Foundry-1e1e1e?style=flat-square)
![Tests](https://img.shields.io/badge/tests-118%20passing-3ee6c4?style=flat-square)
![Coverage](https://img.shields.io/badge/FaucetV3%20coverage-100%25-3ee6c4?style=flat-square)
![Verified](https://img.shields.io/badge/source-verified-3ee6c4?style=flat-square)
![Gasless](https://img.shields.io/badge/claims-gasless-3ee6c4?style=flat-square)
[![CI](https://github.com/freemarx/Kali-Web3-Platform/actions/workflows/test.yml/badge.svg)](https://github.com/freemarx/Kali-Web3-Platform/actions/workflows/test.yml)

**[Open the dashboard →](https://freemarx.github.io/Kali-Web3-Platform/)**

</div>

---

## Overview

Kali Web3 Platform is a self-built Ethereum development project centered on one contract: a faucet that distributes Sepolia test ETH under strict, on-chain rules. Every claim has a fixed size and a hard maximum. Each address can claim once every 24 hours, and the faucet as a whole serves a limited number of claims per day.

Version 3 removes the biggest barrier for new users: **you no longer need ETH to get ETH.** Paste any wallet address into the dashboard, pass a captcha, and an approved relayer pays the gas. No wallet connection and no starting balance are required.

The project covers the full lifecycle: contract design, unit testing to full coverage, scripted deployment through an encrypted keystore, source verification, CI, a serverless relayer on Cloudflare Workers, and a public browser dashboard for users and the owner.

## Live deployment

| | |
|---|---|
| **Network** | Ethereum Sepolia (chain ID `11155111`) |
| **Contract (v3, active)** | [`0x22A0CcE444e8AC2887979D91CFE3913466E3a381`](https://sepolia.etherscan.io/address/0x22A0CcE444e8AC2887979D91CFE3913466E3a381) |
| **Source** | Verified on [Etherscan](https://sepolia.etherscan.io/address/0x22A0CcE444e8AC2887979D91CFE3913466E3a381#code) and Sourcify |
| **Deploy block** | `12264397` |
| **Owner** | `0xd50AD0c396b2Ec3e998EB6Bf0400D0d786693818` |
| **Relayer** | `0xcbCEc2e922C5f4b12c0C09F79D8Db794f70A374d`, served by [`kali-faucet-relayer.freemarx.workers.dev`](https://kali-faucet-relayer.freemarx.workers.dev/health) |
| **Dashboard** | [freemarx.github.io/Kali-Web3-Platform](https://freemarx.github.io/Kali-Web3-Platform/) |

> [!NOTE]
> **Earlier versions are retired.** Both remain on-chain, verified and paused, with zero balance.
> - v1 [`0x291Fb1E7…3fd4`](https://sepolia.etherscan.io/address/0x291Fb1E7eC8F4CB69367b30EfFC3765012cc3fd4#code): original faucet (Etherscan + Sourcify `exact_match`).
> - v2 [`0xAC89d973…4ce7`](https://sepolia.etherscan.io/address/0xAC89d973fB383107dbA4d273399f5b0ECFd24ce7#code): added the daily cap, EOA-only claims and the signature gate. Its full balance was withdrawn directly into v3.

## How a gasless claim works

```
 Browser (dashboard)                 Cloudflare Worker (relayer)              FaucetV3 (Sepolia)
 ───────────────────                 ───────────────────────────              ──────────────────
 1. reads paused / quota /
    cooldown from the chain
 2. Turnstile captcha
 3. POST /claim ───────────────────▶ 4. origin allowlist
    { address, turnstileToken }      5. verify captcha with Cloudflare
                                     6. RPC chain ID == 11155111
                                     7. relayer gas balance ≥ minimum
                                     8. simulate claimFor(address) ─────────▶ dry run, no gas spent
                                     9. send claimFor(address) ─────────────▶ 10. isRelayer? EOA recipient?
                                                                                  cooldown, daily cap, pause
 12. waits for the receipt ◀──────── { hash } ◀──────────────────────────────  11. 0.01 ETH → recipient
```

The relayer only pays gas. **Every rule is still enforced by the contract.** A stolen relayer key can drain at most `dailyCap × claimAmount` per day, and the owner can revoke it at once with `setRelayer(relayer, false)`.

## Contract rules (v3)

| Parameter | Value | Mutable |
|---|---|---|
| Claim amount | `0.01 ETH` | Owner only, within `(0, MAX_CLAIM_AMOUNT]` |
| `MAX_CLAIM_AMOUNT` | `0.05 ETH` | No (constant) |
| `COOLDOWN` | `24 hours` per address | No (constant) |
| Daily cap | `20` claims per UTC day, across all addresses and all claim paths | Owner only, within `[1, 1000]` |
| Direct callers | Externally owned accounts only | No |
| Gasless recipients | Externally owned accounts only (EIP-7702 accounts allowed) | No |
| Relayers | Owner-approved addresses | Owner only |
| Signature gate | Off (`signer = address(0)`) | Owner only |
| Paused | `false` | Owner only |

### Three ways to claim

| Path | Who pays gas | Gate |
|---|---|---|
| `claim()` | The claimant | Open while no signer is set. Caller must be an EOA (`msg.sender == tx.origin`) |
| `claimWithSignature(deadline, sig)` | The claimant | An EIP-712 permit from the configured `signer` |
| `claimFor(recipient)` | An approved relayer | Caller must be an approved relayer. The recipient must be an EOA |

All three share one internal `_claim`, so cooldown, daily cap, pause and balance checks are identical whichever path is used.

### Anti-bot design

A faucet's cooldown is per address, and new addresses cost nothing. The contract adds layers on top of the cooldown:

1. **Daily cap.** A hard ceiling on total claims per UTC day. A bot controlling any number of addresses can drain at most `dailyCap × claimAmount` per day (0.2 ETH at the defaults).
2. **EOA-only.** Direct claims require `msg.sender == tx.origin`, so a single contract cannot claim for many addresses in one transaction. Gasless recipients must have no code, or only an EIP-7702 delegation designator (`0xef0100` + address), so funds cannot be routed into contracts.
3. **Captcha at the relayer.** Every gasless claim needs a fresh Cloudflare Turnstile token, verified server-side and bound to the dashboard's hostname.
4. **Signature gate (optional).** When the owner sets a `signer`, `claim()` closes and only `claimWithSignature` works. Permits follow `Claim(address claimant, uint256 nonce, uint256 deadline)` and are bound to the claimant, a per-address nonce, a deadline and the EIP-712 domain (`"Kali Web3 Faucet"`, version `"3"`).

### Interface

| Function | Access | Purpose |
|---|---|---|
| `claim()` | Anyone (EOA) | Receive `claimAmount`. Works only while no signer is set |
| `claimWithSignature(uint256, bytes)` | Anyone (EOA) | Receive `claimAmount` with a valid backend permit |
| `claimFor(address)` | Approved relayer | Send `claimAmount` to an EOA recipient; the relayer pays gas |
| `receive()` | Anyone | Fund the faucet by sending ETH directly to the contract |
| `claimsRemainingToday()` | View | Claims left in the current UTC day |
| `nextClaimAt(address)` | View | When an address may claim again (`0` if never claimed) |
| `isRelayer(address)` | View | Whether an address is an approved relayer |
| `setRelayer(address, bool)` | Owner | Approve or revoke a relayer |
| `setClaimAmount(uint256)` | Owner | Change the per-claim amount |
| `setDailyCap(uint256)` | Owner | Change the daily claim ceiling |
| `setSigner(address)` | Owner | Enable (non-zero) or disable (`address(0)`) the signature gate |
| `pause()` / `unpause()` | Owner | Halt or resume all claims |
| `withdraw(address)` | Owner | Send the full faucet balance to a non-zero recipient |

**Events:** `ETHClaimed` · `RelayedClaim` · `RelayerSet` · `FaucetFunded` · `ClaimAmountChanged` · `DailyCapChanged` · `SignerChanged` · `Paused` · `Unpaused` · `Withdrawn`

**Custom errors:** `CooldownActive(availableAt)` · `DailyCapReached(resetsAt)` · `NotRelayer` · `RecipientNotEOA` · `ContractCallerNotAllowed` · `SignatureRequired` · `SignatureNotEnabled` · `SignatureExpired(deadline)` · `InvalidSignature` · `FaucetPaused` · `FaucetNotPaused` · `InsufficientBalance` · `InvalidAmount` · `InvalidRecipient` · `NotOwner` · `TransferFailed`

## Security model

- **Reentrancy.** Claims and withdrawals are guarded by OpenZeppelin `ReentrancyGuard` and follow checks-effects-interactions. The test suite reproduces a re-entering EIP-7702-style account.
- **Atomic claims.** A failed transfer reverts the whole claim. It never consumes the recipient's cooldown or a slot of the daily cap.
- **Bounded authority.** The owner cannot exceed `MAX_CLAIM_AMOUNT`, set the daily cap outside `[1, 1000]`, or shorten the cooldown. The owner address is immutable.
- **Bounded relayer.** A relayer can only trigger `claimFor`. It cannot change settings, withdraw, bypass the cooldown or exceed the daily cap. Its key holds only a small gas balance and lives solely in a Cloudflare secret.
- **Relayer hygiene.** The Worker simulates every claim before sending, so rejected claims cost no gas. It refuses to send when the RPC reports the wrong chain or the relayer balance falls below a set minimum, and it only accepts requests from allowlisted origins.
- **Signature safety.** Permits cannot be replayed, transferred to another address, or reused on another chain or contract.
- **Emergency stop.** `pause()` halts distribution immediately without touching funds. `setRelayer(addr, false)` switches off gasless claims alone.

> [!WARNING]
> This contract has **not** been independently audited. It is designed for testnet use only. Do not deploy it to mainnet or use it to hold real value.

## Repository layout

```
Kali-Web3-Platform/
├── contracts/foundry/
│   ├── src/
│   │   ├── FaucetV3.sol            # active faucet (gasless claims)
│   │   ├── FaucetV2.sol            # v2 (retired)
│   │   └── Faucet.sol              # v1 (retired, kept for reproducibility)
│   ├── test/
│   │   ├── FaucetV3.t.sol          # 49 tests: relayers, EOA/7702 recipients, cap, signatures, reentrancy
│   │   ├── FaucetV2.t.sol          # 37 tests
│   │   └── Faucet.t.sol            # v1 tests
│   ├── script/
│   │   ├── DeployFaucetV3.s.sol    # v3 deployment with owner and signer assertions
│   │   ├── DeployFaucetV2.s.sol
│   │   └── DeployFaucet.s.sol
│   ├── foundry.toml
│   └── lib/                        # forge-std v1.17.0, OpenZeppelin v5.7.0 (pinned submodules)
├── relayer/                        # Cloudflare Worker that pays gas for claimFor
│   ├── src/index.js                # POST /claim, GET /health
│   ├── wrangler.toml               # public vars: faucet address, chain ID, allowed origins
│   └── package.json                # viem + wrangler
├── frontend/index.html             # single-file dashboard (v3)
├── scripts/check_network.py        # RPC / network sanity check
└── .github/workflows/
    ├── test.yml                    # CI: build + test on every push
    └── pages.yml                   # deploys frontend/ to GitHub Pages
```

## Getting started

**Requirements:** [Foundry](https://getfoundry.sh), Git, and a Sepolia RPC endpoint. Node.js 20+ for the relayer.

```bash
git clone --recursive https://github.com/freemarx/Kali-Web3-Platform.git
cd Kali-Web3-Platform/contracts/foundry

forge build
forge test
forge coverage --match-contract FaucetV3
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

v2 and v3 store `owner` as an immutable written at deploy time, so a raw diff will differ in those bytes. Etherscan's verification accounts for this.

## Dashboard

[`frontend/index.html`](frontend/index.html) is a dependency-free page (ethers v6 via CDN), live at **[freemarx.github.io/Kali-Web3-Platform](https://freemarx.github.io/Kali-Web3-Platform/)**:

- **Gasless claim:** paste any address, pass the captcha, receive ETH. No wallet connection and no balance needed
- Cooldown, daily quota and pause are checked on-chain *before* the captcha, so users never solve a captcha for a claim that would fail
- MetaMask connection (desktop extension, or MetaMask Mobile via deep link) with Sepolia-scoped permissions and automatic network switching
- Live faucet balance, claim amount, claims remaining today, and status
- Owner-only admin panel: pause, claim amount, daily cap, signer, withdraw
- Recent on-chain activity with explorer links; contract errors decoded into readable messages

To run it locally (MetaMask does not inject into `file://` pages):

```bash
cd frontend
python3 -m http.server 8090 --bind 127.0.0.1
# open http://localhost:8090
```

## Deploy your own

### 1. Contract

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
cd contracts/foundry
set -a; source ../../.env; set +a

forge script script/DeployFaucetV3.s.sol:DeployFaucetV3 \
  --rpc-url "$RPC_URL" --account my-deployer --sender "$WALLET_ADDRESS"

forge script script/DeployFaucetV3.s.sol:DeployFaucetV3 \
  --rpc-url "$RPC_URL" --account my-deployer --sender "$WALLET_ADDRESS" \
  --broadcast --verify --etherscan-api-key "$ETHERSCAN_API_KEY"
```

Fund the faucet by sending Sepolia ETH to the deployed address.

### 2. Relayer

Create a [Cloudflare Turnstile](https://developers.cloudflare.com/turnstile/) widget for your dashboard's hostname, then:

```bash
cd relayer
npm install
npx wrangler login

# set FAUCET_ADDRESS and ALLOWED_ORIGINS in wrangler.toml, then:
npx wrangler deploy
printf '%s' "$RPC_URL" | npx wrangler secret put RPC_URL
npx wrangler secret put TURNSTILE_SECRET        # paste when prompted
npx wrangler secret put RELAYER_PRIVATE_KEY     # a fresh wallet used only for gas
```

Approve the relayer and give it a little gas:

```bash
cast send "$CONTRACT_ADDRESS" "setRelayer(address,bool)" "$RELAYER_ADDRESS" true \
  --account my-deployer --rpc-url "$RPC_URL"
cast send "$RELAYER_ADDRESS" --value 0.05ether --account my-deployer --rpc-url "$RPC_URL"

curl -s https://<your-worker>.workers.dev/health   # expect "isRelayer": true
```

### 3. Dashboard

Set `CONTRACT`, `DEPLOY_BLOCK`, `RELAYER_URL` and `TURNSTILE_SITE_KEY` at the top of the dashboard script.

## Roadmap

- [x] Faucet contract with cooldown, cap, pause and withdrawal
- [x] Full unit-test coverage
- [x] Sepolia deployment and source verification
- [x] MetaMask dashboard on GitHub Pages, desktop and mobile
- [x] v2: daily cap, EOA-only claims, EIP-712 signature gate
- [x] v3: gasless claims through a captcha-protected Cloudflare relayer
- [ ] Custom domain
- [ ] Campaign mode: branded faucets and analytics for testnet projects
- [ ] Independent security review

## Disclaimer

Testnet software. Sepolia ETH has no monetary value. Provided as-is, without warranty of any kind.
