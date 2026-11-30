// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {console2} from "forge-std/console2.sol";
import {Faucet} from "../src/Faucet.sol";

contract DeployFaucet is Script {
    function run() external {
        address expectedDeployer = vm.envAddress("WALLET_ADDRESS");

        vm.startBroadcast(expectedDeployer);

        Faucet faucet = new Faucet();

        vm.stopBroadcast();

        require(faucet.owner() == expectedDeployer, "Deployed owner does not match expected deployer");

        console2.log("Faucet deployed at:", address(faucet));
        console2.log("Faucet owner:", faucet.owner());
        console2.log("Claim amount:", faucet.claimAmount());
    }
}
