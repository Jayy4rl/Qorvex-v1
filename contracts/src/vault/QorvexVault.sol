// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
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
import {IPriceGuard, IQorvexRegistry, IPassportAttester, IShareClassModule, IQorvexNettingFiller} from "../interfaces/IQorvex.sol";
import {IntentVerifier} from "../IntentVerifier.sol";
import {ProtocolConfig} from "../governance/ProtocolConfig.sol";
import {QorvexVaultBase} from "./QorvexVaultBase.sol";
import {QorvexVaultExtension} from "./QorvexVaultExtension.sol";
import {QorvexVaultFlows} from "./QorvexVaultFlows.sol";

/// @title QorvexVault
/// @notice One vault per curator strategy (PRD §5, §6). Holds the hook-gated position and idle balances,
/// issues ERC-20 shares, runs the exit queue, the alpha ledger and the capacity controller.
///
/// Security properties (PRD §6 invariants):
///  1. Only this vault (registered with the hook) changes liquidity in its pool position.
///  2. Every rebalance satisfies every mandate rule at execution time or the whole call reverts.
///  3. Intent nonces execute at most once (IntentVerifier).
///  4. Rounding favours the vault: deposit shares round down, deposit amounts round up, payouts round down.
///  5. Curator capital cannot leave while depositor exits are pending (here and in the hook).
///  6. Fees mint only above the high-water mark, which never decreases.
///  7. Only the depositor can send their assets out; sentinel actions only move funds to idle/safe range.
///  8. Withdrawals never read the oracle; fee settlement is skipped, never the withdrawal.
///  9. Mandate changes that add risk wait for the timelock; withdrawals stay open meanwhile.
/// Idle balances are tracked internally, so tokens sent directly cannot move the share price.
contract QorvexVault is QorvexVaultBase, IUnlockCallback {
    using SafeERC20 for IERC20;
    using StateLibrary for IPoolManager;
    using TransientStateLibrary for IPoolManager;
    using PoolIdLibrary for PoolKey;
    using BalanceDeltaLibrary for BalanceDelta;

    /// @notice Intents, checkpoint and ledger logic; reached by delegatecall from `fallback`.
    address public immutable extension;
    /// @notice Bond, sentinel, claim and deposit-variant logic; reached by delegatecall from `fallback`.
    address public immutable admin;
    /// @notice Deposits and withdrawal requests; reached by delegatecall from `fallback`.
    address public immutable flows;

    constructor(
        IPoolManager _poolManager,
        IQorvexRegistry _registry,
        IntentVerifier _verifier,
        IPriceGuard _guard,
        IPassportAttester _passport,
        ProtocolConfig _config,
        ISignatureTransfer _permit2,
        address _factory,
        address _extension,
        address _admin,
        address _flows
    ) QorvexVaultBase(_poolManager, _registry, _verifier, _guard, _passport, _config, _permit2, _factory) {
        extension = _extension;
        admin = _admin;
        flows = _flows;
    }

    function initialize(PoolKey calldata key, string calldata name_, string calldata symbol_) external initializer {
        if (msg.sender != factory) revert OnlyFactory();
        __ERC20_init(name_, symbol_);
        _key = key;
        poolId = key.toId();
        token0 = IERC20(Currency.unwrap(key.currency0));
        token1 = IERC20(Currency.unwrap(key.currency1));
        uint8 d1 = IERC20Metadata(address(token1)).decimals();
        shareScale = d1 < 18 ? 10 ** (18 - d1) : 1;
        nextRequestId = 1;
        nextBatchId = 3;
        openSeniorBatch = 1;
        openJuniorBatch = 2;
        batches[2].junior = true;
        epochStart = uint64(block.timestamp);
        highWaterMark = ONE;
        peakAlpha = ONE;
        epochStartAlpha = ONE;
    }

    // ------------------------------------------------------------------ deposits (PRD §7.2)

    // ------------------------------------------------------------------ withdrawals (PRD §7.5)

    // ------------------------------------------------------------------ signed-intent rebalance (PRD §7.3)

    // ------------------------------------------------------------------ PoolManager unlock

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != address(poolManager)) revert OnlyPoolManager();
        if (!_isLocked()) revert Reentrancy();
        (uint8 action, bytes memory params) = abi.decode(data, (uint8, bytes));
        bytes memory ret;
        if (action == ACTION_REDEEM) ret = _cbRedeem(params);
        else if (action == ACTION_REBALANCE) ret = _cbRebalance(params);
        else if (action == ACTION_POKE) _collect(RemovalPurpose.INTERNAL);
        else if (action == ACTION_DERISK) _removeAllToIdle();
        else if (action == ACTION_ZAP) ret = _cbZap(params);
        _settle();
        return ret;
    }

    function _cbRedeem(bytes memory params) internal returns (bytes memory) {
        (uint256 shares, uint256 supply, uint8 purpose, uint8 zapMode) =
            abi.decode(params, (uint256, uint256, uint8, uint8));
        uint256 out0;
        uint256 out1;
        uint128 l = liquidity;
        if (l > 0) {
            uint128 liqShare = uint128(FullMath.mulDiv(l, shares, supply));
            (uint256 p0, uint256 p1, uint256 f0, uint256 f1) = _modify(tickLower, tickUpper, -int256(uint256(liqShare)), purpose);
            idle0 += f0;
            idle1 += f1;
            feesSince0 += f0;
            feesSince1 += f1;
            liquidity = l - liqShare;
            out0 = p0;
            out1 = p1;
        }
        uint256 part0 = FullMath.mulDiv(idle0, shares, supply);
        uint256 part1 = FullMath.mulDiv(idle1, shares, supply);
        idle0 -= part0;
        idle1 -= part1;
        out0 += part0;
        out1 += part1;
        if (zapMode == 1 && out1 > 0) {
            (uint256 spent, uint256 got) = _swap(config.swapVenue(_key), false, out1, TickMath.MAX_SQRT_PRICE - 1);
            out1 -= spent;
            out0 += got;
        } else if (zapMode == 2 && out0 > 0) {
            (uint256 spent, uint256 got) = _swap(config.swapVenue(_key), true, out0, TickMath.MIN_SQRT_PRICE + 1);
            out0 -= spent;
            out1 += got;
        }
        return abi.encode(out0, out1);
    }

    function _cbRebalance(bytes memory params) internal returns (bytes memory) {
        (int24 lower, int24 upper, uint16 slippageBps, uint160 ref, uint16 maxSwapBps, uint16 minFeeOutBps) =
            abi.decode(params, (int24, int24, uint16, uint160, uint16, uint16));
        _removeAllToIdle();

        uint160 sqrtA = TickMath.getSqrtPriceAtTick(lower);
        uint160 sqrtB = TickMath.getSqrtPriceAtTick(upper);
        (uint160 sqrtP,,,) = poolManager.getSlot0(poolId);
        (bool zeroForOne, uint256 amountIn) = RebalanceMath.swapToRatio(idle0, idle1, sqrtP, sqrtA, sqrtB);
        uint256 spent;
        uint256 got;
        // Release 3 netting: the allowlisted filler takes (part of) the swap leg off-pool, paying at least the
        // reference price plus the intent's rebate floor; only the remainder trades on the venue.
        address filler = _netFiller();
        if (amountIn > 0 && filler != address(0)) {
            uint256 net = _netMax() < amountIn ? _netMax() : amountIn;
            (spent, got) = _netFill(filler, zeroForOne, net, ref, minFeeOutBps);
            amountIn -= spent;
        }
        if (amountIn > 0) {
            PoolKey memory venue = config.swapVenue(_key);
            PoolId vid = venue.toId();
            (uint160 vs,,,) = poolManager.getSlot0(vid);
            (uint256 rx, uint256 ry) = RebalanceMath.virtualReserves(poolManager.getLiquidity(vid), vs);
            uint256 depthCap = FullMath.mulDiv(zeroForOne ? rx : ry, maxSwapBps, BPS);
            if (amountIn > depthCap) amountIn = depthCap; // mandate: max swap as a share of pool depth
            if (amountIn > 0) {
                (uint256 sIn, uint256 sOut) =
                    _swap(venue, zeroForOne, amountIn, RebalanceMath.priceLimit(vs, zeroForOne, slippageBps));
                uint256 floorOut = RebalanceMath.minOut(zeroForOne, sIn, ref, slippageBps);
                if (sOut < floorOut) revert SwapPriceTooLow(sOut, floorOut);
                if (zeroForOne) {
                    idle0 -= sIn;
                    idle1 += sOut;
                } else {
                    idle1 -= sIn;
                    idle0 += sOut;
                }
                spent += sIn;
                got += sOut;
            }
        }

        (sqrtP,,,) = poolManager.getSlot0(poolId);
        uint128 newL = LiquidityAmounts.getLiquidityForAmounts(
            sqrtP, sqrtA, sqrtB, idle0 > 1 ? idle0 - 1 : 0, idle1 > 1 ? idle1 - 1 : 0
        );
        tickLower = lower;
        tickUpper = upper;
        if (newL > 0) {
            (int256 d0, int256 d1) = _modifyRaw(lower, upper, int256(uint256(newL)), RemovalPurpose.INTERNAL);
            idle0 -= uint256(-d0);
            idle1 -= uint256(-d1);
            liquidity = newL;
        }
        return abi.encode(spent, got, zeroForOne);
    }

    /// @dev Off-pool fill of `amountIn` with the netting filler. Settles first so removed liquidity sits in the
    /// vault's balance, sends the input, and requires the output to beat the reference price by the rebate floor.
    function _netFill(address filler, bool zeroForOne, uint256 amountIn, uint160 ref, uint16 rebateBps)
        internal
        returns (uint256 spent, uint256 got)
    {
        if (amountIn == 0) return (0, 0);
        _settle();
        (IERC20 tIn, IERC20 tOut) = zeroForOne ? (token0, token1) : (token1, token0);
        uint256 floorOut = FullMath.mulDiv(RebalanceMath.minOut(zeroForOne, amountIn, ref, 0), BPS + rebateBps, BPS);
        uint256 before = tOut.balanceOf(address(this));
        tIn.safeTransfer(filler, amountIn);
        IQorvexNettingFiller(filler).onNettedFill(address(tIn), amountIn, address(tOut), floorOut);
        got = tOut.balanceOf(address(this)) - before;
        if (got < floorOut) revert NettedFillShort(got, floorOut);
        spent = amountIn;
        if (zeroForOne) {
            idle0 -= spent;
            idle1 += got;
        } else {
            idle1 -= spent;
            idle0 += got;
        }
        emit NettedFill(filler, zeroForOne, spent, got);
    }

    function _cbZap(bytes memory params) internal returns (bytes memory) {
        (bool zeroForOne, uint256 amountIn, uint160 ref, uint16 slippageBps) =
            abi.decode(params, (bool, uint256, uint160, uint16));
        PoolKey memory venue = config.swapVenue(_key);
        (uint160 vs,,,) = poolManager.getSlot0(venue.toId());
        (uint256 spent, uint256 got) =
            _swap(venue, zeroForOne, amountIn, RebalanceMath.priceLimit(vs, zeroForOne, slippageBps));
        uint256 floorOut = RebalanceMath.minOut(zeroForOne, spent, ref, slippageBps);
        if (got < floorOut) revert SwapPriceTooLow(got, floorOut);
        return abi.encode(spent, got);
    }

    function _removeAllToIdle() internal {
        uint128 l = liquidity;
        if (l == 0) return;
        (uint256 p0, uint256 p1, uint256 f0, uint256 f1) =
            _modify(tickLower, tickUpper, -int256(uint256(l)), RemovalPurpose.INTERNAL);
        idle0 += p0 + f0;
        idle1 += p1 + f1;
        feesSince0 += f0;
        feesSince1 += f1;
        liquidity = 0;
    }

    function _collect(uint8 purpose) internal {
        (,, uint256 f0, uint256 f1) = _modify(tickLower, tickUpper, 0, purpose);
        idle0 += f0;
        idle1 += f1;
        feesSince0 += f0;
        feesSince1 += f1;
    }

    /// @dev Remove (or poke) liquidity; returns principal and fees received, both non-negative.
    function _modify(int24 lower, int24 upper, int256 delta, uint8 purpose)
        internal
        returns (uint256 p0, uint256 p1, uint256 f0, uint256 f1)
    {
        (BalanceDelta callerDelta, BalanceDelta fees) = poolManager.modifyLiquidity(
            _key, ModifyLiquidityParams(lower, upper, delta, bytes32(0)), abi.encode(purpose)
        );
        f0 = uint256(int256(fees.amount0()));
        f1 = uint256(int256(fees.amount1()));
        p0 = uint256(int256(callerDelta.amount0()) - int256(fees.amount0()));
        p1 = uint256(int256(callerDelta.amount1()) - int256(fees.amount1()));
    }

    /// @dev Add liquidity; returns the (negative) amounts owed.
    function _modifyRaw(int24 lower, int24 upper, int256 delta, uint8 purpose) internal returns (int256 d0, int256 d1) {
        (BalanceDelta callerDelta,) = poolManager.modifyLiquidity(
            _key, ModifyLiquidityParams(lower, upper, delta, bytes32(0)), abi.encode(purpose)
        );
        d0 = callerDelta.amount0();
        d1 = callerDelta.amount1();
    }

    function _swap(PoolKey memory k, bool zeroForOne, uint256 amountIn, uint160 limit)
        internal
        returns (uint256 spent, uint256 got)
    {
        BalanceDelta d = poolManager.swap(k, SwapParams(zeroForOne, -int256(amountIn), limit), "");
        if (zeroForOne) {
            spent = uint256(-int256(d.amount0()));
            got = uint256(int256(d.amount1()));
        } else {
            spent = uint256(-int256(d.amount1()));
            got = uint256(int256(d.amount0()));
        }
    }

    /// @dev Net all currency deltas with the PoolManager: pay what is owed, take what is due.
    function _settle() internal {
        _settleCurrency(_key.currency0);
        _settleCurrency(_key.currency1);
    }

    function _settleCurrency(Currency c) internal {
        int256 d = poolManager.currencyDelta(address(this), c);
        if (d < 0) {
            poolManager.sync(c);
            IERC20(Currency.unwrap(c)).safeTransfer(address(poolManager), uint256(-d));
            poolManager.settle();
        } else if (d > 0) {
            poolManager.take(c, address(this), uint256(d));
        }
    }

    function _isFlowsSelector(bytes4 s) internal pure returns (bool) {
        return s == QorvexVaultFlows.deposit.selector || s == QorvexVaultFlows.quoteDeposit.selector
            || s == QorvexVaultFlows.selfBook.selector
            || s == 0x0304a6d3 // requestWithdraw(uint256,uint8)
            || s == 0xa5b1c8ae; // requestWithdraw(uint256,uint8,address,uint8,uint256,uint256)
    }

    function _isExtensionSelector(bytes4 s) internal pure returns (bool) {
        return s == QorvexVaultExtension.executeIntent.selector || s == QorvexVaultExtension.checkpoint.selector
            || s == QorvexVaultExtension.executeIntentFromSelf.selector
            || s == QorvexVaultExtension.reportRejectedIntent.selector || s == QorvexVaultExtension.seedBond.selector
            || s == QorvexVaultExtension.settleFeesForMandateChange.selector
            || s == QorvexVaultExtension.executeIntentWithOptions.selector;
    }

    /// @dev Everything not implemented here (checkpoint, bond, sentinel actions) lives in the extension and
    /// runs in this vault's storage context.
    fallback() external {
        address ext = _isExtensionSelector(msg.sig) ? extension : _isFlowsSelector(msg.sig) ? flows : admin;
        assembly ("memory-safe") {
            calldatacopy(0, 0, calldatasize())
            let ok := delegatecall(gas(), ext, 0, calldatasize(), 0, 0)
            returndatacopy(0, 0, returndatasize())
            switch ok
            case 0 { revert(0, returndatasize()) }
            default { return(0, returndatasize()) }
        }
    }

    // ------------------------------------------------------------------ shared vault internals (moved from base)

    function _processQueue() internal returns (bool) {
        if (pendingSeniorShares == 0 && pendingJuniorShares == 0) return true;
        if (liquidity > 0) {
            Mandate memory m = registry.mandateOf(address(this));
            (bool ok,,) = guard.spotTwap(_key, config.exitPriceToleranceBps(), m.twapWindow);
            if (!ok) return false;
        }
        if (pendingSeniorShares != 0) {
            uint64 id = openSeniorBatch;
            openSeniorBatch = nextBatchId++;
            _processBatch(id, RemovalPurpose.SENIOR_EXIT);
            pendingSeniorShares = 0;
        }
        if (pendingJuniorShares != 0) {
            uint64 id = openJuniorBatch;
            openJuniorBatch = nextBatchId++;
            batches[openJuniorBatch].junior = true;
            _processBatch(id, RemovalPurpose.JUNIOR_EXIT);
            pendingJuniorShares = 0;
        }
        return true;
    }

    function _processBatch(uint64 id, uint8 purpose) internal {
        Batch storage b = batches[id];
        (uint256 out0, uint256 out1) = _redeem(b.shares, purpose, 0);
        b.amount0 = out0;
        b.amount1 = out1;
        b.processed = true;
        reserved0 += out0;
        reserved1 += out1;
        emit BatchProcessed(id, b.shares, out0, out1, b.junior);
    }

    /// @dev Burns `shares` held in escrow and returns their exact pro-rata slice of idle and liquidity.
    function _redeem(uint256 shares, uint8 purpose, uint8 zapMode) internal returns (uint256 out0, uint256 out1) {
        uint256 supply = totalSupply();
        bytes memory ret = poolManager.unlock(abi.encode(ACTION_REDEEM, abi.encode(shares, supply, purpose, zapMode)));
        (out0, out1) = abi.decode(ret, (uint256, uint256));
        basket0 -= FullMath.mulDiv(basket0, shares, supply);
        basket1 -= FullMath.mulDiv(basket1, shares, supply);
        _burn(address(this), shares);
    }

    function _rebalance(int24 lower, int24 upper, uint16 slippageBps, uint160 ref, uint16 maxSwapBps, uint16 minFeeOutBps)
        internal
        returns (RebalanceResult memory r)
    {
        int24 oldLower = tickLower;
        int24 oldUpper = tickUpper;
        uint128 oldL = liquidity;
        (r.valueBefore,) = valuesAt(ref);
        bytes memory ret = poolManager.unlock(
            abi.encode(ACTION_REBALANCE, abi.encode(lower, upper, slippageBps, ref, maxSwapBps, minFeeOutBps))
        );
        (r.swapIn, r.swapOut, r.zeroForOne) = abi.decode(ret, (uint256, uint256, bool));
        (r.valueAfter,) = valuesAt(ref);
        r.cost = r.valueBefore > r.valueAfter ? r.valueBefore - r.valueAfter : 0;
        r.movedBps = RebalanceMath.movedBps(oldLower, oldUpper, oldL, lower, upper, liquidity);
    }

    // ------------------------------------------------------------------ self-call entry points
    // The extension runs in this vault's context and reaches these through `address(this)` while the
    // transient lock is held; nobody else can call them.

    function selfRedeem(uint256 shares, uint8 purpose, uint8 zapMode) external returns (uint256, uint256) {
        _onlySelfLocked();
        return _redeem(shares, purpose, zapMode);
    }

    function selfProcessQueue() external returns (bool) {
        _onlySelfLocked();
        return _processQueue();
    }

    function selfRebalance(int24 lower, int24 upper, uint16 slippageBps, uint160 ref, uint16 maxSwapBps, uint16 minFeeOutBps)
        external
        returns (RebalanceResult memory)
    {
        _onlySelfLocked();
        return _rebalance(lower, upper, slippageBps, ref, maxSwapBps, minFeeOutBps);
    }

}
