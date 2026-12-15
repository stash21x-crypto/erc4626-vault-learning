// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {Vault} from "../src/Vault.sol";
import {MockStrategy} from "../src/MockStrategy.sol";
import {IStrategy} from "../src/interfaces/IStrategy.sol";
import {MockERC20} from "./mocks/MockERC20.sol";

/// @notice Stateful invariant handler for deposits, withdrawals, donations, gains, losses, and liquidity changes.
contract Handler is Test {
    Vault public vault;
    MockERC20 public token;
    MockStrategy public strategy;

    address[3] public actors = [address(0xA1), address(0xA2), address(0xA3)];

    uint256 public ghostIn;
    uint256 public ghostOut;
    uint256 public ghostDonation;
    uint256 public ghostGain;
    uint256 public ghostLoss;
    bool public sharePriceDroppedWithoutLoss;

    constructor(Vault v, MockERC20 t, MockStrategy s) {
        vault = v;
        token = t;
        strategy = s;
        for (uint256 i; i < actors.length; i++) {
            vm.prank(actors[i]);
            t.approve(address(v), type(uint256).max);
        }
    }

    /// @dev price of 1e12 raw shares in assets; rounding makes this monotonic for non-loss actions
    function _price() internal view returns (uint256) {
        return vault.convertToAssets(1e12);
    }

    /// @dev Deposits a bounded amount for a selected actor and records assets entering the system.
    function deposit(uint256 actorSeed, uint256 amount) external {
        address actor = actors[actorSeed % actors.length];
        amount = bound(amount, 1, 1_000_000e6);
        token.mint(actor, amount);

        uint256 before = _price();
        vm.prank(actor);
        vault.deposit(amount, actor);
        ghostIn += amount;
        if (_price() < before) sharePriceDroppedWithoutLoss = true;
    }

    /// @dev Redeems a bounded share amount for a selected actor and records assets leaving the system.
    function redeem(uint256 actorSeed, uint256 sharesSeed) external {
        address actor = actors[actorSeed % actors.length];
        uint256 max = vault.maxRedeem(actor);
        if (max == 0) return;
        uint256 shares = bound(sharesSeed, 1, max);

        uint256 before = _price();
        vm.prank(actor);
        uint256 out = vault.redeem(shares, actor, actor);
        ghostOut += out;
        if (_price() < before) sharePriceDroppedWithoutLoss = true;
    }

    /// @dev Withdraws a bounded asset amount for a selected actor and records assets leaving the system.
    function withdraw(uint256 actorSeed, uint256 amountSeed) external {
        address actor = actors[actorSeed % actors.length];
        uint256 max = vault.maxWithdraw(actor);
        if (max == 0) return;
        uint256 amount = bound(amountSeed, 1, max);

        uint256 before = _price();
        vm.prank(actor);
        vault.withdraw(amount, actor, actor);
        ghostOut += amount;
        if (_price() < before) sharePriceDroppedWithoutLoss = true;
    }

    /// @dev Transfers unminted assets directly to the vault to model donations.
    function donate(uint256 actorSeed, uint256 amount) external {
        address actor = actors[actorSeed % actors.length];
        amount = bound(amount, 1, 1_000_000e6);
        token.mint(actor, amount);
        vm.prank(actor);
        token.transfer(address(vault), amount);
        ghostDonation += amount;
    }

    /// @dev Mints simulated strategy yield and records the gain for the conservation invariant.
    function gain(uint256 amount) external {
        amount = bound(amount, 0, 100_000e6);
        uint256 before = _price();
        token.mint(address(strategy), amount);
        ghostGain += amount;
        if (_price() < before) sharePriceDroppedWithoutLoss = true;
    }

    /// @dev Removes simulated strategy assets and records the loss for the conservation invariant.
    function loss(uint256 amount) external {
        uint256 bal = token.balanceOf(address(strategy));
        amount = bound(amount, 0, bal / 2);
        strategy.simulateLoss(amount);
        ghostLoss += amount;
    }

    /// @dev Changes strategy liquidity without changing the strategy's total asset balance.
    function setLiquidityCap(uint256 cap) external {
        strategy.setLiquidityCap(bound(cap, 0, 1_000_000e6));
    }

    function actorShareSum() external view returns (uint256 sum) {
        for (uint256 i; i < actors.length; i++) {
            sum += vault.balanceOf(actors[i]);
        }
    }
}

/// @notice Invariants for asset conservation, share accounting, share price, and ERC-4626 limits.
contract VaultInvariantTest is Test {
    MockERC20 token;
    Vault vault;
    MockStrategy strategy;
    Handler handler;

    /// @dev Creates the vault system and registers the randomized handler with Foundry.
    function setUp() public {
        token = new MockERC20();
        vault = new Vault(token, "Vault Share", "vSHR", address(this));
        strategy = new MockStrategy(token, address(vault));
        vault.setStrategy(IStrategy(address(strategy)));
        handler = new Handler(vault, token, strategy);
        targetContract(address(handler));
    }

    /// @dev Every token is accounted for: in + gains - losses - out == what the vault system holds.
    function invariant_conservationOfAssets() public view {
        uint256 held = token.balanceOf(address(vault)) + token.balanceOf(address(strategy));
        assertEq(
            held,
            handler.ghostIn() + handler.ghostDonation() + handler.ghostGain() - handler.ghostLoss() - handler.ghostOut()
        );
    }

    /// @dev Share accounting: user balances add up to total supply.
    function invariant_sharesSumToTotalSupply() public view {
        assertEq(handler.actorShareSum(), vault.totalSupply());
    }

    /// @dev Share price can only fall because of strategy losses, never because of user actions.
    function invariant_sharePriceNeverDropsWithoutLoss() public view {
        assertFalse(handler.sharePriceDroppedWithoutLoss());
    }

    /// @dev The vault can always pay every share it has issued (no losses case is covered by conservation;
    ///      here we check the headline number never exceeds real holdings).
    function invariant_claimsNeverExceedAssets() public view {
        assertLe(vault.convertToAssets(vault.totalSupply()), vault.totalAssets());
    }

    /// @dev ERC-4626 max functions stay within each owner's shares and current liquidity.
    function invariant_maxWithdrawAndRedeemAreBounded() public view {
        for (uint256 i; i < 3; i++) {
            address actor = handler.actors(i);
            uint256 shares = vault.balanceOf(actor);
            uint256 maxAssets = vault.maxWithdraw(actor);
            uint256 maxShares = vault.maxRedeem(actor);
            assertLe(maxAssets, vault.convertToAssets(shares));
            assertLe(maxShares, shares);
            assertLe(maxShares, vault.totalSupply());
            assertLe(vault.previewRedeem(maxShares), maxAssets);
        }
    }
}
