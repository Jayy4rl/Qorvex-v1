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
import {IPriceGuard, IQorvexRegistry, IPassportAttester, IShareClassModule} from "../interfaces/IQorvex.sol";
import {IntentVerifier} from "../IntentVerifier.sol";
import {ProtocolConfig} from "../governance/ProtocolConfig.sol";
import {CapacityLib} from "../libraries/CapacityLib.sol";
import {QorvexVaultBase} from "./QorvexVaultBase.sol";

interface IVaultSelf {
    function executeIntentFromSelf(RebalanceIntent calldata intent, bytes calldata signature) external;
    function selfProcessQueue() external returns (bool);
    function selfRebalance(int24 lower, int24 upper, uint16 slippageBps, uint160 ref, uint16 maxSwapBps, uint16 minFeeOutBps)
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

/// @title QorvexVaultAdmin
/// @notice Curator bond (PRD §10), sentinel and liveness actions (PRD §7.6), queued-exit claims and the deposit
/// variants (Permit2, zap) of a Qorvex vault. Never called directly: QorvexVault delegatecalls here.
contract QorvexVaultAdmin is QorvexVaultBase {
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

    /// @notice Pay out a processed request to its receiver. Callable by anyone.
    function claim(uint256 requestId) external nonReentrant returns (uint256 amount0, uint256 amount1) {
        Request storage r = requests[requestId];
        Batch storage b = batches[r.batchId];
        if (r.claimed || r.shares == 0 || !b.processed) revert NotClaimable();
        r.claimed = true;
        amount0 = FullMath.mulDiv(b.amount0, r.shares, b.shares);
        amount1 = FullMath.mulDiv(b.amount1, r.shares, b.shares);
        b.claimedShares += r.shares;
        b.paid0 += amount0;
        b.paid1 += amount1;
        reserved0 -= amount0;
        reserved1 -= amount1;
        if (b.claimedShares == b.shares) {
            // Rounding dust of a fully claimed batch returns to the vault.
            uint256 d0 = b.amount0 - b.paid0;
            uint256 d1 = b.amount1 - b.paid1;
            reserved0 -= d0;
            reserved1 -= d1;
            idle0 += d0;
            idle1 += d1;
        }
        if (amount0 > 0) token0.safeTransfer(r.receiver, amount0);
        if (amount1 > 0) token1.safeTransfer(r.receiver, amount1);
        emit Claimed(requestId, r.receiver, amount0, amount1);
    }

    function postBond(uint256 shares) external nonReentrant {
        _onlyCurator();
        _transfer(msg.sender, address(this), shares);
        bondShares += shares;
        emit BondPosted(msg.sender, shares);
    }

    /// @notice Return bond shares to the curator. Blocked while depositor exits are pending (exit parity)
    /// and below the mandate's minimum bond while other depositors remain.
    function withdrawBond(uint256 shares) external nonReentrant {
        _onlyCurator();
        if (pendingSeniorShares != 0) revert ExitParityBond();
        uint256 remaining = bondShares - shares;
        uint256 supply = totalSupply();
        uint256 others = supply - bondShares - pendingJuniorShares;
        if (others > 0) {
            Mandate memory m = registry.mandateOf(address(this));
            if (remaining * BPS < uint256(m.minBondBps) * supply) revert BondBelowMinimum();
        }
        bondShares = remaining;
        _transfer(address(this), msg.sender, shares);
        emit BondWithdrawn(msg.sender, shares);
    }

    /// @notice Slash bond shares to depositors (burned, so remaining holders own more). Only for objective
    /// events: drawdown beyond the mandate's declared maximum, or a sentinel-confirmed mandate violation.
    function slashBond(uint16 bps, bool confirmedViolation) external nonReentrant {
        _onlySentinel();
        if (bps > BPS) revert ZeroAmount();
        if (!confirmedViolation) {
            Mandate memory m = registry.mandateOf(address(this));
            IPriceGuard.Consensus memory c = guard.consensus(_key, m.priceToleranceBps, m.twapWindow);
            if (!c.ok) revert PriceDisagreement(c.reason);
            (uint256 v, uint256 b) = valuesAt(c.refSqrtPriceX96);
            uint256 e = AlphaLedger.index(v, b);
            uint256 dd = e >= peakAlpha ? 0 : FullMath.mulDiv(peakAlpha - e, BPS, peakAlpha);
            if (dd <= m.maxDrawdownBps) revert NoDrawdownBreach();
        }
        uint256 burnShares = FullMath.mulDiv(bondShares, bps, BPS);
        bondShares -= burnShares;
        _burn(address(this), burnShares);
        emit BondSlashed(burnShares, confirmedViolation);
    }

    /// @notice Pull all liquidity to idle. Sentinel only. Moves nothing out of the vault.
    function derisk() external nonReentrant {
        _onlySentinel();
        IVaultSelf(address(this)).selfProcessQueue();
        uint128 l = liquidity;
        if (l > 0) poolManager.unlock(abi.encode(ACTION_DERISK, ""));
        emit Derisked(msg.sender, l);
    }

    /// @notice Freeze the curator's intents for a bounded time. Can only extend, never shorten.
    function freezeCurator(uint64 duration) external nonReentrant {
        _onlySentinel();
        if (duration > config.maxFreeze()) revert FreezeTooLong();
        uint64 until = uint64(block.timestamp) + duration;
        if (until > frozenUntil) frozenUntil = until;
        emit CuratorFrozen(msg.sender, frozenUntil);
    }

    /// @notice Re-deploy at the mandate's preset safe range around the reference price. Sentinel at any
    /// time; anyone once the curator has missed `deadmanEpochs` epochs without an intent or heartbeat.
    function widenToSafeRange() external nonReentrant {
        Mandate memory m = registry.mandateOf(address(this));
        bool isSentinel = msg.sender == registry.sentinelOf(address(this));
        if (!isSentinel) {
            if (epoch < uint256(lastCuratorEpoch) + m.deadmanEpochs) revert NotAbsent();
            if (lastRebalanceAt != 0 && block.timestamp < uint256(lastRebalanceAt) + m.minRebalanceInterval) {
                revert TooFrequent(lastRebalanceAt + m.minRebalanceInterval);
            }
        }
        IVaultSelf(address(this)).selfProcessQueue();
        IPriceGuard.Consensus memory c = guard.consensus(_key, m.priceToleranceBps, m.twapWindow);
        if (!c.ok) revert PriceDisagreement(c.reason);
        int24 spacing = _key.tickSpacing;
        int24 half = int24(m.safeWidthTicks / 2) / spacing * spacing;
        if (half == 0) half = spacing;
        int24 centre = _floor(c.refTick, spacing);
        int24 lower = centre - half;
        int24 upper = centre + half;
        if (lower < TickMath.minUsableTick(spacing)) lower = TickMath.minUsableTick(spacing);
        if (upper > TickMath.maxUsableTick(spacing)) upper = TickMath.maxUsableTick(spacing);
        IVaultSelf(address(this)).selfRebalance(lower, upper, m.priceToleranceBps, c.refSqrtPriceX96, m.maxSwapBpsOfDepth, 0);
        lastRebalanceAt = uint64(block.timestamp);
        emit WidenedToSafeRange(msg.sender, lower, upper);
    }

    /// @notice Curator liveness signal for the dead-man trigger.
    function heartbeat() external {
        (address curator, address key,,) = registry.vaultInfo(address(this));
        if (msg.sender != curator && msg.sender != key) revert OnlyCurator();
        lastCuratorEpoch = epoch;
        emit Heartbeat(msg.sender, epoch);
    }

    /// @notice Same as deposit, pulling tokens through a Permit2 batch signature (one signature, no approvals).
    function depositWithPermit2(
        uint256 amount0Max,
        uint256 amount1Max,
        uint256 minShares,
        uint8 shareClass,
        address receiver,
        ISignatureTransfer.PermitBatchTransferFrom calldata permit,
        bytes calldata signature
    ) external nonReentrant returns (uint256 shares, uint256 amount0, uint256 amount1) {
        if (
            permit.permitted.length != 2 || permit.permitted[0].token != address(token0)
                || permit.permitted[1].token != address(token1)
        ) revert InvalidPermit();
        uint160 ref;
        (shares, amount0, amount1, ref) = IVaultSelf(address(this)).quoteDeposit(amount0Max, amount1Max, minShares, shareClass);
        ISignatureTransfer.SignatureTransferDetails[] memory details = new ISignatureTransfer.SignatureTransferDetails[](2);
        details[0] = ISignatureTransfer.SignatureTransferDetails(address(this), amount0);
        details[1] = ISignatureTransfer.SignatureTransferDetails(address(this), amount1);
        permit2.permitTransferFrom(permit, details, msg.sender, signature);
        if (shareClass == ShareClass.STANDARD) {
            IVaultSelf(address(this)).selfBook(shares, amount0, amount1, amount0, amount1, ref, receiver, msg.sender);
        } else {
            address module = registry.classModuleOf(address(this), shareClass);
            IVaultSelf(address(this)).selfBook(shares, amount0, amount1, amount0, amount1, ref, module, msg.sender);
            IShareClassModule(module).onClassDeposit(shareClass, receiver, shares, msg.sender);
            emit ClassDeposit(shareClass, module, receiver, shares);
        }
    }

    /// @notice Deposit any mix (including a single token). The surplus is swapped through the allowed swap
    /// venue to the vault's ratio inside one PoolManager unlock, then deposited pro-rata; leftovers refunded.
    /// @dev For two-token inputs (e.g. migrations) the HODL basket uses the input mix; for single-token
    /// inputs it uses the mix actually deposited, so a one-sided deposit is never benchmarked against
    /// holding one token (which would pay the curator for market beta).
    function zapDeposit(uint256 amount0, uint256 amount1, uint256 minShares, address receiver)
        external
        nonReentrant
        returns (uint256 shares)
    {
        if (amount0 == 0 && amount1 == 0) revert ZeroAmount();
        if (totalSupply() == 0) revert VaultEmpty();
        Mandate memory m = registry.mandateOf(address(this));
        IPriceGuard.Consensus memory c = guard.consensus(_key, m.priceToleranceBps, m.twapWindow);
        if (!c.ok) revert PriceDisagreement(c.reason);
        if (amount0 > 0) token0.safeTransferFrom(msg.sender, address(this), amount0);
        if (amount1 > 0) token1.safeTransferFrom(msg.sender, address(this), amount1);

        (uint256 x, uint256 y) = _zapToRatio(amount0, amount1, c.refSqrtPriceX96, m.priceToleranceBps);
        uint256 used0;
        uint256 used1;
        (shares, used0, used1,) = IVaultSelf(address(this)).quoteDeposit(x, y, minShares, ShareClass.STANDARD);
        bool twoToken = amount0 > 0 && amount1 > 0;
        IVaultSelf(address(this)).selfBook(shares, used0, used1, twoToken ? amount0 : used0, twoToken ? amount1 : used1, c.refSqrtPriceX96, receiver, msg.sender);
        if (x > used0) token0.safeTransfer(msg.sender, x - used0);
        if (y > used1) token1.safeTransfer(msg.sender, y - used1);
    }

    /// @dev Swap the surplus of (x, y) so the remainder matches the vault's own token ratio at `ref`.
    function _zapToRatio(uint256 x, uint256 y, uint160 ref, uint16 tol) internal returns (uint256, uint256) {
        (uint256 t0, uint256 t1) = totalsAt(ref);
        uint256 tv0 = Valuation.token0InToken1(t0, ref);
        uint256 target1 = tv0 + t1 == 0 ? 0 : FullMath.mulDiv(Valuation.value(x, y, ref), t1, tv0 + t1);
        bool zeroForOne;
        uint256 amountIn;
        if (y > target1) {
            amountIn = y - target1;
        } else {
            amountIn = FullMath.mulDiv(FullMath.mulDiv(target1 - y, RebalanceMath.Q96, ref), RebalanceMath.Q96, ref);
            if (amountIn > x) amountIn = x;
            zeroForOne = true;
        }
        if (amountIn == 0) return (x, y);
        bytes memory ret = poolManager.unlock(abi.encode(ACTION_ZAP, abi.encode(zeroForOne, amountIn, ref, tol)));
        (uint256 spent, uint256 got) = abi.decode(ret, (uint256, uint256));
        return zeroForOne ? (x - spent, y + got) : (x + got, y - spent);
    }

    function _floor(int24 tick, int24 spacing) internal pure returns (int24) {
        int24 c = tick / spacing;
        if (tick < 0 && tick % spacing != 0) c--;
        return c * spacing;
    }

    /// @notice Remove the liquidity owed to queued exits: depositors first, then curator capital.
    /// Callable by anyone (Reactive CRON, keepers, the depositor). Returns false if the pool price is
    /// currently away from its TWAP (removal would happen at a manipulated price).
    function processQueue() external nonReentrant returns (bool) {
        return IVaultSelf(address(this)).selfProcessQueue();
    }

    // ------------------------------------------------------------------ submitter tips (PRD §10)

    /// @notice Curator funds submitter tips with its own shares (never vault assets).
    function fundTips(uint256 shares) external nonReentrant {
        _onlyCurator();
        _transfer(msg.sender, address(this), shares);
        tipShares += shares;
        emit TipsFunded(msg.sender, shares);
    }

    /// @notice Curator takes unused tip shares back; like the bond, not while depositor exits are pending.
    function withdrawTips(uint256 shares) external nonReentrant {
        _onlyCurator();
        if (pendingSeniorShares != 0) revert ExitParityBond();
        tipShares -= shares;
        _transfer(address(this), msg.sender, shares);
        emit TipsWithdrawn(msg.sender, shares);
    }
}
