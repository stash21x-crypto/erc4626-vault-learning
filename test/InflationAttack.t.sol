// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC4626} from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Vault} from "../src/Vault.sol";
import {MockERC20} from "./mocks/MockERC20.sol";

/// @notice Test-only ERC-4626 implementation without virtual shares or an asset offset.
/// @dev Deliberately vulnerable to the classic first-depositor donation attack.
contract NaiveVault is ERC4626 {
    using Math for uint256;

    constructor(IERC20 asset_) ERC20("Naive", "NAIVE") ERC4626(asset_) {}

    function _convertToShares(uint256 assets, Math.Rounding rounding) internal view override returns (uint256) {
        uint256 supply = totalSupply();
        return supply == 0 ? assets : assets.mulDiv(supply, totalAssets(), rounding);
    }

    function _convertToAssets(uint256 shares, Math.Rounding rounding) internal view override returns (uint256) {
        uint256 supply = totalSupply();
        return supply == 0 ? shares : shares.mulDiv(totalAssets(), supply, rounding);
    }
}

/// @notice Compares a first-depositor donation attack against naive and offset vaults.
/// @dev Attack sequence: attacker deposits 1 wei, donates assets, victim's shares round down,
///      then attacker attempts to redeem the victim's value.
contract InflationAttackTest is Test {
    MockERC20 token;
    address attacker = address(0xBAD);
    address victim = address(0x71C71);

    uint256 constant DONATION = 10_000e6;
    uint256 constant VICTIM_DEPOSIT = 10_000e6;

    /// @dev Funds the attacker and victim with the exact balances used in the attack scenario.
    function setUp() public {
        token = new MockERC20();
        token.mint(attacker, DONATION + 1);
        token.mint(victim, VICTIM_DEPOSIT);
    }

    /// @dev Runs a donation attack and returns each participant's shares and redemption proceeds.
    function _attack(ERC4626 v) internal returns (uint256 attackerOut, uint256 victimOut, uint256 victimShares) {
        vm.startPrank(attacker);
        token.approve(address(v), type(uint256).max);
        uint256 attackerShares = v.deposit(1, attacker); // 1 wei
        token.transfer(address(v), DONATION); // donation, no shares minted
        vm.stopPrank();

        vm.startPrank(victim);
        token.approve(address(v), type(uint256).max);
        victimShares = v.deposit(VICTIM_DEPOSIT, victim);
        vm.stopPrank();

        vm.prank(attacker);
        attackerOut = v.redeem(attackerShares, attacker, attacker);

        if (victimShares > 0) {
            vm.prank(victim);
            victimOut = v.redeem(victimShares, victim, victim);
        }
    }

    /// @dev Proves the attack is real: on a naive vault the victim gets ZERO shares and loses everything.
    function test_attackWorksAgainstNaiveVault() public {
        NaiveVault naive = new NaiveVault(token);
        (uint256 attackerOut,, uint256 victimShares) = _attack(naive);

        assertEq(victimShares, 0, "victim got no shares");
        assertGt(attackerOut, DONATION + 1, "attacker profited from victim");
        emit log_named_uint("naive: attacker profit (6 dec)", attackerOut - (DONATION + 1));
    }

    /// @dev Our vault (virtual-share offset 6): the attack costs the attacker ~half the donation
    ///      while the victim loses only dust (the virtual shares absorb a tiny part of the donation).
    function test_attackFailsAgainstOurVault() public {
        Vault vault = new Vault(token, "Vault Share", "vSHR", address(this));
        (uint256 attackerOut, uint256 victimOut, uint256 victimShares) = _attack(vault);

        uint256 attackerSpent = DONATION + 1;
        assertGt(victimShares, 0, "victim receives shares");
        assertLt(attackerOut, attackerSpent, "attacker loses money");
        assertGe(victimOut, (VICTIM_DEPOSIT * 9_999) / 10_000, "victim loses < 0.01%");

        emit log_named_uint("attacker loss (6 dec)", attackerSpent - attackerOut);
        emit log_named_uint("victim loss  (6 dec)", VICTIM_DEPOSIT - victimOut);
    }
}
