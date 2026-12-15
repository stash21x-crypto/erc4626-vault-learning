// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Vault} from "../src/Vault.sol";
import {IStrategy} from "../src/interfaces/IStrategy.sol";

/// @notice Test token that can reject transfers or attempt a vault callback during transfers.
contract RejectingERC20 is ERC20 {
    address public blockedRecipient;
    Vault private callbackVault;
    address public callbackOwner;
    bool public callbackEnabled;
    bool public callbackAttempted;
    bool public callbackSucceeded;
    bool public callbackRejectedByGuard;

    error RejectedRecipient();

    constructor() ERC20("Rejecting USD", "rUSD") {}

    function decimals() public pure override returns (uint8) {
        return 6;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function setBlockedRecipient(address recipient) external {
        blockedRecipient = recipient;
    }

    function configureCallback(Vault vault_, address owner_, bool enabled) external {
        callbackVault = vault_;
        callbackOwner = owner_;
        callbackEnabled = enabled;
        callbackAttempted = false;
        callbackSucceeded = false;
        callbackRejectedByGuard = false;
    }

    function _update(address from, address to, uint256 value) internal override {
        if (to == blockedRecipient && to != address(0)) revert RejectedRecipient();
        super._update(from, to, value);

        if (callbackEnabled && !callbackAttempted && (to == address(callbackVault) || from == address(callbackVault))) {
            callbackAttempted = true;
            uint256 shares = callbackVault.balanceOf(callbackOwner);
            bytes memory result;
            (callbackSucceeded, result) = address(callbackVault)
                .call(abi.encodeWithSignature("redeem(uint256,address,address)", shares, address(this), callbackOwner));
            callbackRejectedByGuard = _isGuardRevert(result);
        }
    }

    function _isGuardRevert(bytes memory result) private pure returns (bool) {
        if (result.length < 4) return false;
        bytes4 selector;
        assembly ("memory-safe") {
            selector := mload(add(result, 0x20))
        }
        return selector == ReentrancyGuard.ReentrancyGuardReentrantCall.selector;
    }
}

/// @notice Test strategy that can attempt reentrant vault calls or reject withdrawals.
contract CallbackStrategy is IStrategy {
    using SafeERC20 for IERC20;

    IERC20 private immutable _asset;
    Vault private immutable _vault;
    address public callbackOwner;
    bool public callbackEnabled;
    bool public callbackAttempted;
    bool public callbackSucceeded;
    bool public callbackRejectedByGuard;
    bool public withdrawalsDisabled;

    error OnlyVault();
    error WithdrawalDisabled();

    constructor(IERC20 asset_, Vault vault_) {
        _asset = asset_;
        _vault = vault_;
    }

    modifier onlyVault() {
        if (msg.sender != address(_vault)) revert OnlyVault();
        _;
    }

    function asset() external view returns (address) {
        return address(_asset);
    }

    function deposit(uint256) external onlyVault {
        _attemptCallback();
    }

    function withdraw(uint256 amount) external onlyVault returns (uint256 withdrawn) {
        if (withdrawalsDisabled) revert WithdrawalDisabled();
        withdrawn = amount < _asset.balanceOf(address(this)) ? amount : _asset.balanceOf(address(this));
        _asset.safeTransfer(address(_vault), withdrawn);
        _attemptCallback();
    }

    function totalAssets() external view returns (uint256) {
        return _asset.balanceOf(address(this));
    }

    function maxWithdraw() external view returns (uint256) {
        return _asset.balanceOf(address(this));
    }

    function configureCallback(address owner_, bool enabled) external {
        callbackOwner = owner_;
        callbackEnabled = enabled;
        callbackAttempted = false;
        callbackSucceeded = false;
        callbackRejectedByGuard = false;
    }

    function setWithdrawalsDisabled(bool disabled) external {
        withdrawalsDisabled = disabled;
    }

    function _attemptCallback() private {
        if (!callbackEnabled || callbackAttempted) return;

        callbackAttempted = true;
        uint256 shares = _vault.balanceOf(callbackOwner);
        bytes memory result;
        (callbackSucceeded, result) = address(_vault)
            .call(abi.encodeWithSignature("redeem(uint256,address,address)", shares, address(this), callbackOwner));
        callbackRejectedByGuard = _isGuardRevert(result);
    }

    function _isGuardRevert(bytes memory result) private pure returns (bool) {
        if (result.length < 4) return false;
        bytes4 selector;
        assembly ("memory-safe") {
            selector := mload(add(result, 0x20))
        }
        return selector == ReentrancyGuard.ReentrancyGuardReentrantCall.selector;
    }
}

/// @notice Test strategy that can advertise false liquidity or return only part of a request.
contract PartialWithdrawalStrategy is IStrategy {
    using SafeERC20 for IERC20;

    IERC20 private immutable _asset;
    Vault private immutable _vault;
    uint256 public withdrawalLimit = type(uint256).max;
    uint256 public advertisedLiquidity = type(uint256).max;

    constructor(IERC20 asset_, Vault vault_) {
        _asset = asset_;
        _vault = vault_;
    }

    modifier onlyVault() {
        require(msg.sender == address(_vault), "only vault");
        _;
    }

    function asset() external view returns (address) {
        return address(_asset);
    }
    function deposit(uint256) external onlyVault {}

    function withdraw(uint256 amount) external onlyVault returns (uint256 withdrawn) {
        withdrawn = amount;
        if (withdrawn > withdrawalLimit) withdrawn = withdrawalLimit;
        uint256 balance = _asset.balanceOf(address(this));
        if (withdrawn > balance) withdrawn = balance;
        _asset.safeTransfer(address(_vault), withdrawn);
    }

    function totalAssets() external view returns (uint256) {
        return _asset.balanceOf(address(this));
    }

    function maxWithdraw() external view returns (uint256) {
        return advertisedLiquidity;
    }

    function setWithdrawalLimit(uint256 limit) external {
        withdrawalLimit = limit;
    }

    function setAdvertisedLiquidity(uint256 amount) external {
        advertisedLiquidity = amount;
    }
}

/// @notice Adversarial tests for callbacks, failed token transfers, liquidity reports, and migrations.
contract VaultAdversarialTest is Test {
    address private alice = address(0xA11CE);
    address private bob = address(0xB0B);

    function test_strategyCallbackDuringDepositCannotRedeemAnotherOwnersShares() public {
        (Vault vault, RejectingERC20 token, CallbackStrategy strategy) = _deploy();
        _fundAndApprove(vault, token);

        vm.prank(alice);
        vault.deposit(1_000e6, alice);
        uint256 aliceShares = vault.balanceOf(alice);
        strategy.configureCallback(alice, true);

        vm.prank(bob);
        vault.deposit(1_000e6, bob);

        assertTrue(strategy.callbackAttempted());
        assertFalse(strategy.callbackSucceeded());
        assertTrue(strategy.callbackRejectedByGuard());
        assertEq(vault.balanceOf(alice), aliceShares);
        assertEq(vault.totalAssets(), 2_000e6);
    }

    function test_strategyCallbackDuringWithdrawalCannotRedeemAnotherOwnersShares() public {
        (Vault vault, RejectingERC20 token, CallbackStrategy strategy) = _deploy();
        _fundAndApprove(vault, token);

        vm.prank(alice);
        vault.deposit(1_000e6, alice);
        vm.prank(bob);
        vault.deposit(1_000e6, bob);
        uint256 aliceShares = vault.balanceOf(alice);
        uint256 bobShares = vault.balanceOf(bob);
        strategy.configureCallback(bob, true);

        vm.prank(alice);
        vault.redeem(aliceShares, alice, alice);

        assertTrue(strategy.callbackAttempted());
        assertFalse(strategy.callbackSucceeded());
        assertTrue(strategy.callbackRejectedByGuard());
        assertEq(vault.balanceOf(bob), bobShares);
        assertEq(vault.balanceOf(alice), 0);
    }

    function test_callbacksDuringMintAndWithdrawAreRejected() public {
        (Vault vault, RejectingERC20 token, CallbackStrategy strategy) = _deploy();
        _fundAndApprove(vault, token);

        vm.prank(alice);
        vault.deposit(1_000e6, alice);
        strategy.configureCallback(alice, true);

        vm.prank(bob);
        vault.mint(1_000e12, bob);
        assertTrue(strategy.callbackRejectedByGuard());

        strategy.configureCallback(bob, true);
        vm.prank(alice);
        vault.withdraw(100e6, alice, alice);
        assertTrue(strategy.callbackRejectedByGuard());
    }

    function test_strategyCannotReenterVaultDuringStrategyMigration() public {
        (Vault vault, RejectingERC20 token, CallbackStrategy oldStrategy) = _deploy();
        _fundAndApprove(vault, token);

        vm.prank(alice);
        vault.deposit(1_000e6, alice);
        oldStrategy.configureCallback(alice, true);

        CallbackStrategy newStrategy = new CallbackStrategy(token, vault);
        vault.setStrategy(IStrategy(address(newStrategy)));

        assertTrue(oldStrategy.callbackAttempted());
        assertTrue(oldStrategy.callbackRejectedByGuard());
        assertEq(vault.totalAssets(), 1_000e6);
    }

    function test_assetCallbackDuringDepositCannotRedeemAnotherOwnersShares() public {
        (Vault vault, RejectingERC20 token,) = _deploy();
        _fundAndApprove(vault, token);

        vm.prank(alice);
        vault.deposit(1_000e6, alice);
        uint256 aliceShares = vault.balanceOf(alice);
        token.configureCallback(vault, alice, true);

        vm.prank(bob);
        vault.deposit(1_000e6, bob);

        assertTrue(token.callbackAttempted());
        assertFalse(token.callbackSucceeded());
        assertTrue(token.callbackRejectedByGuard());
        assertEq(vault.balanceOf(alice), aliceShares);
    }

    function test_assetCallbackDuringWithdrawalCannotRedeemAnotherOwnersShares() public {
        (Vault vault, RejectingERC20 token,) = _deploy();
        _fundAndApprove(vault, token);

        vm.prank(alice);
        uint256 aliceShares = vault.deposit(1_000e6, alice);
        vm.prank(bob);
        vault.deposit(1_000e6, bob);
        uint256 bobShares = vault.balanceOf(bob);
        token.configureCallback(vault, bob, true);

        vm.prank(alice);
        vault.redeem(aliceShares, alice, alice);

        assertTrue(token.callbackAttempted());
        assertFalse(token.callbackSucceeded());
        assertTrue(token.callbackRejectedByGuard());
        assertEq(vault.balanceOf(bob), bobShares);
    }

    function test_revertingRecipientDoesNotBlockAnotherUsersWithdrawal() public {
        (Vault vault, RejectingERC20 token,) = _deploy();
        _fundAndApprove(vault, token);
        address rejectingRecipient = address(0xBAD);

        vm.prank(alice);
        uint256 aliceShares = vault.deposit(1_000e6, alice);
        vm.prank(bob);
        uint256 bobShares = vault.deposit(1_000e6, bob);
        token.setBlockedRecipient(rejectingRecipient);

        vm.prank(alice);
        vm.expectRevert(RejectingERC20.RejectedRecipient.selector);
        vault.redeem(aliceShares, rejectingRecipient, alice);
        assertEq(vault.balanceOf(alice), aliceShares);

        vm.prank(bob);
        vault.redeem(bobShares, bob, bob);
        assertEq(vault.balanceOf(bob), 0);
    }

    function test_revertingAssetTransferLeavesDepositStateUnchanged() public {
        (Vault vault, RejectingERC20 token,) = _deploy();
        _fundAndApprove(vault, token);
        token.setBlockedRecipient(address(vault));

        vm.prank(alice);
        vm.expectRevert(RejectingERC20.RejectedRecipient.selector);
        vault.deposit(1_000e6, alice);

        assertEq(vault.balanceOf(alice), 0);
        assertEq(vault.totalSupply(), 0);
        assertEq(vault.totalAssets(), 0);
    }

    function test_failedStrategyWithdrawalDoesNotPreventIdleLiquidityWithdrawal() public {
        (Vault vault, RejectingERC20 token, CallbackStrategy strategy) = _deploy();
        _fundAndApprove(vault, token);

        vm.prank(alice);
        vault.deposit(1_000e6, alice);
        vm.prank(bob);
        vault.deposit(1_000e6, bob);
        token.mint(address(vault), 1_500e6);
        strategy.setWithdrawalsDisabled(true);

        uint256 aliceShares = vault.balanceOf(alice);
        vm.prank(alice);
        vm.expectRevert(CallbackStrategy.WithdrawalDisabled.selector);
        vault.withdraw(1_600e6, alice, alice);
        assertEq(vault.balanceOf(alice), aliceShares);

        vm.prank(bob);
        vault.withdraw(1_000e6, bob, bob);
        assertEq(token.balanceOf(bob), 2_000e6);
    }

    function test_maxWithdrawNeverExceedsStrategyAssetsWhenStrategyLiesAboutLiquidity() public {
        RejectingERC20 token = new RejectingERC20();
        Vault vault = new Vault(token, "Vault Share", "vSHR", address(this));
        PartialWithdrawalStrategy strategy = new PartialWithdrawalStrategy(token, vault);
        vault.setStrategy(IStrategy(address(strategy)));
        token.mint(alice, 1_000e6);
        vm.prank(alice);
        token.approve(address(vault), type(uint256).max);
        vm.prank(alice);
        vault.deposit(1_000e6, alice);
        strategy.setAdvertisedLiquidity(type(uint256).max);

        assertEq(vault.maxWithdraw(alice), 1_000e6);
    }

    function test_underDeliveringStrategyWithdrawalRevertsAndRollsBack() public {
        RejectingERC20 token = new RejectingERC20();
        Vault vault = new Vault(token, "Vault Share", "vSHR", address(this));
        PartialWithdrawalStrategy strategy = new PartialWithdrawalStrategy(token, vault);
        vault.setStrategy(IStrategy(address(strategy)));
        token.mint(alice, 1_000e6);
        vm.prank(alice);
        token.approve(address(vault), type(uint256).max);
        vm.prank(alice);
        uint256 shares = vault.deposit(1_000e6, alice);
        strategy.setWithdrawalLimit(400e6);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Vault.StrategyWithdrawalMismatch.selector, 500e6, 400e6, 400e6));
        vault.withdraw(500e6, alice, alice);

        assertEq(vault.balanceOf(alice), shares);
        assertEq(token.balanceOf(address(strategy)), 1_000e6);
        assertEq(token.balanceOf(alice), 0);
    }

    function test_partialStrategyMigrationRevertsWithoutOrphaningFunds() public {
        RejectingERC20 token = new RejectingERC20();
        Vault vault = new Vault(token, "Vault Share", "vSHR", address(this));
        PartialWithdrawalStrategy oldStrategy = new PartialWithdrawalStrategy(token, vault);
        vault.setStrategy(IStrategy(address(oldStrategy)));
        token.mint(alice, 1_000e6);
        vm.prank(alice);
        token.approve(address(vault), type(uint256).max);
        vm.prank(alice);
        vault.deposit(1_000e6, alice);
        oldStrategy.setWithdrawalLimit(600e6);
        PartialWithdrawalStrategy newStrategy = new PartialWithdrawalStrategy(token, vault);

        vm.expectRevert(
            abi.encodeWithSelector(Vault.StrategyMigrationIncomplete.selector, 1_000e6, 600e6, 600e6, 400e6)
        );
        vault.setStrategy(IStrategy(address(newStrategy)));

        assertEq(address(vault.strategy()), address(oldStrategy));
        assertEq(token.balanceOf(address(oldStrategy)), 1_000e6);
        assertEq(token.balanceOf(address(newStrategy)), 0);
        assertEq(vault.totalAssets(), 1_000e6);
    }

    /// @dev Creates a vault with a callback-capable strategy and rejecting test token.
    function _deploy() private returns (Vault vault, RejectingERC20 token, CallbackStrategy strategy) {
        token = new RejectingERC20();
        vault = new Vault(token, "Vault Share", "vSHR", address(this));
        strategy = new CallbackStrategy(token, vault);
        vault.setStrategy(IStrategy(address(strategy)));
    }

    /// @dev Funds test actors and grants each actor unlimited vault allowance.
    function _fundAndApprove(Vault vault, RejectingERC20 token) private {
        token.mint(alice, 2_000e6);
        token.mint(bob, 2_000e6);
        vm.prank(alice);
        token.approve(address(vault), type(uint256).max);
        vm.prank(bob);
        token.approve(address(vault), type(uint256).max);
    }
}
