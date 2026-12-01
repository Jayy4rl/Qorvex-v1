// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {Valuation} from "./Valuation.sol";

/// @notice Pure helpers for the signed-intent rebalance (PRD §7.3) and the mandate's size rules.
library RebalanceMath {
    uint256 internal constant Q96 = 0x1000000000000000000000000;
    uint256 internal constant BPS = 10_000;

    /// @notice How much to swap so `amount0`/`amount1` match the token ratio of a position in
    /// [sqrtA, sqrtB] at `sqrtP`, ignoring fees and price impact (the residue stays idle).
    /// @return zeroForOne Direction of the swap.
    /// @return amountIn Exact input to sell.
    function swapToRatio(uint256 amount0, uint256 amount1, uint160 sqrtP, uint160 sqrtA, uint160 sqrtB)
        internal
        pure
        returns (bool zeroForOne, uint256 amountIn)
    {
        if (sqrtP <= sqrtA) return (false, amount1); // range entirely above: hold only token0
        if (sqrtP >= sqrtB) return (true, amount0); // range entirely below: hold only token1

        // Token amounts per unit of liquidity (scaled by 2^96 to keep precision).
        uint256 u0 = FullMath.mulDiv(Q96, sqrtB - sqrtP, FullMath.mulDiv(sqrtP, sqrtB, Q96)); // (1/sqrtP - 1/sqrtB)*Q96
        uint256 u1 = sqrtP - sqrtA; // (sqrtP - sqrtA) * Q96 / Q96
        // Value of each unit in token1 at sqrtP.
        uint256 u0v = Valuation.token0InToken1(u0, sqrtP);
        uint256 total = Valuation.value(amount0, amount1, sqrtP);
        if (total == 0) return (false, 0);
        // Target token1 share of value: u1 / (u0v + u1).
        uint256 target1 = FullMath.mulDiv(total, u1, u0v + u1);
        if (amount1 > target1) {
            return (false, amount1 - target1);
        }
        // Need more token1: sell token0 worth (target1 - amount1).
        uint256 need1 = target1 - amount1;
        // token1 -> token0 at sqrtP: amount0 = need1 / price.
        uint256 sell0 = FullMath.mulDiv(FullMath.mulDiv(need1, Q96, sqrtP), Q96, sqrtP);
        if (sell0 > amount0) sell0 = amount0;
        return (true, sell0);
    }

    /// @notice Share of the old position's liquidity pulled out of its ticks, in bps.
    /// @dev Over the old range, ticks outside the new range lose all of L_old; overlapping ticks lose
    /// max(0, L_old - L_new). Deploying from an empty position moves nothing.
    function movedBps(int24 oldLower, int24 oldUpper, uint128 oldL, int24 newLower, int24 newUpper, uint128 newL)
        internal
        pure
        returns (uint256)
    {
        if (oldL == 0 || oldUpper <= oldLower) return 0;
        uint256 oldWidth = uint256(int256(oldUpper) - int256(oldLower));
        int256 lo = oldLower > newLower ? int256(oldLower) : int256(newLower);
        int256 hi = oldUpper < newUpper ? int256(oldUpper) : int256(newUpper);
        uint256 overlap = hi > lo ? uint256(hi - lo) : 0;
        uint256 lost = uint256(oldL) * (oldWidth - overlap);
        if (newL < oldL) lost += uint256(oldL - newL) * overlap;
        return FullMath.mulDiv(lost, BPS, uint256(oldL) * oldWidth);
    }

    /// @notice In-range virtual reserves of a pool: x = L/sqrtP, y = L*sqrtP.
    function virtualReserves(uint128 liquidity, uint160 sqrtP) internal pure returns (uint256 x, uint256 y) {
        x = FullMath.mulDiv(liquidity, Q96, sqrtP);
        y = FullMath.mulDiv(liquidity, sqrtP, Q96);
    }

    /// @notice sqrt price limit `slippageBps` away from `sqrtP` in the swap's direction.
    /// @dev price moves by ~2x the sqrt price move, so the sqrt price moves by slippage/2.
    function priceLimit(uint160 sqrtP, bool zeroForOne, uint16 slippageBps) internal pure returns (uint160 limit) {
        if (zeroForOne) {
            uint256 l = FullMath.mulDiv(sqrtP, 2 * BPS - slippageBps, 2 * BPS);
            limit = l <= TickMath.MIN_SQRT_PRICE ? TickMath.MIN_SQRT_PRICE + 1 : uint160(l);
        } else {
            uint256 l = FullMath.mulDiv(sqrtP, 2 * BPS + slippageBps, 2 * BPS);
            limit = l >= TickMath.MAX_SQRT_PRICE ? TickMath.MAX_SQRT_PRICE - 1 : uint160(l);
        }
    }

    /// @notice Output a swap should return at the reference price, net of `slippageBps`.
    function minOut(bool zeroForOne, uint256 amountIn, uint160 refSqrtP, uint16 slippageBps)
        internal
        pure
        returns (uint256)
    {
        uint256 fair = zeroForOne
            ? Valuation.token0InToken1(amountIn, refSqrtP)
            : FullMath.mulDiv(FullMath.mulDiv(amountIn, Q96, refSqrtP), Q96, refSqrtP);
        return FullMath.mulDiv(fair, BPS - slippageBps, BPS);
    }

    function absDiff(int24 a, int24 b) internal pure returns (uint256) {
        return a > b ? uint256(int256(a) - int256(b)) : uint256(int256(b) - int256(a));
    }
}
