// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IStrategy} from "./interfaces/IStrategy.sol";

/// @notice Test strategy. Gains = mint/transfer tokens to it; losses = `simulateLoss`;
///         `setLiquidityCap` simulates an illiquid lending pool. NOT for production.
contract MockStrategy is IStrategy {
    using SafeERC20 for IERC20;

    IERC20 private immutable _asset;
    address public immutable vault;
    uint256 public liquidityCap = type(uint256).max;

    error OnlyVault();

    constructor(IERC20 asset_, address vault_) {
        _asset = asset_;
        vault = vault_;
    }

    modifier onlyVault() {
        if (msg.sender != vault) revert OnlyVault();
        _;
    }

    function asset() external view returns (address) {
        return address(_asset);
    }

    function deposit(uint256) external onlyVault {}

    function withdraw(uint256 amount) external onlyVault returns (uint256 withdrawn) {
        withdrawn = _min(_min(amount, _asset.balanceOf(address(this))), liquidityCap);
        _asset.safeTransfer(vault, withdrawn);
    }

    function totalAssets() external view returns (uint256) {
        return _asset.balanceOf(address(this));
    }

    function maxWithdraw() external view returns (uint256) {
        return _min(_asset.balanceOf(address(this)), liquidityCap);
    }

    function simulateLoss(uint256 amount) external {
        _asset.safeTransfer(address(0xdead), amount);
    }

    function setLiquidityCap(uint256 cap) external {
        liquidityCap = cap;
    }

    function _min(uint256 a, uint256 b) private pure returns (uint256) {
        return a < b ? a : b;
    }
}
