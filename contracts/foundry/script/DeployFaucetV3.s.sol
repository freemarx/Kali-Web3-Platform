// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {FaucetV3} from "../src/FaucetV3.sol";

/// Deploys FaucetV3 from WALLET_ADDRESS and checks the result.
/// Relayers are added afterwards with setRelayer, once the backend wallet exists.
/// Dry run:   forge script script/DeployFaucetV3.s.sol:DeployFaucetV3 --rpc-url "$RPC_URL" --account kali-sepolia --sender "$WALLET_ADDRESS"
/// Broadcast: add --broadcast --verify --etherscan-api-key "$ETHERSCAN_API_KEY"
contract DeployFaucetV3 is Script {
    function run() external returns (FaucetV3 faucet) {
        address expectedDeployer = vm.envAddress("WALLET_ADDRESS");

        vm.startBroadcast(expectedDeployer);
        faucet = new FaucetV3();
        vm.stopBroadcast();

        require(faucet.owner() == expectedDeployer, "owner mismatch");
        require(faucet.signer() == address(0), "signer should start disabled");

        console.log("FaucetV3 deployed at:", address(faucet));
        console.log("Owner:", faucet.owner());
        console.log("Claim amount (wei):", faucet.claimAmount());
        console.log("Daily cap (claims):", faucet.dailyCap());
    }
}
