# Faucet contracts

Foundry workspace for the Kali Web3 Platform faucet.
See the [root README](../../README.md) for the deployment, contract rules and security model.

```bash
forge build
forge test
forge coverage --match-contract Faucet
```

Clone the repository with `--recursive`. The nested OpenZeppelin submodules are required to reproduce the verified bytecode.
