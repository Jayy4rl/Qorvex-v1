// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @notice A vault's published rulebook (PRD §4 "Mandate (envelope)" and §12 default parameters).
/// @dev Every field is enforced on-chain. Changes go through QorvexRegistry: risk-reducing changes apply
/// at once, anything else waits for `timelock` and can be vetoed by the sentinel.
struct Mandate {
    // ---- Range bounds ----
    uint24 minWidthTicks; // tickUpper - tickLower lower bound (protocol min ±0.5% => 100 ticks)
    uint24 maxWidthTicks; // tickUpper - tickLower upper bound
    uint16 maxCenterOffsetBps; // |refTick - centre| must be <= this share of the half width
    // ---- Frequency ----
    uint32 minRebalanceInterval; // seconds between rebalances (protocol min 10 minutes)
    uint16 maxRebalancesPerEpoch;
    // ---- Size ----
    uint16 maxMoveBps; // share of the position's liquidity pulled out of its ticks per rebalance
    uint32 maxMovePerEpochBps; // cumulative cap per epoch (may exceed 10_000)
    uint16 maxSwapBpsOfDepth; // swap input <= this share of the swap pool's in-range virtual reserve
    // ---- Price tolerance ----
    uint16 priceToleranceBps; // spot vs TWAP vs Chainlink (protocol max 200)
    uint32 twapWindow; // seconds (10–60 minutes)
    // ---- Cost cap ----
    uint16 costAllowanceBps; // per-rebalance allowance on top of fees earned since the last one
    // ---- Capacity ----
    uint128 maxTvl; // curator-declared ceiling, in token1 units
    uint16 impactThresholdBps; // impact-aware cap: typical rebalance must move the pool <= this
    uint16 typicalSwapBps; // share of TVL a typical rebalance swaps, used by the impact-aware cap
    // ---- Safety ----
    uint24 safeWidthTicks; // preset safe range used by widenToSafeRange()
    uint8 deadmanEpochs; // epochs without intent/heartbeat before anyone may widen
    uint16 maxDrawdownBps; // declared max drawdown of the alpha index; breach allows slashing
    uint16 minBondBps; // curator bond as a share of supply (protocol min 2%)
    // ---- Economics & timing ----
    uint16 performanceFeeBps; // share of alpha paid to the curator (protocol max 20%)
    uint32 epochLength; // seconds (1–7 days)
    uint32 timelock; // vault timelock for risk-increasing changes (>= protocol minimum)
}

/// @notice A curator's rebalance decision, signed off-chain with EIP-712 (PRD §4 "Signed intent").
struct RebalanceIntent {
    address vault;
    bytes32 poolId;
    int24 tickLower;
    int24 tickUpper;
    uint16 maxSlippageBps;
    uint16 minFeeOutBps; // optional rebate floor for netting (release 3); must be 0 until netting ships
    uint64 validAfter;
    uint64 validUntil;
    uint256 nonce;
}

/// @notice Purpose tags the vault passes to the hook as hookData on liquidity removals.
library RemovalPurpose {
    uint8 internal constant INTERNAL = 0; // rebalance, fee collection, derisk, safe-range widening
    uint8 internal constant SENIOR_EXIT = 1; // depositor withdrawal
    uint8 internal constant JUNIOR_EXIT = 2; // curator capital (bond or curator-owned shares)
}

/// @notice Share classes. Release 1 ships Standard only (PRD §4 "Share classes").
library ShareClass {
    uint8 internal constant STANDARD = 0;
}
