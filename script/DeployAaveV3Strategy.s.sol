// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Vault} from "../src/Vault.sol";
import {AaveV3Strategy, IAaveV3Pool} from "../src/AaveV3Strategy.sol";
import {IStrategy} from "../src/interfaces/IStrategy.sol";

/// @title DeployAaveV3Strategy
/// @notice Deploys an Aave v3 strategy and attaches it to an existing vault.
/// @dev The signing account must be the vault owner. Verify pool and aToken addresses for Sepolia.
contract DeployAaveV3Strategy is Script {
    error InvalidContractAddress(address target);
    error CallerNotVaultOwner(address caller, address owner);

    /// @notice Deploy and activate an Aave strategy using the configured addresses.
    function run() external returns (AaveV3Strategy strategy) {
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        address signer = vm.addr(deployerKey);
        Vault vault = Vault(vm.envAddress("VAULT_ADDRESS"));
        address pool = vm.envAddress("AAVE_POOL_ADDRESS");
        address aToken = vm.envAddress("A_TOKEN_ADDRESS");

        if (address(vault).code.length == 0) revert InvalidContractAddress(address(vault));
        if (pool.code.length == 0) revert InvalidContractAddress(pool);
        if (aToken.code.length == 0) revert InvalidContractAddress(aToken);
        if (vault.owner() != signer) revert CallerNotVaultOwner(signer, vault.owner());

        vm.startBroadcast(deployerKey);
        strategy = new AaveV3Strategy(IERC20(address(vault.asset())), IERC20(aToken), IAaveV3Pool(pool), address(vault));
        vault.setStrategy(IStrategy(address(strategy)));
        vm.stopBroadcast();

        console2.log("Aave V3 strategy:", address(strategy));
        console2.log("Vault:", address(vault));
        console2.log("Asset:", address(vault.asset()));
        console2.log("Pool:", pool);
        console2.log("aToken:", aToken);
    }
}
