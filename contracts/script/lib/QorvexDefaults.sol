// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Mandate} from "../../src/libraries/Types.sol";

/// @notice PRD §12 default parameters for an ETH/USDC-type vault (to be tuned on backtests before launch).
library QorvexDefaults {
    function ethUsdcMandate(int24 tickSpacing, uint128 maxTvl) internal pure returns (Mandate memory m) {
        int24 s = tickSpacing;
        m = Mandate({
            minWidthTicks: uint24(_align(400, s)), // ±2%
            maxWidthTicks: uint24(_align(4000, s)), // ±20%
            maxCenterOffsetBps: 5_000, // reference price within the middle half of the range
            minRebalanceInterval: 1 hours,
            maxRebalancesPerEpoch: 6,
            maxMoveBps: 5_000, // 50%
            maxMovePerEpochBps: 20_000,
            maxSwapBpsOfDepth: 50, // 0.5% of in-range depth
            priceToleranceBps: 50,
            twapWindow: 30 minutes,
            costAllowanceBps: 5,
            maxTvl: maxTvl,
            impactThresholdBps: 25,
            typicalSwapBps: 1_000,
            safeWidthTicks: uint24(_align(2000, s)), // ±10%
            deadmanEpochs: 3,
            maxDrawdownBps: 1_000,
            minBondBps: 300, // 3% of TVL
            performanceFeeBps: 1_000, // 10% of alpha
            epochLength: 1 days,
            timelock: 48 hours
        });
    }

    function _align(int24 ticks, int24 s) private pure returns (int24) {
        return ticks / s * s;
    }
}
