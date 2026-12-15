// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Vault} from "../src/Vault.sol";

/// @title DeployVault
/// @notice Deploys a vault for an existing ERC-20 asset on the selected Foundry network.
/// @dev Configure PRIVATE_KEY, ASSET_ADDRESS, and optional VAULT_OWNER, VAULT_NAME, VAULT_SYMBOL.
contract DeployVault is Script {
    error InvalidAsset(address asset);

    /// @notice Deploy a Vault and print its address and configuration.
    function run() external returns (Vault vault) {
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(deployerKey);
        address asset = vm.envAddress("ASSET_ADDRESS");
        address owner = vm.envOr("VAULT_OWNER", deployer);
        string memory name = vm.envOr("VAULT_NAME", string("Sepolia Vault Share"));
        string memory symbol = vm.envOr("VAULT_SYMBOL", string("svSHARE"));

        if (asset.code.length == 0) revert InvalidAsset(asset);

        vm.startBroadcast(deployerKey);
        vault = new Vault(IERC20(asset), name, symbol, owner);
        vm.stopBroadcast();

        console2.log("Vault:", address(vault));
        console2.log("Asset:", asset);
        console2.log("Owner:", owner);
        console2.log("Deployer:", deployer);
    }
}
