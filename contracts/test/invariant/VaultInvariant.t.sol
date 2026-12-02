// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {QorvexFixture, IVault, TestToken} from "../utils/QorvexFixture.sol";
import {CommonBase} from "forge-std/Base.sol";
import {StdCheats} from "forge-std/StdCheats.sol";
import {StdUtils} from "forge-std/StdUtils.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolIdLibrary, PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {RebalanceIntent} from "../../src/libraries/Types.sol";

/// @notice Random depositors, exits, trader swaps, curator rebalances and checkpoints.
contract VaultHandler is CommonBase, StdCheats, StdUtils {
    QorvexInvariantTest internal t;
    address[] internal actors;
    uint256 public maxHwmSeen;

    constructor(QorvexInvariantTest _t) {
        t = _t;
        actors.push(makeAddr("d1"));
        actors.push(makeAddr("d2"));
        actors.push(makeAddr("d3"));
        maxHwmSeen = 1e18;
    }

    function deposit(uint256 actorSeed, uint256 ethAmt) external {
        address a = actors[actorSeed % actors.length];
        ethAmt = bound(ethAmt, 0.01 ether, 3 ether);
        try t.hDeposit(a, ethAmt) {} catch {}
    }

    function withdraw(uint256 actorSeed, uint256 frac) external {
        address a = actors[actorSeed % actors.length];
        frac = bound(frac, 1, 100);
        try t.hWithdraw(a, frac) {} catch {}
    }

    function swap(bool zfo, uint256 amt) external {
        try t.hSwap(zfo, bound(amt, 1e4, 1e18)) {} catch {}
    }

    function rebalance(int24 offset) external {
        offset = int24(bound(offset, -100, 100));
        try t.hRebalance(offset) {} catch {}
    }

    function passTime(uint256 secs) external {
        secs = bound(secs, 60, 1 days);
        try t.hTime(secs) {} catch {}
    }

    function checkpoint() external {
        try t.hCheckpoint() {} catch {}
        uint256 h = t.hwm();
        if (h > maxHwmSeen) maxHwmSeen = h;
    }

    function processAndClaim(uint256 id) external {
        try t.hProcessClaim(id) {} catch {}
    }
}

contract QorvexInvariantTest is QorvexFixture {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    VaultHandler internal handler;
    uint256 internal lastHwm = 1e18;

    function setUp() public override {
        super.setUp();
        depositAs(alice, 5 ether, 15_000e6);
        elapse(31 minutes, ETH_PRICE);
        (int24 l, int24 u) = centredRange(300);
        rebalanceTo(l, u);
        handler = new VaultHandler(this);
        targetContract(address(handler));
    }

    // --- handler entry points (run as this test contract, which owns the fixture helpers) ---

    function hDeposit(address a, uint256 ethAmt) external {
        depositAs(a, ethAmt, ethAmt * 3000 / 1e12);
    }

    function hWithdraw(address a, uint256 frac) external {
        uint256 s = vault.balanceOf(a) * frac / 100;
        if (s == 0) return;
        vm.prank(a);
        vault.requestWithdraw(s, 0);
    }

    function hSwap(bool zfo, uint256 amt) external {
        uint256 a = zfo == wethIs0 ? amt : amt * 3000 / 1e12;
        if (a == 0) return;
        swapQorvex(zfo, a);
    }

    function hRebalance(int24 offset) external {
        elapseSynced(61 minutes);
        (int24 l, int24 u) = centredRange(300);
        offset = offset / 10 * 10;
        rebalanceTo(l + offset, u + offset);
    }

    function hTime(uint256 secs) external {
        elapseSynced(secs);
    }

    function hCheckpoint() external {
        vault.checkpoint();
    }

    function hProcessClaim(uint256 id) external {
        vault.processQueue();
        vault.claim(id % 5 + 1);
    }

    function hwm() external view returns (uint256) {
        return vault.highWaterMark();
    }

    // --- invariants (PRD §6) ---

    /// Idle and reserved balances are always backed by real tokens (accounting never over-credits).
    function invariant_solvency() public view {
        assertSolvent();
    }

    /// The high-water mark never decreases.
    function invariant_hwmMonotonic() public view {
        assertGe(vault.highWaterMark(), 1e18);
        assertGe(vault.highWaterMark() + 1, handler.maxHwmSeen());
    }

    /// Only Qorvex vaults hold liquidity in the Qorvex pool: pool liquidity == vault position liquidity.
    function invariant_onlyVaultLiquidity() public view {
        (uint128 l,,) = IPoolManager(address(pm)).getPositionInfo(
            key.toId(), address(vault), vault.tickLower(), vault.tickUpper(), bytes32(0)
        );
        assertEq(l, vault.liquidity());
        int24 t = spotTick();
        if (t >= vault.tickLower() && t < vault.tickUpper()) {
            assertEq(IPoolManager(address(pm)).getLiquidity(key.toId()), vault.liquidity());
        }
    }

    /// Escrowed shares held by the vault == bond + pending exits.
    function invariant_escrow() public view {
        assertEq(
            vault.balanceOf(address(vault)),
            vault.bondShares() + vault.pendingSeniorShares() + vault.pendingJuniorShares() + vault.tipShares()
        );
    }
}
