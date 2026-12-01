// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Mandate} from "./Types.sol";

/// @notice Protocol-wide outer bounds every mandate must sit inside (PRD §12).
struct ProtocolBounds {
    uint16 maxPerformanceFeeBps; // 2000
    uint16 protocolFeeShareBps; // 1000 = 10% of the performance fee
    uint32 minTimelock; // 24h
    uint32 maxFreeze; // 7 days
    uint16 maxPriceToleranceBps; // 200
    uint24 minWidthTicks; // ±0.5% ≈ 100 ticks total
    uint32 minRebalanceInterval; // 10 minutes
    uint32 minEpochLength; // 1 day
    uint32 maxEpochLength; // 7 days
    uint32 minTwapWindow; // 10 minutes
    uint32 maxTwapWindow; // 60 minutes
    uint16 minBondBps; // 200
    uint16 exitPriceToleranceBps; // spot vs TWAP band inside which queued exits are processed
}

/// @notice Validation and risk classification of mandates.
library MandateLib {
    error MandateOutOfBounds(uint8 field);

    uint16 internal constant BPS = 10_000;

    /// @notice Reverts unless `m` sits inside the protocol bounds. The field code names the first offender.
    function validate(Mandate memory m, ProtocolBounds memory b) internal pure {
        if (m.minWidthTicks < b.minWidthTicks) revert MandateOutOfBounds(1);
        if (m.maxWidthTicks < m.minWidthTicks) revert MandateOutOfBounds(2);
        if (m.maxCenterOffsetBps > BPS) revert MandateOutOfBounds(3);
        if (m.minRebalanceInterval < b.minRebalanceInterval) revert MandateOutOfBounds(4);
        if (m.maxRebalancesPerEpoch == 0) revert MandateOutOfBounds(5);
        if (m.maxMoveBps == 0 || m.maxMoveBps > BPS) revert MandateOutOfBounds(6);
        if (m.maxMovePerEpochBps < m.maxMoveBps) revert MandateOutOfBounds(7);
        if (m.maxSwapBpsOfDepth == 0 || m.maxSwapBpsOfDepth > BPS) revert MandateOutOfBounds(8);
        if (m.priceToleranceBps == 0 || m.priceToleranceBps > b.maxPriceToleranceBps) revert MandateOutOfBounds(9);
        if (m.twapWindow < b.minTwapWindow || m.twapWindow > b.maxTwapWindow) revert MandateOutOfBounds(10);
        if (m.costAllowanceBps > 100) revert MandateOutOfBounds(11); // "small allowance": at most 1%
        if (m.maxTvl == 0) revert MandateOutOfBounds(12);
        if (m.impactThresholdBps == 0 || m.typicalSwapBps == 0 || m.typicalSwapBps > BPS) {
            revert MandateOutOfBounds(13);
        }
        if (m.safeWidthTicks < m.minWidthTicks || m.safeWidthTicks > m.maxWidthTicks) revert MandateOutOfBounds(14);
        if (m.deadmanEpochs == 0) revert MandateOutOfBounds(15);
        if (m.maxDrawdownBps == 0 || m.maxDrawdownBps > BPS) revert MandateOutOfBounds(16);
        if (m.minBondBps < b.minBondBps || m.minBondBps > BPS) revert MandateOutOfBounds(17);
        if (m.performanceFeeBps > b.maxPerformanceFeeBps) revert MandateOutOfBounds(18);
        if (m.epochLength < b.minEpochLength || m.epochLength > b.maxEpochLength) revert MandateOutOfBounds(19);
        if (m.timelock < b.minTimelock) revert MandateOutOfBounds(20);
    }

    /// @notice True when every field of `next` is at least as restrictive as `prev` (PRD §7.7: these
    /// apply at once). Fields whose direction is ambiguous (TWAP window, epoch length) must be unchanged.
    function isRiskReducing(Mandate memory prev, Mandate memory next) internal pure returns (bool) {
        return next.minWidthTicks >= prev.minWidthTicks && next.maxWidthTicks <= prev.maxWidthTicks
            && next.maxCenterOffsetBps <= prev.maxCenterOffsetBps
            && next.minRebalanceInterval >= prev.minRebalanceInterval
            && next.maxRebalancesPerEpoch <= prev.maxRebalancesPerEpoch && next.maxMoveBps <= prev.maxMoveBps
            && next.maxMovePerEpochBps <= prev.maxMovePerEpochBps && next.maxSwapBpsOfDepth <= prev.maxSwapBpsOfDepth
            && next.priceToleranceBps <= prev.priceToleranceBps && next.twapWindow == prev.twapWindow
            && next.costAllowanceBps <= prev.costAllowanceBps && next.maxTvl <= prev.maxTvl
            && next.impactThresholdBps <= prev.impactThresholdBps && next.typicalSwapBps >= prev.typicalSwapBps
            && next.safeWidthTicks >= prev.safeWidthTicks && next.deadmanEpochs <= prev.deadmanEpochs
            && next.maxDrawdownBps <= prev.maxDrawdownBps && next.minBondBps >= prev.minBondBps
            && next.performanceFeeBps <= prev.performanceFeeBps && next.epochLength == prev.epochLength
            && next.timelock >= prev.timelock;
    }

    function hash(Mandate memory m) internal pure returns (bytes32) {
        return keccak256(abi.encode(m));
    }
}
