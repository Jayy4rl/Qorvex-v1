// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TransientStateLibrary} from "@uniswap/v4-core/src/libraries/TransientStateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta, BalanceDeltaLibrary} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {ISignatureTransfer} from "permit2/src/interfaces/ISignatureTransfer.sol";

import {Mandate, RebalanceIntent, RemovalPurpose, ShareClass} from "../libraries/Types.sol";
import {AlphaLedger} from "../libraries/AlphaLedger.sol";
import {Valuation} from "../libraries/Valuation.sol";
import {RebalanceMath} from "../libraries/RebalanceMath.sol";
import {IPriceGuard, IQorvexRegistry, IPassportAttester} from "../interfaces/IQorvex.sol";
import {IntentVerifier} from "../IntentVerifier.sol";
import {ProtocolConfig} from "../governance/ProtocolConfig.sol";
import {CapacityLib} from "../libraries/CapacityLib.sol";
import {QorvexVaultBase} from "./QorvexVaultBase.sol";

interface IVaultSelf {
    function executeIntentFromSelf(RebalanceIntent calldata intent, bytes calldata signature) external;
    function selfProcessQueue() external returns (bool);
    function selfRebalance(int24 lower, int24 upper, uint16 slippageBps, uint160 ref, uint16 maxSwapBps)
        external
        returns (QorvexVaultBase.RebalanceResult memory);
    function selfBook(
        uint256 shares,
        uint256 amount0,
        uint256 amount1,
        uint256 mix0,
        uint256 mix1,
        uint160 ref,
        address receiver,
        address depositor
    ) external;
    function quoteDeposit(uint256 amount0Max, uint256 amount1Max, uint256 minShares, uint8 shareClass)
        external
        view
        returns (uint256 shares, uint256 amount0, uint256 amount1, uint160 refSqrtPriceX96);
}

