// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {AlphaLedger} from "../src/libraries/AlphaLedger.sol";
import {RebalanceMath} from "../src/libraries/RebalanceMath.sol";
import {Valuation} from "../src/libraries/Valuation.sol";
import {CapacityLib} from "../src/libraries/CapacityLib.sol";
import {MandateLib, ProtocolBounds} from "../src/libraries/MandateLib.sol";
import {Mandate} from "../src/libraries/Types.sol";
import {QorvexDefaults} from "../script/lib/QorvexDefaults.sol";

contract LibrariesTest is Test {
    // ------------------------------------------------------------ AlphaLedger

    function testFuzz_fee_onlyAboveHwm(uint256 e, uint256 hwm, uint16 feeBps, uint128 hodl, uint128 supply) public pure {
        e = bound(e, 0.5e18, 3e18);
        hwm = bound(hwm, 1e18, 3e18);
        feeBps = uint16(bound(feeBps, 0, 2000));
        hodl = uint128(bound(hodl, 1e6, 1e30));
        supply = uint128(bound(supply, 1e6, 1e30));
        uint256 nav = e * hodl / 1e18;
        (uint256 shares, uint256 eNet) = AlphaLedger.performanceFee(e, hwm, feeBps, nav, hodl, supply);
        if (e <= hwm) {
            assertEq(shares, 0);
            assertEq(eNet, hwm);
        }
        // the mark never moves down, and never above the gross index
        assertGe(eNet, hwm > e ? e : hwm);
        if (shares > 0) {
            assertLe(eNet, e);
            assertGe(eNet, hwm);
        }
    }

    function testFuzz_fee_valueTransferMatchesRate(uint256 excessBps, uint16 feeBps) public pure {
        excessBps = bound(excessBps, 10, 5000);
        feeBps = uint16(bound(feeBps, 100, 2000));
        uint256 hodl = 1_000_000e6;
        uint256 e = 1e18 + excessBps * 1e14;
        uint256 nav = e * hodl / 1e18;
        uint256 supply = 1_000_000e18;
        (uint256 shares,) = AlphaLedger.performanceFee(e, 1e18, feeBps, nav, hodl, supply);
        // manager's slice of NAV == feeBps of the excess value
        uint256 managerValue = nav * shares / (supply + shares);
        uint256 expected = (nav - hodl) * feeBps / 10_000;
        assertApproxEqRel(managerValue, expected, 1e12);
    }

    function test_basketForDeposit_keepsIndex() public pure {
        uint256 hodlValue = 1_000e6;
        uint256 supply = 1_000e18;
        uint256 newShares = 500e18;
        uint256 target = hodlValue * newShares / supply;
        uint256 b = AlphaLedger.basketForDeposit(300e6, 600e6, target);
        assertEq(b, 250e6);
    }

    // ------------------------------------------------------------ RebalanceMath

    function testFuzz_swapToRatio_reachesTargetMix(uint128 a0, uint128 a1, int24 centre, uint24 halfWidth) public pure {
        a0 = uint128(bound(a0, 1e9, 1e27));
        a1 = uint128(bound(a1, 1e3, 1e18));
        centre = int24(bound(centre, -300_000, 300_000));
        halfWidth = uint24(bound(halfWidth, 100, 20_000));
        uint160 sp = TickMath.getSqrtPriceAtTick(centre);
        uint160 sa = TickMath.getSqrtPriceAtTick(centre - int24(halfWidth));
        uint160 sb = TickMath.getSqrtPriceAtTick(centre + int24(halfWidth));
        (bool zfo, uint256 amtIn) = RebalanceMath.swapToRatio(a0, a1, sp, sa, sb);
        uint256 total = Valuation.value(a0, a1, sp);
        if (zfo) assertLe(amtIn, a0);
        else assertLe(amtIn, a1);
        // swapping at sp (no fee) leaves a mix whose token1 share matches the range's
        uint256 n0;
        uint256 n1;
        if (zfo) {
            n0 = a0 - amtIn;
            n1 = a1 + Valuation.token0InToken1(amtIn, sp);
        } else {
            n1 = a1 - amtIn;
            n0 = a0 + amtIn * (1 << 96) / sp * (1 << 96) / sp;
        }
        (uint256 u0, uint256 u1) = Valuation.amountsForLiquidity(sp, sa, sb, 1e18);
        uint256 unitV = Valuation.value(u0, u1, sp);
        if (unitV == 0 || total < 1e6) return;
        uint256 wantShare1 = u1 * 1e18 / unitV;
        uint256 gotShare1 = n1 * 1e18 / Valuation.value(n0, n1, sp);
        assertApproxEqAbs(gotShare1, wantShare1, 0.01e18);
    }

    function test_movedBps() public pure {
        // same range, same liquidity: nothing moved
        assertEq(RebalanceMath.movedBps(-100, 100, 1e18, -100, 100, 1e18), 0);
        // shifted by half the width: half the old ticks lose their liquidity
        assertEq(RebalanceMath.movedBps(-100, 100, 1e18, 0, 200, 1e18), 5000);
        // disjoint: everything moved
        assertEq(RebalanceMath.movedBps(-100, 100, 1e18, 200, 400, 1e18), 10_000);
        // widening (lower density over the same ticks) moves the density difference
        assertEq(RebalanceMath.movedBps(-100, 100, 1e18, -200, 200, 0.5e18), 5000);
        // first deployment from idle
        assertEq(RebalanceMath.movedBps(0, 0, 0, -100, 100, 1e18), 0);
    }

    function testFuzz_priceLimitDirection(uint160 sp, uint16 slip) public pure {
        sp = uint160(bound(sp, TickMath.MIN_SQRT_PRICE * 2, TickMath.MAX_SQRT_PRICE / 2));
        slip = uint16(bound(slip, 1, 200));
        assertLt(RebalanceMath.priceLimit(sp, true, slip), sp);
        assertGt(RebalanceMath.priceLimit(sp, false, slip), sp);
    }

    // ------------------------------------------------------------ Capacity

    function test_impactCap() public pure {
        // virtual reserve 10M, threshold 25 bps, typical swap 10% of TVL -> TVL max = 10M*0.0025/0.2 = 125k
        assertEq(CapacityLib.impactCap(10_000_000e6, 25, 1000), 125_000e6);
    }

    function test_bondCap() public pure {
        // 3k bond at 3% supports 100k
        assertEq(CapacityLib.bondCap(3e18, 100e18, 100_000e6, 300), 100_000e6);
    }

    // ------------------------------------------------------------ Mandate

    function _b() internal pure returns (ProtocolBounds memory) {
        return ProtocolBounds(2000, 1000, 24 hours, 7 days, 200, 100, 10 minutes, 1 days, 7 days, 10 minutes, 60 minutes, 200, 200);
    }

    function test_defaultMandateWithinBounds() public pure {
        MandateLib.validate(QorvexDefaults.ethUsdcMandate(10, 1e12), _b());
    }

    function test_riskClassification() public pure {
        Mandate memory a = QorvexDefaults.ethUsdcMandate(10, 1e12);
        Mandate memory b = QorvexDefaults.ethUsdcMandate(10, 1e12);
        assertTrue(MandateLib.isRiskReducing(a, b));
        b.maxMoveBps = 4000;
        b.minRebalanceInterval = 2 hours;
        assertTrue(MandateLib.isRiskReducing(a, b));
        b.priceToleranceBps = 60;
        assertFalse(MandateLib.isRiskReducing(a, b));
        b = QorvexDefaults.ethUsdcMandate(10, 1e12);
        b.twapWindow = 20 minutes; // ambiguous direction => timelocked
        assertFalse(MandateLib.isRiskReducing(a, b));
        b = QorvexDefaults.ethUsdcMandate(10, 1e12);
        b.performanceFeeBps = 500;
        assertTrue(MandateLib.isRiskReducing(a, b));
    }
}
