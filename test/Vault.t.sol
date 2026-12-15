// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Vault} from "../src/Vault.sol";
import {MockStrategy} from "../src/MockStrategy.sol";
import {IStrategy} from "../src/interfaces/IStrategy.sol";
import {MockERC20} from "./mocks/MockERC20.sol";

/// @notice Unit and fuzz tests for vault accounting, liquidity limits, and strategy management.
contract VaultTest is Test {
    MockERC20 token;
    Vault vault;
    MockStrategy strategy;

    address owner = address(0x0123);
    address alice = address(0xA11CE);
    address bob = address(0xB0B);

    /// @dev Deploys a 6-decimal test asset, vault, and initial mock strategy for each test.
    function setUp() public {
        token = new MockERC20();
        vault = new Vault(token, "Vault Share", "vSHR", owner);
        strategy = new MockStrategy(token, address(vault));
        vm.prank(owner);
        vault.setStrategy(IStrategy(address(strategy)));

        token.mint(alice, 1_000_000e6);
        token.mint(bob, 1_000_000e6);
        vm.prank(alice);
        token.approve(address(vault), type(uint256).max);
        vm.prank(bob);
        token.approve(address(vault), type(uint256).max);
    }

    // ---------------------------------------------------------------- basics

    function test_depositInvestsEverythingIntoStrategy() public {
        vm.prank(alice);
        vault.deposit(1_000e6, alice);
        assertEq(token.balanceOf(address(vault)), 0, "no idle funds");
        assertEq(token.balanceOf(address(strategy)), 1_000e6);
        assertEq(vault.totalAssets(), 1_000e6);
    }

    function test_redeemReturnsDeposit() public {
        vm.startPrank(alice);
        uint256 shares = vault.deposit(1_000e6, alice);
        uint256 out = vault.redeem(shares, alice, alice);
        vm.stopPrank();
        assertLe(out, 1_000e6, "never more than deposited");
        assertApproxEqAbs(out, 1_000e6, 2);
    }

    function test_emptyAndNearlyEmptyVaultUseVirtualOffset() public {
        assertEq(vault.previewDeposit(1), 1e6);

        token.mint(address(vault), 1);
        assertEq(vault.previewDeposit(1), 500_000);
    }

    function test_zeroAmountOperationsDoNotChangeAccounting() public {
        uint256 supplyBefore = vault.totalSupply();
        uint256 assetsBefore = vault.totalAssets();
        vm.startPrank(alice);
        assertEq(vault.deposit(0, alice), 0);
        assertEq(vault.mint(0, alice), 0);
        assertEq(vault.withdraw(0, alice, alice), 0);
        assertEq(vault.redeem(0, alice, alice), 0);
        vm.stopPrank();
        assertEq(vault.totalSupply(), supplyBefore);
        assertEq(vault.totalAssets(), assetsBefore);
    }

    function test_donationRaisesSharePriceWithoutMintingShares() public {
        vm.prank(alice);
        uint256 shares = vault.deposit(1_000e6, alice);
        uint256 supplyBefore = vault.totalSupply();
        uint256 sharesForDepositBefore = vault.previewDeposit(1_000e6);

        token.mint(address(vault), 1_000e6);

        assertEq(vault.totalSupply(), supplyBefore);
        assertEq(vault.balanceOf(alice), shares);
        assertLt(vault.previewDeposit(1_000e6), sharesForDepositBefore);
    }

    function test_mintAndWithdraw() public {
        uint256 balBefore = token.balanceOf(alice);
        vm.startPrank(alice);
        vault.mint(5_000e12, alice); // shares have 12 decimals (6 asset + 6 offset) -> ~5_000e6 assets
        vault.withdraw(vault.maxWithdraw(alice), alice, alice);
        vm.stopPrank();
        assertLe(token.balanceOf(alice), balBefore, "no free money");
        assertApproxEqAbs(token.balanceOf(alice), balBefore, 5);
    }

    // ---------------------------------------------------------------- yield & loss

    function test_gainRaisesSharePrice() public {
        vm.prank(alice);
        uint256 shares = vault.deposit(1_000e6, alice);

        token.mint(address(strategy), 100e6); // strategy earns 10%

        vm.prank(alice);
        uint256 out = vault.redeem(shares, alice, alice);
        assertApproxEqAbs(out, 1_100e6, 5);
    }

    function test_lossLowersSharePriceHonestly() public {
        vm.prank(alice);
        uint256 shares = vault.deposit(1_000e6, alice);

        strategy.simulateLoss(200e6); // strategy loses 20%

        vm.prank(alice);
        uint256 out = vault.redeem(shares, alice, alice);
        assertApproxEqAbs(out, 800e6, 5);
    }

    function test_laterDepositorDoesNotStealEarlierGains() public {
        vm.prank(alice);
        vault.deposit(1_000e6, alice);
        token.mint(address(strategy), 1_000e6); // alice's money doubles

        vm.prank(bob);
        uint256 bobShares = vault.deposit(1_000e6, bob);

        // bob just deposited 1000 into a vault now worth 2000 for alice; he should get ~1000 back, not ~2000
        vm.prank(bob);
        uint256 bobOut = vault.redeem(bobShares, bob, bob);
        assertLe(bobOut, 1_000e6);
        assertApproxEqAbs(bobOut, 1_000e6, 5);
    }

    // ---------------------------------------------------------------- liquidity

    function test_maxWithdrawCappedByStrategyLiquidity() public {
        vm.prank(alice);
        vault.deposit(1_000e6, alice);

        strategy.setLiquidityCap(300e6); // pool only has 300 available

        assertEq(vault.maxWithdraw(alice), 300e6);
        assertLe(vault.convertToAssets(vault.maxRedeem(alice)), 300e6);

        vm.prank(alice);
        vault.withdraw(300e6, alice, alice); // works
        assertEq(token.balanceOf(alice), 1_000_000e6 - 1_000e6 + 300e6);
    }

    // ---------------------------------------------------------------- admin

    function test_onlyOwnerCanSetStrategy() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        vault.setStrategy(IStrategy(address(0)));
    }

    function test_setStrategyMigratesFunds() public {
        vm.prank(alice);
        vault.deposit(1_000e6, alice);

        MockStrategy newStrategy = new MockStrategy(token, address(vault));
        vm.prank(owner);
        vault.setStrategy(IStrategy(address(newStrategy)));

        assertEq(token.balanceOf(address(strategy)), 0);
        assertEq(token.balanceOf(address(newStrategy)), 1_000e6);
        assertEq(vault.totalAssets(), 1_000e6);
    }

    function test_setStrategyRejectsWrongAsset() public {
        MockERC20 other = new MockERC20();
        MockStrategy wrong = new MockStrategy(other, address(vault));
        vm.prank(owner);
        vm.expectRevert(Vault.AssetMismatch.selector);
        vault.setStrategy(IStrategy(address(wrong)));
    }

    function test_removingStrategyLeavesFundsIdle() public {
        vm.prank(alice);
        vault.deposit(1_000e6, alice);
        vm.prank(owner);
        vault.setStrategy(IStrategy(address(0)));
        assertEq(token.balanceOf(address(vault)), 1_000e6);
        assertEq(vault.totalAssets(), 1_000e6);
    }

    // ---------------------------------------------------------------- fuzz

    /// @dev A deposit followed by a full redeem must never return more than was put in.
    function testFuzz_roundTripNeverProfits(uint256 amount) public {
        amount = bound(amount, 1, 500_000e6);
        vm.startPrank(alice);
        uint256 shares = vault.deposit(amount, alice);
        uint256 out = vault.redeem(shares, alice, alice);
        vm.stopPrank();
        assertLe(out, amount);
    }

    /// @dev Rounding in both conversion directions must favor the vault.
    function testFuzz_convertRoundTripFavorsVault(uint256 assets) public {
        assets = bound(assets, 0, 1e18);
        vm.prank(alice);
        vault.deposit(10_000e6, alice);
        assertLe(vault.convertToAssets(vault.convertToShares(assets)), assets);
    }

    /// @dev preview functions must match what actually happens.
    function testFuzz_previewDepositMatchesDeposit(uint256 amount) public {
        amount = bound(amount, 1, 500_000e6);
        uint256 preview = vault.previewDeposit(amount);
        vm.prank(alice);
        assertEq(vault.deposit(amount, alice), preview);
    }

    function testFuzz_previewRedeemMatchesRedeem(uint256 amount) public {
        amount = bound(amount, 1, 500_000e6);
        vm.startPrank(alice);
        uint256 shares = vault.deposit(amount, alice);
        uint256 preview = vault.previewRedeem(shares);
        assertEq(vault.redeem(shares, alice, alice), preview);
        vm.stopPrank();
    }

    /// @dev Reported liquidity limits never let an owner withdraw or redeem beyond available funds.
    function testFuzz_liquidityLimitsAreConsistent(uint256 amount, uint256 liquidity) public {
        amount = bound(amount, 1, 500_000e6);
        vm.prank(alice);
        vault.deposit(amount, alice);
        liquidity = bound(liquidity, 0, amount);
        strategy.setLiquidityCap(liquidity);

        uint256 maxAssets = vault.maxWithdraw(alice);
        uint256 maxShares = vault.maxRedeem(alice);
        assertLe(maxAssets, liquidity);
        assertLe(maxShares, vault.balanceOf(alice));
        assertLe(vault.previewRedeem(maxShares), maxAssets);
    }

    /// @dev Even with a large donation and a changed strategy liquidity cap, conversions stay solvent.
    function testFuzz_donationAndLiquidityDoNotOverstateOwnerClaims(uint256 amount, uint256 donation, uint256 liquidity)
        public
    {
        amount = bound(amount, 1, 500_000e6);
        donation = bound(donation, 0, 500_000e6);
        vm.prank(alice);
        vault.deposit(amount, alice);
        token.mint(address(vault), donation);
        liquidity = bound(liquidity, 0, amount);
        strategy.setLiquidityCap(liquidity);

        uint256 maxAssets = vault.maxWithdraw(alice);
        uint256 maxShares = vault.maxRedeem(alice);
        assertLe(maxAssets, vault.convertToAssets(vault.balanceOf(alice)));
        assertLe(maxAssets, token.balanceOf(address(vault)) + liquidity);
        assertLe(maxShares, vault.balanceOf(alice));
        assertLe(vault.previewRedeem(maxShares), maxAssets);
    }

    /// @dev Two users in the same vault can't extract more than the vault holds.
    function testFuzz_twoUsersAreSolvent(uint256 a, uint256 b, uint256 gain) public {
        a = bound(a, 1e6, 500_000e6);
        b = bound(b, 1e6, 500_000e6);
        gain = bound(gain, 0, 100_000e6);

        vm.prank(alice);
        uint256 sa = vault.deposit(a, alice);
        vm.prank(bob);
        uint256 sb = vault.deposit(b, bob);
        token.mint(address(strategy), gain);

        vm.prank(alice);
        uint256 outA = vault.redeem(sa, alice, alice);
        vm.prank(bob);
        uint256 outB = vault.redeem(sb, bob, bob);

        assertLe(outA + outB, a + b + gain);
    }

    function test_redeemCannotExceedOwnersShares() public {
        vm.prank(alice);
        uint256 shares = vault.deposit(1_000e6, alice);

        vm.prank(alice);
        vm.expectRevert();
        vault.redeem(shares + 1, alice, alice);
    }
}
