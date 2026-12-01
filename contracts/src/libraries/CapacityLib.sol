// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";

/// @notice CapacityController (PRD §5): the lower of the passport-tier cap and the impact-aware cap,
/// further bounded by the mandate's own ceiling and by the curator bond.
library CapacityLib {
    uint256 internal constant BPS = 10_000;

    /// @notice TVL (token1 units) at which a typical rebalance would move the pool by more than
    /// `thresholdBps`. A swap of value v against in-range virtual reserve y moves price by ~2v/y, and a
    /// typical rebalance swaps `typicalSwapBps` of TVL, so TVL_max = threshold * y / (2 * typicalShare).
    function impactCap(uint256 virtualReserve1, uint16 thresholdBps, uint16 typicalSwapBps)
        internal
        pure
        returns (uint256)
    {
        if (typicalSwapBps == 0) return type(uint256).max;
        return FullMath.mulDiv(virtualReserve1, thresholdBps, 2 * uint256(typicalSwapBps));
    }

    /// @notice TVL the bond supports: bondValue / minBondBps.
    function bondCap(uint256 bondShares, uint256 supply, uint256 tvl, uint16 minBondBps)
        internal
        pure
        returns (uint256)
    {
        if (supply == 0 || minBondBps == 0) return type(uint256).max;
        uint256 bondValue = FullMath.mulDiv(tvl, bondShares, supply);
        return FullMath.mulDiv(bondValue, BPS, minBondBps);
    }

    function min(uint256 a, uint256 b) internal pure returns (uint256) {
        return a < b ? a : b;
    }
}
