# Kali Faucet relayer (Cloudflare Worker)

Pays gas for `claimFor(recipient)` on FaucetV3, so a wallet with 0 ETH can still claim.

- `POST /claim` `{ address, turnstileToken }` → `{ hash }`
- `GET /health` → relayer address, gas balance, approval status, chain

Checks, in order: allowed origin → Cloudflare Turnstile → RPC chain ID → relayer gas balance →
simulate `claimFor` (no gas spent if the contract would refuse) → send.
The contract still enforces cooldown, daily cap, pause and EOA-only recipients,
so a stolen relayer key can drain at most `dailyCap × claimAmount` per day. Revoke with `setRelayer(addr, false)`.

Secrets (never in files): `RPC_URL`, `TURNSTILE_SECRET`, `RELAYER_PRIVATE_KEY` via `npx wrangler secret put`.
Vars in `wrangler.toml`: `FAUCET_ADDRESS`, `CHAIN_ID`, `ALLOWED_ORIGINS`, `MIN_RELAYER_BALANCE_ETH`.
