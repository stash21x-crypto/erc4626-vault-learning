// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Minimal interface a yield strategy must implement to plug into the Vault.
/// Flow: the Vault transfers tokens to the strategy, then calls `deposit(amount)`.
/// On withdrawal, the strategy sends tokens straight back to the Vault.
interface IStrategy {
    /// @return the underlying token the strategy accepts (must equal the Vault's asset)
    function asset() external view returns (address);

    /// @notice Put `amount` (already transferred to this contract) to work.
    function deposit(uint256 amount) external;

    /// @notice Return up to `amount` of the asset to the Vault.
    /// @return withdrawn the amount actually sent to the Vault
    function withdraw(uint256 amount) external returns (uint256 withdrawn);

    /// @return total value of everything the strategy holds, in asset units
    function totalAssets() external view returns (uint256);

    /// @return the most the strategy can pay out right now (liquidity-limited)
    function maxWithdraw() external view returns (uint256);
}
