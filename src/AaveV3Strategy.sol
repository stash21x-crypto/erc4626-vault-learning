// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IStrategy} from "./interfaces/IStrategy.sol";

interface IAaveV3Pool {
    function supply(address asset, uint256 amount, address onBehalfOf, uint16 referralCode) external;
    function withdraw(address asset, uint256 amount, address to) external returns (uint256);
}

/// @notice Supplies the vault's asset to Aave v3. The aToken balance grows on its own,
///         so yield "auto-compounds" with no harvest call. Educational, unaudited.
contract AaveV3Strategy is IStrategy {
    using SafeERC20 for IERC20;

    IERC20 private immutable _asset;
    IERC20 public immutable aToken;
    IAaveV3Pool public immutable pool;
    address public immutable vault;

    error OnlyVault();

    constructor(IERC20 asset_, IERC20 aToken_, IAaveV3Pool pool_, address vault_) {
        _asset = asset_;
        aToken = aToken_;
        pool = pool_;
        vault = vault_;
    }

    modifier onlyVault() {
        if (msg.sender != vault) revert OnlyVault();
        _;
    }

    function asset() external view returns (address) {
        return address(_asset);
    }

    function deposit(uint256 amount) external onlyVault {
        _asset.forceApprove(address(pool), amount);
        pool.supply(address(_asset), amount, address(this), 0);
    }

    function withdraw(uint256 amount) external onlyVault returns (uint256) {
        return pool.withdraw(address(_asset), amount, vault);
    }

    function totalAssets() public view returns (uint256) {
        return aToken.balanceOf(address(this));
    }

    /// @dev Limited by the cash actually sitting in the Aave reserve (held by the aToken contract).
    function maxWithdraw() external view returns (uint256) {
        uint256 bal = totalAssets();
        uint256 cash = _asset.balanceOf(address(aToken));
        return bal < cash ? bal : cash;
    }
}
