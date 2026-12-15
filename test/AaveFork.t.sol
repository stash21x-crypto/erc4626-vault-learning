// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Vault} from "../src/Vault.sol";
import {AaveV3Strategy, IAaveV3Pool} from "../src/AaveV3Strategy.sol";
import {IStrategy} from "../src/interfaces/IStrategy.sol";

/// @notice Mainnet-fork test against real Aave v3. Skipped automatically unless MAINNET_RPC_URL is set.
///   Run:  MAINNET_RPC_URL=<your key> forge test --match-contract AaveForkTest -vv
/// @dev !! VERIFY these addresses against Aave's official address book before trusting them !!
contract AaveForkTest is Test {
    address constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address constant AAVE_POOL = 0x87870Bca3F3fD6335C3F4ce8392D69350B4fA4E2;
    address constant A_USDC = 0x98C23E9d8f34FEFb1B7BD6a91B7FF122F4e16F5c;

    Vault vault;
    AaveV3Strategy strategy;
    address alice = address(0xA11CE);

    /// @dev Selects a mainnet fork when MAINNET_RPC_URL is set; otherwise marks this suite skipped.
    function setUp() public {
        string memory rpc = vm.envOr("MAINNET_RPC_URL", string(""));
        if (bytes(rpc).length == 0) vm.skip(true);
        vm.createSelectFork(rpc);

        vault = new Vault(IERC20(USDC), "Aave USDC Vault", "vaUSDC", address(this));
        strategy = new AaveV3Strategy(IERC20(USDC), IERC20(A_USDC), IAaveV3Pool(AAVE_POOL), address(vault));
        vault.setStrategy(IStrategy(address(strategy)));

        deal(USDC, alice, 100_000e6);
        vm.prank(alice);
        IERC20(USDC).approve(address(vault), type(uint256).max);
    }

    /// @notice Confirms a supplied USDC position accrues yield and can be redeemed after time passes.
    function test_depositEarnsAaveYield() public {
        vm.prank(alice);
        uint256 shares = vault.deposit(100_000e6, alice);
        uint256 start = vault.totalAssets();
        assertApproxEqAbs(start, 100_000e6, 2);

        vm.warp(block.timestamp + 30 days);
        assertGt(vault.totalAssets(), start, "aToken balance grew");

        vm.prank(alice);
        uint256 out = vault.redeem(shares, alice, alice);
        assertGt(out, 100_000e6, "alice earned yield");
    }
}
