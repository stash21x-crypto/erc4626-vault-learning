// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC4626} from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IStrategy} from "./interfaces/IStrategy.sol";

/// @title Vault
/// @notice ERC-4626 yield vault that routes all deposited assets into one swappable strategy.
/// @dev Educational, unaudited. Not for production use.
///      Supports plain ERC-20 assets only (no fee-on-transfer or rebasing tokens).
contract Vault is ERC4626, Ownable2Step, ReentrancyGuard {
    using SafeERC20 for IERC20;

    /// @notice Active strategy; address(0) means assets simply sit idle in the vault.
    IStrategy public strategy;

    event StrategyChanged(address indexed oldStrategy, address indexed newStrategy);

    error AssetMismatch();
    error StrategyWithdrawalMismatch(uint256 requested, uint256 reported, uint256 received);
    error StrategyMigrationIncomplete(uint256 expected, uint256 reported, uint256 received, uint256 remaining);

    constructor(IERC20 asset_, string memory name_, string memory symbol_, address owner_)
        ERC20(name_, symbol_)
        ERC4626(asset_)
        Ownable(owner_)
    {}

    // ------------------------------------------------------------------ accounting

    /// @dev Virtual shares/assets offset (10**6). Makes the classic first-depositor
    ///      "inflation" attack unprofitable. See test/InflationAttack.t.sol.
    function _decimalsOffset() internal pure override returns (uint8) {
        return 6;
    }

    /// @notice Idle assets plus whatever the strategy reports. Share price is built on this.
    function totalAssets() public view override returns (uint256) {
        uint256 idle = IERC20(asset()).balanceOf(address(this));
        if (address(strategy) == address(0)) return idle;
        return idle + strategy.totalAssets();
    }

    // ------------------------------------------------------------------ limits

    function _availableLiquidity() internal view returns (uint256) {
        uint256 idle = IERC20(asset()).balanceOf(address(this));
        if (address(strategy) == address(0)) return idle;
        uint256 strategyAssets = strategy.totalAssets();
        uint256 strategyLiquidity = strategy.maxWithdraw();
        // A strategy must not be able to advertise more withdrawable assets than it owns.
        return idle + Math.min(strategyAssets, strategyLiquidity);
    }

    /// @dev Cap by what can really be paid out now, so withdrawals don't revert unexpectedly.
    function maxWithdraw(address owner_) public view override returns (uint256) {
        return Math.min(super.maxWithdraw(owner_), _availableLiquidity());
    }

    function maxRedeem(address owner_) public view override returns (uint256) {
        uint256 shares = balanceOf(owner_);
        uint256 liquidity = _availableLiquidity();
        // If the vault can pay out everything the owner's shares are worth, allow a full redeem.
        // (Converting liquidity -> shares rounds down and could otherwise leave a few shares stuck.)
        if (convertToAssets(shares) <= liquidity) return shares;
        return _convertToShares(liquidity, Math.Rounding.Floor);
    }

    // Guard the external ERC-4626 entry points so callbacks cannot enter another
    // deposit, mint, withdrawal, or redemption while an operation is in progress.
    function deposit(uint256 assets, address receiver) public override nonReentrant returns (uint256) {
        return super.deposit(assets, receiver);
    }

    function mint(uint256 shares, address receiver) public override nonReentrant returns (uint256) {
        return super.mint(shares, receiver);
    }

    function withdraw(uint256 assets, address receiver, address owner_) public override nonReentrant returns (uint256) {
        return super.withdraw(assets, receiver, owner_);
    }

    function redeem(uint256 shares, address receiver, address owner_) public override nonReentrant returns (uint256) {
        return super.redeem(shares, receiver, owner_);
    }

    // ------------------------------------------------------------------ hooks

    function _deposit(address caller, address receiver, uint256 assets, uint256 shares) internal override {
        super._deposit(caller, receiver, assets, shares);
        _invest();
    }

    function _withdraw(address caller, address receiver, address owner_, uint256 assets, uint256 shares)
        internal
        override
    {
        uint256 idle = IERC20(asset()).balanceOf(address(this));
        if (idle < assets && address(strategy) != address(0)) {
            uint256 requested = assets - idle;
            uint256 balanceBefore = IERC20(asset()).balanceOf(address(this));
            uint256 reported = strategy.withdraw(requested);
            uint256 received = IERC20(asset()).balanceOf(address(this)) - balanceBefore;
            if (received < requested || reported != received) {
                revert StrategyWithdrawalMismatch(requested, reported, received);
            }
        }
        super._withdraw(caller, receiver, owner_, assets, shares);
    }

    function _invest() internal {
        if (address(strategy) == address(0)) return;
        uint256 idle = IERC20(asset()).balanceOf(address(this));
        if (idle == 0) return;
        IERC20(asset()).safeTransfer(address(strategy), idle);
        strategy.deposit(idle);
    }

    // ------------------------------------------------------------------ admin

    /// @notice Swap strategies: pull everything out of the old one, put it into the new one.
    function setStrategy(IStrategy newStrategy) external onlyOwner nonReentrant {
        if (address(newStrategy) != address(0) && newStrategy.asset() != asset()) revert AssetMismatch();

        IStrategy old = strategy;
        if (address(old) != address(0)) {
            uint256 bal = old.totalAssets();
            if (bal > 0) {
                uint256 balanceBefore = IERC20(asset()).balanceOf(address(this));
                uint256 reported = old.withdraw(bal);
                uint256 received = IERC20(asset()).balanceOf(address(this)) - balanceBefore;
                uint256 remaining = old.totalAssets();
                if (reported != bal || received != bal || remaining != 0) {
                    revert StrategyMigrationIncomplete(bal, reported, received, remaining);
                }
            }
        }
        strategy = newStrategy;
        _invest();
        emit StrategyChanged(address(old), address(newStrategy));
    }
}
