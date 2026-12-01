// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {QorvexFixture, IVault} from "./utils/QorvexFixture.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Attestation} from "@eas/Common.sol";
import {Mandate, RebalanceIntent} from "../src/libraries/Types.sol";
import {QorvexVaultBase} from "../src/vault/QorvexVaultBase.sol";
import {QorvexRegistry} from "../src/QorvexRegistry.sol";
import {QorvexHook} from "../src/QorvexHook.sol";
import {SentinelModule} from "../src/sentinel/SentinelModule.sol";
import {PassportAttester} from "../src/PassportAttester.sol";
import {AlphaLedger} from "../src/libraries/AlphaLedger.sol";

contract VaultWithdrawTest is QorvexFixture {
    uint256 internal aliceShares;

    function setUp() public override {
        super.setUp();
        aliceShares = depositAs(alice, 10 ether, 30_000e6);
        elapse(31 minutes, ETH_PRICE);
        (int24 l, int24 u) = centredRange(300);
        rebalanceTo(l, u);
    }

    function test_withdraw_instantProRata() public {
        (uint256 t0, uint256 t1) = vault.totalsAt(spotSqrt());
        uint256 supply = vault.totalSupply();
        vm.prank(alice);
        uint256 id = vault.requestWithdraw(aliceShares, 0);
        assertEq(id, 0);
        uint256 got0 = token0.balanceOf(alice);
        uint256 got1 = token1.balanceOf(alice);
        // pro-rata of holdings, rounded down (never more than the exact slice)
        assertApproxEqRel(got0, t0 * aliceShares / supply, 0.001e18);
        assertApproxEqRel(got1, t1 * aliceShares / supply, 0.001e18);
        assertEq(vault.balanceOf(alice), 0);
        assertSolvent();
    }

    function test_withdraw_zapToSingleToken() public {
        uint8 zapToUsdc = wethIs0 ? 2 : 1;
        vm.prank(alice);
        vault.requestWithdraw(aliceShares / 2, 0, alice, zapToUsdc, 0, 0);
        assertEq(weth.balanceOf(alice), 0);
        assertApproxEqRel(usdc.balanceOf(alice), 30_000e6, 0.01e18); // ~half of 60k USD of value
        assertSolvent();
    }

    function test_withdraw_neverReadsOracle() public {
        vm.warp(vm.getBlockTimestamp() + 3 hours); // oracle stale (> 1h)
        assertFalse(q.guard.consensus(key, 50, 30 minutes).ok);
        vm.prank(alice);
        uint256 id = vault.requestWithdraw(aliceShares, 0);
        assertEq(id, 0);
        assertGt(token0.balanceOf(alice), 0);
    }

    function test_withdraw_queuedWhenSpotManipulated_thenClaim() public {
        // a large swap pushes spot far from the TWAP
        moveQorvex(true, 250);
        vm.prank(alice);
        uint256 id = vault.requestWithdraw(aliceShares, 0);
        assertGt(id, 0);
        assertEq(vault.pendingSeniorShares(), aliceShares);
        assertFalse(vault.processQueue()); // still manipulated
        vm.expectRevert(QorvexVaultBase.NotClaimable.selector);
        vault.claim(id);
        // price comes back (arbitrage) and the queue is processed by anyone
        moveQorvex(false, 250);
        elapseSynced(31 minutes);
        assertTrue(vault.processQueue());
        assertEq(vault.pendingSeniorShares(), 0);
        vm.prank(trader);
        (uint256 a0, uint256 a1) = vault.claim(id);
        assertGt(a0 + a1, 0);
        assertEq(token0.balanceOf(alice), a0);
        assertSolvent();
        vm.expectRevert(QorvexVaultBase.NotClaimable.selector);
        vault.claim(id);
    }

    function test_exitParity_bondLockedWhileDepositorsWait() public {
        moveQorvex(true, 250);
        vm.prank(alice);
        vault.requestWithdraw(aliceShares, 0);
        assertGt(vault.pendingSeniorShares(), 0);
        uint256 bond = vault.bondShares();
        vm.prank(curator);
        vm.expectRevert(QorvexVaultBase.ExitParityBond.selector);
        vault.withdrawBond(bond);
    }

    function test_exitParity_curatorQueuedBehindDepositors() public {
        // curator earns some free shares (fee shares are curator-owned; use a deposit for the test)
        _fund(curator, 1 ether, 3000e6);
        (uint256 a0, uint256 a1) = amts(1 ether, 3000e6);
        vm.startPrank(curator);
        token0.approve(address(vault), type(uint256).max);
        token1.approve(address(vault), type(uint256).max);
        (uint256 cs,,) = vault.deposit(a0, a1, 0, 0, curator);
        vm.stopPrank();

        moveQorvex(true, 250);
        vm.prank(alice);
        uint256 aliceReq = vault.requestWithdraw(aliceShares, 0);
        // curator capital is junior: queued even though... and processed only after depositors
        vm.prank(curator);
        uint256 curReq = vault.requestWithdraw(cs, 0);
        assertGt(curReq, 0);
        assertEq(vault.pendingJuniorShares(), cs);

        moveQorvex(false, 250);
        elapseSynced(31 minutes);
        assertTrue(vault.processQueue());
        vault.claim(aliceReq);
        vault.claim(curReq);
        assertSolvent();
    }

    function test_exitParity_hookRejectsJuniorRemovalWithPendingSeniors() public {
        moveQorvex(true, 250);
        vm.prank(alice);
        vault.requestWithdraw(aliceShares, 0);
        // A direct junior-tagged removal attempt is refused by the hook itself.
        ModifyParams memory p = _params();
        vm.prank(address(pm));
        vm.expectRevert(QorvexHook.ExitParity.selector);
        q.hook.beforeRemoveLiquidity(address(vault), key, p, abi.encode(uint8(2)));
    }

    function _params() internal view returns (ModifyParams memory p) {
        p = ModifyParams(vault.tickLower(), vault.tickUpper(), -1, bytes32(0));
    }
}

