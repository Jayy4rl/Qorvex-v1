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
import {AlphaLedger} from "../libraries/AlphaLedger.sol";
import {IntentVerifier} from "../IntentVerifier.sol";
import {ProtocolConfig} from "../governance/ProtocolConfig.sol";
import {CapacityLib} from "../libraries/CapacityLib.sol";
import {QorvexVaultBase} from "./QorvexVaultBase.sol";

interface IVaultSelf {
    function selfRedeem(uint256 shares, uint8 purpose, uint8 zapMode) external returns (uint256, uint256);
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

/// @title QorvexVaultFlows
/// @notice Deposits (PRD §7.2) and withdrawal requests (PRD §7.5) of a Qorvex vault, including release-3 share
/// class routing. Never called directly: QorvexVault delegatecalls here, so all state is the vault's.
contract QorvexVaultFlows is QorvexVaultBase {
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
        if (shareClass == ShareClass.STANDARD) {
            _book(shares, amount0, amount1, amount0, amount1, ref, receiver, msg.sender);
        } else {
            // Release 3 share classes: Standard shares go to the class module, which issues the class token.
            address module = registry.classModuleOf(address(this), shareClass);
            _book(shares, amount0, amount1, amount0, amount1, ref, module, msg.sender);
            IShareClassModule(module).onClassDeposit(shareClass, receiver, shares, msg.sender);
            emit ClassDeposit(shareClass, module, receiver, shares);
        }
    }

    function _quoteDeposit(uint256 amount0Max, uint256 amount1Max, uint256 minShares, uint8 shareClass)
        internal
        view
        returns (uint256 shares, uint256 amount0, uint256 amount1, uint160 ref)
    {
        if (shareClass != ShareClass.STANDARD && registry.classModuleOf(address(this), shareClass) == address(0)) {
            revert UnsupportedShareClass();
        }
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

    // ------------------------------------------------------------------ withdrawals (PRD §7.5)

    /// @notice Withdraw `shares` in kind. Instant when idle covers it (no liquidity) or when the pool
    /// price is sane; otherwise queued ahead of curator capital. Never reads the oracle.
    /// @return requestId 0 when paid instantly, otherwise the queue request id (see `claim`).
    function requestWithdraw(uint256 shares, uint8 shareClass) external nonReentrant returns (uint256 requestId) {
        return _requestWithdraw(shares, shareClass, msg.sender, 0, 0, 0);
    }

    /// @notice Extended withdrawal: choose the receiver, minimum amounts and an optional zap to one token
    /// (zapMode 1 = all token0, 2 = all token1). Zaps are only available on the instant path.
    function requestWithdraw(
        uint256 shares,
        uint8 shareClass,
        address receiver,
        uint8 zapMode,
        uint256 minAmount0,
        uint256 minAmount1
    ) external nonReentrant returns (uint256 requestId) {
        if (zapMode > 2) revert ZeroAmount();
        requestId = _requestWithdraw(shares, shareClass, receiver, zapMode, minAmount0, minAmount1);
    }

    function _requestWithdraw(
        uint256 shares,
        uint8 shareClass,
        address receiver,
        uint8 zapMode,
        uint256 min0,
        uint256 min1
    ) internal returns (uint256 requestId) {
        if (shares == 0) revert ZeroAmount();
        if (shareClass == ShareClass.STANDARD) {
            _transfer(msg.sender, address(this), shares); // escrow
        } else {
            // Release 3 classes: the module burns the caller's class tokens and escrows the backing shares here.
            address module = registry.classModuleOf(address(this), shareClass);
            if (module == address(0)) revert UnsupportedShareClass();
            uint256 before = balanceOf(address(this));
            shares = IShareClassModule(module).onClassWithdraw(shareClass, msg.sender, shares);
            if (balanceOf(address(this)) - before != shares || shares == 0) revert ZeroAmount();
        }
        bool junior = msg.sender == registry.curatorOf(address(this));

        if (_canExitNow(junior)) {
            (uint256 out0, uint256 out1) =
                IVaultSelf(address(this)).selfRedeem(shares, junior ? RemovalPurpose.JUNIOR_EXIT : RemovalPurpose.SENIOR_EXIT, zapMode);
            if (out0 < min0 || out1 < min1) revert SlippageExceeded();
            if (out0 > 0) token0.safeTransfer(receiver, out0);
            if (out1 > 0) token1.safeTransfer(receiver, out1);
            emit WithdrawInstant(msg.sender, receiver, shares, out0, out1, junior);
            return 0;
        }
        if (zapMode != 0) revert QueuedExitsPayInKind();
        uint64 batchId = junior ? openJuniorBatch : openSeniorBatch;
        requestId = nextRequestId++;
        requests[requestId] = Request(msg.sender, receiver, uint128(shares), batchId, false);
        batches[batchId].shares += uint128(shares);
        if (junior) pendingJuniorShares += shares;
        else pendingSeniorShares += shares;
        emit WithdrawQueued(requestId, msg.sender, shares, batchId, junior);
    }

    function _canExitNow(bool junior) internal view returns (bool) {
        if (junior && pendingSeniorShares != 0) return false;
        if (liquidity == 0) return true; // idle covers it: no removal, no price exposure
        Mandate memory m = registry.mandateOf(address(this));
        (bool ok,,) = guard.spotTwap(_key, config.exitPriceToleranceBps(), m.twapWindow);
        return ok;
    }
}
