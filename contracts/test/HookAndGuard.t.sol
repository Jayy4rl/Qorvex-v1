// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {QorvexFixture, IVault} from "./utils/QorvexFixture.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {PoolDonateTest} from "@uniswap/v4-core/src/test/PoolDonateTest.sol";
import {CustomRevert} from "@uniswap/v4-core/src/libraries/CustomRevert.sol";
import {QorvexHook} from "../src/QorvexHook.sol";
import {PriceGuard} from "../src/PriceGuard.sol";
import {IPriceGuard} from "../src/interfaces/IQorvex.sol";
import {DataStreamsSigner} from "./utils/DataStreamsSigner.sol";
import {Valuation} from "../src/libraries/Valuation.sol";

contract HookAndGuardTest is QorvexFixture {
    using PoolIdLibrary for PoolKey;

    // ------------------------------------------------------------ hook

    function test_hook_onlyFactoryInitializes() public {
        PoolKey memory k2 = PoolKey(key.currency0, key.currency1, 3000, 60, IHooks(address(q.hook)));
        uint160 p = oraclePrice();
        vm.expectRevert(); // wrapped QorvexHook.NotFactory
        pm.initialize(k2, p);
    }

    function test_hook_rejectsDynamicFeePools() public {
        PoolKey memory k2 = PoolKey(key.currency0, key.currency1, LPFeeLibrary.DYNAMIC_FEE_FLAG, 60, IHooks(address(q.hook)));
        uint160 p = oraclePrice();
        vm.prank(address(q.factory));
        vm.expectRevert();
        pm.initialize(k2, p);
    }

    function test_hook_blocksNonVaultLiquidity() public {
        vm.expectRevert(); // wrapped NotQorvexVault
        lpRouter.modifyLiquidity(key, ModifyLiquidityParams(-600, 600, 1e12, 0), "");
    }

    function test_hook_rejectsDonations() public {
        PoolDonateTest donor = new PoolDonateTest(IPoolManager(address(pm)));
        token0.approve(address(donor), type(uint256).max);
        token1.approve(address(donor), type(uint256).max);
        elapse(31 minutes, ETH_PRICE);
        (int24 l, int24 u) = centredRange(300);
        rebalanceTo(l, u);
        vm.expectRevert();
        donor.donate(key, 1e6, 1e6, "");
    }

    function test_hook_registerVaultOnlyFactory() public {
        vm.expectRevert(QorvexHook.NotFactory.selector);
        q.hook.registerVault(key, address(this));
    }

    function test_hook_twapWarmsUpThenTracksSpot() public view {
        // pool was created moments ago: TWAP window not yet covered
        (bool ok,) = q.hook.observe(key.toId(), 30 minutes);
        assertFalse(ok);
    }

    function test_hook_twapAvailableAfterWindow() public {
        elapse(31 minutes, ETH_PRICE);
        (bool ok, int24 t) = q.hook.observe(key.toId(), 30 minutes);
        assertTrue(ok);
        assertApproxEqAbs(int256(t), int256(spotTick()), 2);
    }

    // ------------------------------------------------------------ price guard

    function test_guard_consensusOk() public {
        elapse(31 minutes, ETH_PRICE);
        IPriceGuard.Consensus memory c = q.guard.consensus(key, 50, 30 minutes);
        assertTrue(c.ok);
        assertEq(c.reason, 0);
    }

    function test_guard_oracleDisagreementBlocks() public {
        elapse(31 minutes, ETH_PRICE);
        pushPrice(3100e18); // +3.3% vs pool
        IPriceGuard.Consensus memory c = q.guard.consensus(key, 50, 30 minutes);
        assertFalse(c.ok);
        assertEq(c.reason, 5); // spot vs oracle
    }

    function test_guard_staleOracleBlocks() public {
        elapse(31 minutes, ETH_PRICE);
        vm.warp(vm.getBlockTimestamp() + 2 hours);
        IPriceGuard.Consensus memory c = q.guard.consensus(key, 50, 30 minutes);
        assertFalse(c.ok);
        assertEq(c.reason, 2);
    }

    function test_guard_rejectsForgedReport() public {
        // signed by keys outside the configured oracle set
        bytes memory good = DataStreamsSigner.sign(llVerifier, FEED, 2000e18, uint32(vm.getBlockTimestamp() + 1), 99);
        (bytes32[3] memory ctx, bytes memory data, bytes32[] memory rs, bytes32[] memory ss, bytes32 vs) =
            abi.decode(good, (bytes32[3], bytes, bytes32[], bytes32[], bytes32));
        data = DataStreamsSigner.reportData(FEED, 1e18, uint32(vm.getBlockTimestamp() + 1)); // tamper price
        vm.expectRevert();
        q.guard.submitReport(abi.encode(ctx, data, rs, ss, vs));
    }

    function test_guard_rejectsOlderReport() public {
        bytes memory older = DataStreamsSigner.sign(llVerifier, FEED, ETH_PRICE, uint32(vm.getBlockTimestamp() - 10), 50);
        vm.expectRevert(PriceGuard.StaleReport.selector);
        q.guard.submitReport(older);
    }

    function test_guard_poolInitialisedAtOraclePrice() public view {
        (bool ok, uint160 s) = q.guard.oracleSqrtPrice(key.toId());
        assertTrue(ok);
        assertEq(s, oraclePrice());
        int24 oracleTick = q.guard.consensus(key, 50, 30 minutes).oracleTick;
        assertApproxEqAbs(int256(spotTick()), int256(oracleTick), 1);
    }

    function test_guard_priceIsRealisticEthUsd() public view {
        IPriceGuard.Consensus memory c = q.guard.consensus(key, 50, 30 minutes);
        if (wethIs0) {
            // 1 WETH in USDC
            assertApproxEqRel(Valuation.token0InToken1(1e18, c.refSqrtPriceX96), 3000e6, 0.002e18);
        } else {
            // 3000 USDC in WETH
            assertApproxEqRel(Valuation.token0InToken1(3000e6, c.refSqrtPriceX96), 1e18, 0.002e18);
        }
    }

    function test_guard_onlyGovernanceSetsFeeds() public {
        vm.prank(alice);
        vm.expectRevert();
        q.guard.setFeed(key, feedConfig());
    }
}
