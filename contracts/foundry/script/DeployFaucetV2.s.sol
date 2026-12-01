// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {FaucetV2} from "../src/FaucetV2.sol";

/// Deploys FaucetV2 from WALLET_ADDRESS and checks the result.
/// Dry run:   forge script script/DeployFaucetV2.s.sol:DeployFaucetV2 --rpc-url "$RPC_URL" --account kali-sepolia --sender "$WALLET_ADDRESS"
/// Broadcast: add --broadcast --verify --etherscan-api-key "$ETHERSCAN_API_KEY"
contract DeployFaucetV2 is Script {
    function run() external returns (FaucetV2 faucet) {
        address expectedDeployer = vm.envAddress("WALLET_ADDRESS");

        vm.startBroadcast(expectedDeployer);
        faucet = new FaucetV2();
        vm.stopBroadcast();

        require(faucet.owner() == expectedDeployer, "owner mismatch");
        require(faucet.signer() == address(0), "signer should start disabled");

        console.log("FaucetV2 deployed at:", address(faucet));
        console.log("Owner:", faucet.owner());
        console.log("Claim amount (wei):", faucet.claimAmount());
        console.log("Daily cap (claims):", faucet.dailyCap());
    }
}