import {ModifyLiquidityParams as ModifyParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

contract VaultCheckpointTest is QorvexFixture {
    uint256 internal aliceShares;

    function setUp() public override {
        super.setUp();
        aliceShares = depositAs(alice, 20 ether, 60_000e6);
        elapse(31 minutes, ETH_PRICE);
        (int24 l, int24 u) = centredRange(300);
        rebalanceTo(l, u);
    }

    function _churn(uint256 rounds) internal {
        for (uint256 k; k < rounds; k++) {
            swapQorvex(true, wethIs0 ? 3 ether : 9_000e6);
            swapQorvex(false, wethIs0 ? 9_000e6 : 3 ether);
        }
    }

    function test_checkpoint_notBeforeEpochEnd() public {
        vm.expectRevert();
        vault.checkpoint();
    }

    function test_checkpoint_feesOnlyOnAlphaAboveHwm_andAttests() public {
        _churn(20); // traders pay swap fees to the vault's position: alpha
        elapseSynced(1 days);
        uint256 curBefore = vault.balanceOf(curator);
        assertTrue(vault.checkpoint());
        uint256 hwm = vault.highWaterMark();
        assertGt(hwm, 1e18, "alpha earned");
        uint256 curFees = vault.balanceOf(curator) - curBefore;
        assertGt(curFees, 0, "curator paid in shares");
        assertGt(vault.balanceOf(treasury), 0, "protocol share");
        // protocol takes 10% of the performance fee
        assertApproxEqRel(vault.balanceOf(treasury) * 9, curFees, 0.01e18);
        assertEq(vault.epoch(), 1);

        // passport attestation in EAS, chained to the curator
        PassportAttester.EpochRecord memory r = q.passport.record(address(vault), 0);
        assertTrue(r.exists);
        assertTrue(r.uid != bytes32(0));
        Attestation memory a = eas.getAttestation(r.uid);
        assertEq(a.attester, address(q.passport));
        assertEq(a.recipient, curator);
        assertEq(a.schema, q.passport.schemaUID());
        (address v,, uint64 ep, uint256 alpha,,,,,) =
            abi.decode(a.data, (address, address, uint64, uint256, int256, uint256, uint32, uint32, uint256));
        assertEq(v, address(vault));
        assertEq(ep, 0);
        assertApproxEqRel(alpha, hwm, 1e9);

        // next epoch with no new alpha: no fee, hwm unchanged
        elapseSynced(1 days);
        uint256 curMid = vault.balanceOf(curator);
        vault.checkpoint();
        assertGe(vault.highWaterMark(), hwm, "hwm never decreases");
        assertLe(vault.balanceOf(curator) - curMid, curFees / 50);
        // second attestation references the first
        PassportAttester.EpochRecord memory r2 = q.passport.record(address(vault), 1);
        assertEq(eas.getAttestation(r2.uid).refUID, r.uid);
    }

    function test_checkpoint_noFeeForMarketBeta() public {
        // Price rises 5% with no trading fees: E falls (divergence) => no fee even though NAV rose.
        moveQorvex(false, 200);
        elapseSynced(1 days);
        vault.checkpoint();
        assertEq(vault.balanceOf(curator), 0);
        assertEq(vault.highWaterMark(), 1e18);
    }

    function test_checkpoint_oracleOutageSkipsSettlementNotEpoch() public {
        _churn(10);
        vm.warp(vm.getBlockTimestamp() + 1 days + 2 hours); // oracle stale
        bool ok = vault.checkpoint();
        assertFalse(ok);
        assertEq(vault.epoch(), 1);
        assertEq(vault.balanceOf(curator), 0);
        assertEq(vault.highWaterMark(), 1e18);
        // withdrawals still work during the outage
        vm.prank(alice);
        vault.requestWithdraw(aliceShares / 4, 0);
    }

    function test_checkpoint_shareholdersNetAlpha() public {
        _churn(20);
        elapseSynced(1 days);
        vault.checkpoint();
        (uint256 v, uint256 b) = vault.valuesAt(refSqrt());
        // E after fees equals the high-water mark (holders sit at the post-fee index)
        assertApproxEqRel(AlphaLedger.index(v, b), vault.highWaterMark(), 1e12);
    }
}

contract SentinelTest is QorvexFixture {
    function setUp() public override {
        super.setUp();
        depositAs(alice, 10 ether, 30_000e6);
        elapse(31 minutes, ETH_PRICE);
        (int24 l, int24 u) = centredRange(300);
        rebalanceTo(l, u);
    }

    function test_sentinel_deriskPullsToIdle() public {
        (uint256 t0, uint256 t1) = vault.totalsAt(spotSqrt());
        vm.prank(sentinelOwner);
        q.sentinel.derisk(address(vault));
        assertEq(vault.liquidity(), 0);
        assertApproxEqRel(vault.idle0(), t0, 0.001e18);
        assertApproxEqRel(vault.idle1(), t1, 0.001e18);
        assertSolvent();
    }

    function test_sentinel_onlySentinel() public {
        vm.expectRevert(QorvexVaultBase.OnlySentinel.selector);
        vault.derisk();
        vm.prank(alice);
        vm.expectRevert();
        q.sentinel.derisk(address(vault));
    }

    function test_sentinel_freezeBlocksIntents_andIsBounded() public {
        vm.prank(sentinelOwner);
        vm.expectRevert(QorvexVaultBase.FreezeTooLong.selector);
        q.sentinel.freezeCurator(address(vault), 8 days);
        vm.prank(sentinelOwner);
        q.sentinel.freezeCurator(address(vault), 2 days);
        uint64 until = vault.frozenUntil();
        // cannot shorten
        vm.prank(sentinelOwner);
        q.sentinel.freezeCurator(address(vault), 1 hours);
        assertEq(vault.frozenUntil(), until);
        elapse(2 hours, ETH_PRICE);
        (int24 l, int24 u) = centredRange(300);
        RebalanceIntent memory i = makeIntent(l, u);
        bytes memory sig = signIntent(i);
        vm.expectRevert(abi.encodeWithSelector(QorvexVaultBase.CuratorIsFrozen.selector, until));
        vault.executeIntent(i, sig);
        // depositors exit at full value while frozen
        uint256 bal = vault.balanceOf(alice);
        vm.prank(alice);
        vault.requestWithdraw(bal, 0);
    }

    function test_deadman_anyoneWidensAfterAbsence() public {
        vm.expectRevert(QorvexVaultBase.NotAbsent.selector);
        vault.widenToSafeRange();
        for (uint256 e; e < 3; e++) {
            elapse(1 days, ETH_PRICE);
            vault.checkpoint();
        }
        vm.prank(trader);
        vault.widenToSafeRange();
        assertEq(int256(vault.tickUpper()) - int256(vault.tickLower()), 2000);
        assertGt(vault.liquidity(), 0);
        assertSolvent();
    }

    function test_heartbeat_resetsDeadman() public {
        for (uint256 e; e < 3; e++) {
            elapse(1 days, ETH_PRICE);
            vault.checkpoint();
        }
        vm.prank(curatorKey);
        vault.heartbeat();
        vm.expectRevert(QorvexVaultBase.NotAbsent.selector);
        vault.widenToSafeRange();
    }

    function test_trigger_reChecksOnChain() public {
        address trig = makeAddr("reactiveCallback");
        vm.prank(sentinelOwner);
        q.sentinel.setTrigger(trig, true);
        // no move: skipped
        vm.prank(trig);
        assertFalse(q.sentinel.triggerDerisk(address(vault)));
        assertGt(vault.liquidity(), 0);
        // real shock: spot moves > 1.5% away from TWAP
        moveQorvex(true, 250);
        vm.prank(trig);
        assertTrue(q.sentinel.triggerDerisk(address(vault)));
        assertEq(vault.liquidity(), 0);
        // unauthorised triggers rejected
        vm.expectRevert(SentinelModule.NotTrigger.selector);
        q.sentinel.triggerDerisk(address(vault));
    }

    function test_slash_onlyObjective() public {
        vm.prank(sentinelOwner);
        vm.expectRevert(QorvexVaultBase.NoDrawdownBreach.selector);
        q.sentinel.slashBond(address(vault), 5000, false);
        uint256 bond = vault.bondShares();
        uint256 supply = vault.totalSupply();
        vm.prank(sentinelOwner);
        q.sentinel.slashBond(address(vault), 5000, true); // sentinel-confirmed violation
        assertEq(vault.bondShares(), bond - bond / 2);
        assertEq(vault.totalSupply(), supply - bond / 2);
    }
}

contract RegistryTest is QorvexFixture {
    function test_mandate_riskReducingAppliesImmediately() public {
        Mandate memory m = defaultMandate();
        m.maxRebalancesPerEpoch = 3;
        vm.prank(curator);
        q.registry.proposeMandate(address(vault), m);
        assertEq(q.registry.mandateOf(address(vault)).maxRebalancesPerEpoch, 3);
    }

    function test_mandate_riskIncreasingWaitsTimelock_andVeto() public {
        Mandate memory m = defaultMandate();
        m.maxRebalancesPerEpoch = 12;
        vm.prank(curator);
        uint256 id = q.registry.proposeMandate(address(vault), m);
        assertEq(q.registry.mandateOf(address(vault)).maxRebalancesPerEpoch, 6);
        vm.expectRevert();
        q.registry.executeMandate(id);
        // sentinel vetoes through the module
        vm.prank(sentinelOwner);
        q.sentinel.vetoMandate(id);
        vm.warp(vm.getBlockTimestamp() + 49 hours);
        vm.expectRevert(QorvexRegistry.NotQueued.selector);
        q.registry.executeMandate(id);
    }

    function test_mandate_executesAfterTimelock_byAnyone() public {
        Mandate memory m = defaultMandate();
        m.maxRebalancesPerEpoch = 12;
        vm.prank(curator);
        uint256 id = q.registry.proposeMandate(address(vault), m);
        vm.warp(vm.getBlockTimestamp() + 48 hours);
        vm.prank(trader);
        q.registry.executeMandate(id);
        assertEq(q.registry.mandateOf(address(vault)).maxRebalancesPerEpoch, 12);
    }

    function test_mandate_sentinelOnlyRiskReducing() public {
        Mandate memory m = defaultMandate();
        m.maxRebalancesPerEpoch = 12;
        vm.prank(sentinelOwner);
        vm.expectRevert(QorvexRegistry.SentinelMayOnlyReduceRisk.selector);
        q.sentinel.tightenMandate(address(vault), m);
        m.maxRebalancesPerEpoch = 2;
        vm.prank(sentinelOwner);
        q.sentinel.tightenMandate(address(vault), m);
        assertEq(q.registry.mandateOf(address(vault)).maxRebalancesPerEpoch, 2);
    }

    function test_mandate_feeIncreaseSettlesAtOldRateFirst() public {
        depositAs(alice, 10 ether, 30_000e6);
        elapse(31 minutes, ETH_PRICE);
        (int24 l, int24 u) = centredRange(300);
        rebalanceTo(l, u);
        for (uint256 k; k < 15; k++) {
            swapQorvex(true, wethIs0 ? 3 ether : 9_000e6);
            swapQorvex(false, wethIs0 ? 9_000e6 : 3 ether);
        }
        Mandate memory m = defaultMandate();
        m.performanceFeeBps = 2000;
        vm.prank(curator);
        uint256 id = q.registry.proposeMandate(address(vault), m);
        elapseSynced(48 hours);
        uint256 before = vault.balanceOf(curator);
        q.registry.executeMandate(id);
        assertGt(vault.balanceOf(curator), before, "settled at the old rate");
        assertGt(vault.highWaterMark(), 1e18);
    }

    function test_mandate_feeIncreaseBlockedDuringOracleOutage() public {
        Mandate memory m = defaultMandate();
        m.performanceFeeBps = 2000;
        vm.prank(curator);
        uint256 id = q.registry.proposeMandate(address(vault), m);
        vm.warp(vm.getBlockTimestamp() + 49 hours);
        vm.expectRevert(QorvexRegistry.FeeSettlementRequired.selector);
        q.registry.executeMandate(id);
    }

    function test_curatorKeyRotationTimelocked() public {
        address newKey = makeAddr("newKey");
        vm.prank(curator);
        uint256 id = q.registry.setCuratorKey(address(vault), newKey);
        assertEq(q.registry.curatorKeyOf(address(vault)), curatorKey);
        vm.warp(vm.getBlockTimestamp() + 48 hours);
        q.registry.executeMandate(id);
        assertEq(q.registry.curatorKeyOf(address(vault)), newKey);
    }

    function test_onlyCuratorProposes() public {
        vm.prank(alice);
        vm.expectRevert(QorvexRegistry.NotCurator.selector);
        q.registry.proposeMandate(address(vault), defaultMandate());
    }

    function test_governanceBoundsCannotBreachHardLimits() public {
        var_bounds();
    }

    function var_bounds() internal {
        (bool ok,) = address(q.config).call(
            abi.encodeWithSignature(
                "setBounds((uint16,uint16,uint32,uint32,uint16,uint24,uint32,uint32,uint32,uint32,uint32,uint16,uint16))",
                uint16(3000), uint16(1000), uint32(1 days), uint32(7 days), uint16(200), uint24(100), uint32(600),
                uint32(1 days), uint32(7 days), uint32(600), uint32(3600), uint16(200), uint16(200)
            )
        );
        assertFalse(ok, "max fee above 20% rejected");
    }
}