/// @title QorvexVaultExtension
/// @notice Epoch checkpoint (PRD §7.4), curator bond (PRD §10) and sentinel / liveness actions (PRD §7.6) of a
/// Qorvex vault. Never called directly: QorvexVault delegatecalls here, so all state is the vault's.
contract QorvexVaultExtension is QorvexVaultBase {
    using SafeERC20 for IERC20;
    using StateLibrary for IPoolManager;
    using PoolIdLibrary for PoolKey;

    constructor(
        IPoolManager _poolManager,
        IQorvexRegistry _registry,
        IntentVerifier _verifier,
        IPriceGuard _guard,
        IPassportAttester _passport,
        ProtocolConfig _config,
        ISignatureTransfer _permit2,
        address _factory
    ) QorvexVaultBase(_poolManager, _registry, _verifier, _guard, _passport, _config, _permit2, _factory) {}

    // ------------------------------------------------------------------ checkpoint (PRD §7.4)

    /// @notice Close the epoch: collect fees, value vault and HODL basket at the reference price, settle the
    /// alpha fee above the high-water mark, write the passport attestation and refresh capacity.
    /// Callable by anyone once the epoch has ended. If prices disagree, fee settlement waits.
    function checkpoint() external nonReentrant returns (bool priceOk) {
        Mandate memory m = registry.mandateOf(address(this));
        uint256 endsAt = uint256(epochStart) + m.epochLength;
        if (block.timestamp < endsAt) revert EpochNotOver(uint64(endsAt));
        IVaultSelf(address(this)).selfProcessQueue();
        if (liquidity > 0) poolManager.unlock(abi.encode(ACTION_POKE, ""));

        uint64 closing = epoch;
        uint256 elapsed = (block.timestamp - epochStart) / m.epochLength;
        epochStart += uint64(elapsed * m.epochLength);
        epoch = closing + 1;

        IPriceGuard.Consensus memory c = guard.consensus(_key, m.priceToleranceBps, m.twapWindow);
        priceOk = c.ok;
        uint256 alpha;
        uint256 feeShares;
        uint256 tvl;
        bytes32 uid;
        address curator = registry.curatorOf(address(this));
        if (priceOk) {
            (alpha, feeShares, tvl) = _settleFees(m, c.refSqrtPriceX96, curator);
            _observeAlpha(c.refSqrtPriceX96);
            uint256 startAlpha = epochStartAlpha;
            int256 ret = (int256(alpha) - int256(startAlpha)) * int256(BPS) / int256(startAlpha);
            IPassportAttester.EpochStats memory s = IPassportAttester.EpochStats({
                epoch: closing,
                alphaIndex: alpha,
                epochReturnBps: ret,
                maxDrawdownBps: epochMaxDrawdownBps,
                rebalanceCount: rebalancesThisEpoch,
                intentRejections: rejectionsThisEpoch,
                tvl: tvl
            });
            try passport.attestEpoch(address(this), closing, s) returns (bytes32 u) {
                uid = u;
            } catch {}
            epochStartAlpha = alpha;
            _recomputeCapacity(m, curator);
        }
        // Liveness bookkeeping for the next epoch.
        rebalancesThisEpoch = 0;
        rejectionsThisEpoch = 0;
        movedBpsThisEpoch = 0;
        epochMaxDrawdownBps = 0;
        emit Checkpoint(closing, priceOk, alpha, highWaterMark, feeShares, tvl, capacityCap, uid);
    }

    /// @notice Registry-only: settle fees at the old rate before a fee change lands (PRD §7.7).
    function settleFeesForMandateChange() external nonReentrant returns (bool settled) {
        if (msg.sender != address(registry)) revert OnlyRegistry();
        Mandate memory m = registry.mandateOf(address(this));
        IPriceGuard.Consensus memory c = guard.consensus(_key, m.priceToleranceBps, m.twapWindow);
        if (!c.ok) return false;
        _settleFees(m, c.refSqrtPriceX96, registry.curatorOf(address(this)));
        return true;
    }

    // ------------------------------------------------------------------ curator bond (PRD §10)

    // ------------------------------------------------------------------ sentinel & liveness (PRD §6, §7.6)

    // ------------------------------------------------------------------ deposit variants & intent reporting

    /// @notice Factory-only: the curator's initial bond, which is also the vault's first deposit.
    function seedBond(uint256 amount0, uint256 amount1, address curator) external nonReentrant returns (uint256 shares) {
        if (msg.sender != factory) revert OnlyFactory();
        Mandate memory m = registry.mandateOf(address(this));
        IPriceGuard.Consensus memory c = guard.consensus(_key, m.priceToleranceBps, m.twapWindow);
        if (!c.ok) revert PriceDisagreement(c.reason);
        _recomputeCapacity(m, curator);
        uint256 used0;
        uint256 used1;
        (shares, used0, used1,) = _quoteDeposit(amount0, amount1, 1, ShareClass.STANDARD);
        token0.safeTransferFrom(msg.sender, address(this), used0);
        token1.safeTransferFrom(msg.sender, address(this), used1);
        _book(shares, used0, used1, used0, used1, c.refSqrtPriceX96, address(this), msg.sender);
        bondShares += shares;
        emit BondPosted(curator, shares);
    }

    /// @notice Try a signed intent; if it fails a mandate rule, burn its nonce and count it against the
    /// curator's passport (intent rejections). Non-mandate failures (price, signature, window) revert.
    /// @return executed True if the intent passed and was executed.
    function reportRejectedIntent(RebalanceIntent calldata intent, bytes calldata signature)
        external
        returns (bool executed)
    {
        if (_isLocked()) revert Reentrancy();
        try IVaultSelf(address(this)).executeIntentFromSelf(intent, signature) {
            return true;
        } catch (bytes memory reason) {
            bytes4 sel = bytes4(reason);
            if (!_isMandateViolation(sel)) revert NotAMandateViolation(reason);
            verifier.consume(intent, signature);
            rejectionsThisEpoch++;
            emit IntentRejected(intent.nonce, sel);
            return false;
        }
    }

    function _isMandateViolation(bytes4 s) internal pure returns (bool) {
        return s == RangeWidth.selector || s == RangeMisaligned.selector || s == RangeOffCentre.selector
            || s == TooFrequent.selector || s == EpochRebalanceLimit.selector || s == SlippageAboveMandate.selector
            || s == MoveTooLarge.selector || s == EpochMoveLimit.selector || s == CostCapExceeded.selector
            || s == SwapPriceTooLow.selector;
    }

    // ------------------------------------------------------------------ ledger internals

    function _settleFees(Mandate memory m, uint160 ref, address curator)
        internal
        returns (uint256 alpha, uint256 feeShares, uint256 tvl)
    {
        uint256 basketValue;
        (tvl, basketValue) = valuesAt(ref);
        uint256 supply = totalSupply();
        uint256 e = AlphaLedger.index(tvl, basketValue);
        uint256 hwm = highWaterMark;
        uint256 eNet;
        (feeShares, eNet) = AlphaLedger.performanceFee(e, hwm, m.performanceFeeBps, tvl, basketValue, supply);
        if (feeShares > 0) {
            uint256 protocolShares = FullMath.mulDiv(feeShares, config.protocolFeeShareBps(), BPS);
            if (protocolShares > 0) _mint(config.treasury(), protocolShares);
            _mint(curator, feeShares - protocolShares);
            basket0 = AlphaLedger.scaleBasket(basket0, e, eNet);
            basket1 = AlphaLedger.scaleBasket(basket1, e, eNet);
            emit FeesSettled(e, feeShares - protocolShares, protocolShares, eNet);
        }
        if (eNet > hwm) highWaterMark = eNet; // never decreases
        (, basketValue) = valuesAt(ref);
        alpha = AlphaLedger.index(tvl, basketValue);
    }

    /// @dev CapacityController: min(passport tier cap, impact-aware cap). Mandate ceiling and bond cap apply live.
    function _recomputeCapacity(Mandate memory m, address curator) internal {
        uint8 tier = passport.tierOf(curator);
        uint256 tierCap = passport.tierCap(tier) / shareScale; // tier caps are 18-dec quote units
        PoolKey memory venue = config.swapVenue(_key);
        PoolId vid = venue.toId();
        uint128 vl = poolManager.getLiquidity(vid);
        uint256 impact = type(uint256).max;
        if (vl > 0) {
            (uint160 vs,,,) = poolManager.getSlot0(vid);
            (, uint256 y) = RebalanceMath.virtualReserves(vl, vs);
            impact = CapacityLib.impactCap(y, m.impactThresholdBps, m.typicalSwapBps);
        }
        capacityCap = CapacityLib.min(tierCap, impact);
    }

    // ------------------------------------------------------------------ signed-intent rebalance (PRD §7.3)

    /// @notice Execute a curator-signed rebalance. Callable by anyone; the submitter gains no authority.
    function executeIntent(RebalanceIntent calldata intent, bytes calldata signature) external nonReentrant {
        _executeIntent(intent, signature);
    }

    /// @dev Self-call target used by `reportRejectedIntent` so a failing intent reverts in isolation.
    function executeIntentFromSelf(RebalanceIntent calldata intent, bytes calldata signature) external nonReentrant {
        if (msg.sender != address(this)) revert OnlySelf();
        _executeIntent(intent, signature);
    }

    function _executeIntent(RebalanceIntent calldata intent, bytes calldata signature) internal {
        if (intent.vault != address(this) || intent.poolId != PoolId.unwrap(poolId)) revert WrongVault();
        if (block.timestamp < frozenUntil) revert CuratorIsFrozen(frozenUntil);
        if (intent.minFeeOutBps != 0) revert NettingUnavailable();
        verifier.consume(intent, signature);

        Mandate memory m = registry.mandateOf(address(this));
        IVaultSelf(address(this)).selfProcessQueue();
        IPriceGuard.Consensus memory c = guard.consensus(_key, m.priceToleranceBps, m.twapWindow);
        if (!c.ok) revert PriceDisagreement(c.reason);

        _checkRange(m, intent.tickLower, intent.tickUpper, c.refTick);
        if (lastRebalanceAt != 0 && block.timestamp < uint256(lastRebalanceAt) + m.minRebalanceInterval) {
            revert TooFrequent(lastRebalanceAt + m.minRebalanceInterval);
        }
        if (rebalancesThisEpoch >= m.maxRebalancesPerEpoch) revert EpochRebalanceLimit();
        if (intent.maxSlippageBps > m.priceToleranceBps) revert SlippageAboveMandate();

        RebalanceResult memory r = IVaultSelf(address(this)).selfRebalance(intent.tickLower, intent.tickUpper, intent.maxSlippageBps, c.refSqrtPriceX96, m.maxSwapBpsOfDepth);

        if (r.movedBps > m.maxMoveBps) revert MoveTooLarge(r.movedBps);
        uint256 epochMoved = uint256(movedBpsThisEpoch) + r.movedBps;
        if (epochMoved > m.maxMovePerEpochBps) revert EpochMoveLimit(epochMoved);
        uint256 costCap = Valuation.value(feesSince0, feesSince1, c.refSqrtPriceX96)
            + FullMath.mulDiv(r.valueBefore, m.costAllowanceBps, BPS);
        if (r.cost > costCap) revert CostCapExceeded(r.cost, costCap);

        movedBpsThisEpoch = uint32(epochMoved);
        rebalancesThisEpoch++;
        lastRebalanceAt = uint64(block.timestamp);
        lastCuratorEpoch = epoch;
        feesSince0 = 0;
        feesSince1 = 0;
        _observeAlpha(c.refSqrtPriceX96);
        emit IntentExecuted(
            intent.nonce,
            msg.sender,
            intent.tickLower,
            intent.tickUpper,
            liquidity,
            r.cost,
            r.movedBps,
            r.swapIn,
            r.swapOut,
            r.zeroForOne
        );
    }

    /// @dev Range bounds: width, tick spacing, reference price inside and near the centre.
    function _checkRange(Mandate memory m, int24 lower, int24 upper, int24 refTick) internal view {
        int24 spacing = _key.tickSpacing;
        if (lower % spacing != 0 || upper % spacing != 0 || lower >= upper) revert RangeMisaligned();
        if (lower < TickMath.minUsableTick(spacing) || upper > TickMath.maxUsableTick(spacing)) revert RangeMisaligned();
        uint256 width = uint256(int256(upper) - int256(lower));
        if (width < m.minWidthTicks || width > m.maxWidthTicks) revert RangeWidth(width);
        if (refTick < lower || refTick >= upper) revert RangeOffCentre(BPS);
        // offset / halfWidth == |2*ref - (lower+upper)| / width
        int256 twice = int256(refTick) * 2 - (int256(lower) + int256(upper));
        uint256 twiceOffset = uint256(twice < 0 ? -twice : twice);
        uint256 offsetBps = FullMath.mulDiv(twiceOffset, BPS, width);
        if (offsetBps > m.maxCenterOffsetBps) revert RangeOffCentre(offsetBps);
    }

    // ------------------------------------------------------------------ deposits (PRD §7.2)

    /// @notice Pro-rata deposit at the reference price. Takes the vault's own token mix (rounded up), mints
    /// shares (rounded down), adds the deposit's mix to the HODL basket and checks capacity.
    function deposit(uint256 amount0Max, uint256 amount1Max, uint256 minShares, uint8 shareClass, address receiver)
        external
        nonReentrant
        returns (uint256 shares, uint256 amount0, uint256 amount1)
    {
        uint160 ref;
        (shares, amount0, amount1, ref) = _quoteDeposit(amount0Max, amount1Max, minShares, shareClass);
        if (amount0 > 0) token0.safeTransferFrom(msg.sender, address(this), amount0);
        if (amount1 > 0) token1.safeTransferFrom(msg.sender, address(this), amount1);
        _book(shares, amount0, amount1, amount0, amount1, ref, receiver, msg.sender);
    }

    function _quoteDeposit(uint256 amount0Max, uint256 amount1Max, uint256 minShares, uint8 shareClass)
        internal
        view
        returns (uint256 shares, uint256 amount0, uint256 amount1, uint160 ref)
    {
        if (shareClass != ShareClass.STANDARD) revert UnsupportedShareClass();
        Mandate memory m = registry.mandateOf(address(this));
        IPriceGuard.Consensus memory c = guard.consensus(_key, m.priceToleranceBps, m.twapWindow);
        if (!c.ok) revert PriceDisagreement(c.reason);
        ref = c.refSqrtPriceX96;
        uint256 supply = totalSupply();
        (uint256 t0, uint256 t1) = totalsAt(ref);
        if (supply == 0) {
            (amount0, amount1) = (amount0Max, amount1Max);
            shares = Valuation.value(amount0, amount1, ref) * shareScale;
        } else {
            if (t0 == 0 && t1 == 0) revert VaultEmpty();
            uint256 s0 = t0 == 0 ? type(uint256).max : FullMath.mulDiv(amount0Max, supply, t0);
            uint256 s1 = t1 == 0 ? type(uint256).max : FullMath.mulDiv(amount1Max, supply, t1);
            shares = s0 < s1 ? s0 : s1;
            amount0 = t0 == 0 ? 0 : FullMath.mulDivRoundingUp(shares, t0, supply);
            amount1 = t1 == 0 ? 0 : FullMath.mulDivRoundingUp(shares, t1, supply);
        }
        if (shares == 0) revert ZeroAmount();
        if (shares < minShares) revert SlippageExceeded();
        uint256 tvlBefore = Valuation.value(t0, t1, ref);
        uint256 tvlAfter = Valuation.value(t0 + amount0, t1 + amount1, ref);
        if (supply != 0) {
            uint256 cap = depositCap(tvlBefore);
            if (tvlAfter > cap) revert CapacityExceeded(tvlAfter, cap);
        } else if (tvlAfter > m.maxTvl) {
            revert CapacityExceeded(tvlAfter, m.maxTvl);
        }
    }

    /// @dev Credits idle, the HODL basket (equalised so E is unchanged) and mints shares.
    function _book(
        uint256 shares,
        uint256 amount0,
        uint256 amount1,
        uint256 mix0,
        uint256 mix1,
        uint160 ref,
        address receiver,
        address depositor
    ) internal {
        uint256 supply = totalSupply();
        if (supply == 0) {
            // Fresh (or fully exited) vault: the ledger restarts at E = 1.
            highWaterMark = ONE;
            peakAlpha = ONE;
            epochStartAlpha = ONE;
            basket0 = mix0;
            basket1 = mix1;
            if (mix0 != amount0 || mix1 != amount1) {
                uint256 dv = Valuation.value(mix0, mix1, ref);
                uint256 tv = Valuation.value(amount0, amount1, ref);
                basket0 = AlphaLedger.basketForDeposit(mix0, dv, tv);
                basket1 = AlphaLedger.basketForDeposit(mix1, dv, tv);
            }
        } else {
            uint256 bv = Valuation.value(basket0, basket1, ref);
            uint256 target = FullMath.mulDivRoundingUp(bv, shares, supply);
            uint256 dv = Valuation.value(mix0, mix1, ref);
            basket0 += AlphaLedger.basketForDeposit(mix0, dv, target);
            basket1 += AlphaLedger.basketForDeposit(mix1, dv, target);
        }
        idle0 += amount0;
        idle1 += amount1;
        _mint(receiver, shares);
        (uint256 t0, uint256 t1) = totalsAt(ref);
        emit Deposited(depositor, receiver, shares, amount0, amount1, Valuation.value(t0, t1, ref));
    }

    function selfBook(
        uint256 shares,
        uint256 amount0,
        uint256 amount1,
        uint256 mix0,
        uint256 mix1,
        uint160 ref,
        address receiver,
        address depositor
    ) external {
        _onlySelfLocked();
        _book(shares, amount0, amount1, mix0, mix1, ref, receiver, depositor);
    }

    /// @notice Preview a pro-rata deposit: shares minted and exact token amounts taken, at the reference price.
    /// Reverts with the same errors `deposit` would (price disagreement, capacity, slippage).
    function quoteDeposit(uint256 amount0Max, uint256 amount1Max, uint256 minShares, uint8 shareClass)
        external
        view
        returns (uint256 shares, uint256 amount0, uint256 amount1, uint160 refSqrtPriceX96)
    {
        return _quoteDeposit(amount0Max, amount1Max, minShares, shareClass);
    }
}
