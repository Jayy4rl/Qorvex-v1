// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Ownable2Step, Ownable} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {IPriceGuard, IQorvexHook} from "./interfaces/IQorvex.sol";

/// @notice Chainlink Data Streams VerifierProxy (llo-feeds v0.3.0), as deployed on Base.
interface IDataStreamsVerifierProxy {
    function verify(bytes calldata payload, bytes calldata parameterPayload)
        external
        payable
        returns (bytes memory verifierResponse);
    function s_feeManager() external view returns (address);
}

/// @notice Chainlink Data Streams FeeManager (llo-feeds v0.3.0).
interface IDataStreamsFeeManager {
    struct Asset {
        address assetAddress;
        uint256 amount;
    }

    function getFeeAndReward(address subscriber, bytes memory report, address quoteAddress)
        external
        returns (Asset memory fee, Asset memory reward, uint256 discount);
    function i_linkAddress() external view returns (address);
    function i_nativeAddress() external view returns (address);
    function i_rewardManager() external view returns (address);
}

/// @title PriceGuard
/// @notice Price consensus for every fund-moving action (PRD §5, §11 "Price manipulation").
///
/// An action proceeds only if three prices agree within the mandate's tolerance:
///   1. spot: the pool's current tick;
///   2. TWAP: the hook's own spaced time-weighted mean tick;
///   3. oracle: the latest Chainlink Data Streams report for the pair, verified on-chain by Chainlink's
///      VerifierProxy and pushed here by anyone (`submitReport`).
/// The reference price used for valuation is the TWAP, accepted only while it agrees with the oracle.
/// Ticks are compared directly: one tick is 1 bp of price (1.0001^tick), so tolerance in bps == ticks.
contract PriceGuard is IPriceGuard, Ownable2Step {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;
    using SafeERC20 for IERC20;

    struct FeedConfig {
        bytes32 feedId; // Data Streams feed (v3 report schema), e.g. ETH/USD
        uint8 decimals0; // token0 decimals
        uint8 decimals1; // token1 decimals
        bool invert; // true when the feed quotes token1 in token0
        uint32 maxStaleness; // seconds an observation stays usable
        bool enabled;
    }

    struct Observation {
        int192 price; // 18 decimals (Data Streams crypto v3 benchmark price)
        uint32 observedAt;
        uint32 expiresAt;
    }

    IPoolManager public immutable poolManager;
    IQorvexHook public immutable hook;
    IDataStreamsVerifierProxy public verifierProxy;

    mapping(PoolId => FeedConfig) public feedOf;
    mapping(bytes32 feedId => Observation) public latest;

    event FeedConfigured(PoolId indexed poolId, bytes32 indexed feedId, FeedConfig config);
    event VerifierProxySet(address proxy);
    event ReportAccepted(bytes32 indexed feedId, int192 price, uint32 observedAt, address submitter);

    error UnsupportedReportVersion(uint16 version);
    error NonPositivePrice();
    error StaleReport();

    constructor(address governance, IPoolManager _poolManager, IQorvexHook _hook, IDataStreamsVerifierProxy proxy)
        Ownable(governance)
    {
        poolManager = _poolManager;
        hook = _hook;
        verifierProxy = proxy;
        emit VerifierProxySet(address(proxy));
    }

    // ------------------------------------------------------------------ governance (allowed integrations)

    function setFeed(PoolKey calldata key, FeedConfig calldata cfg) external onlyOwner {
        PoolId id = key.toId();
        feedOf[id] = cfg;
        emit FeedConfigured(id, cfg.feedId, cfg);
    }

    function setVerifierProxy(IDataStreamsVerifierProxy proxy) external onlyOwner {
        verifierProxy = proxy;
        emit VerifierProxySet(address(proxy));
    }

    // ------------------------------------------------------------------ reports

    /// @notice Verify a signed Data Streams report with Chainlink's VerifierProxy and store its price.
    /// @dev Anyone may submit. Verification fees (if the proxy has a FeeManager) are paid by the submitter:
    /// in native via msg.value, otherwise in LINK pulled from the submitter.
    /// @param signedReport The full report payload returned by the Data Streams API (`fullReport`).
    function submitReport(bytes calldata signedReport) external payable returns (bytes32 feedId, int192 price) {
        bytes memory parameterPayload;
        address fm = verifierProxy.s_feeManager();
        if (fm != address(0)) {
            (, bytes memory reportData,,,) = abi.decode(signedReport, (bytes32[3], bytes, bytes32[], bytes32[], bytes32));
            IDataStreamsFeeManager feeManager = IDataStreamsFeeManager(fm);
            if (msg.value > 0) {
                parameterPayload = abi.encode(feeManager.i_nativeAddress());
            } else {
                address link = feeManager.i_linkAddress();
                (IDataStreamsFeeManager.Asset memory fee,,) = feeManager.getFeeAndReward(address(this), reportData, link);
                if (fee.amount > 0) {
                    IERC20(link).safeTransferFrom(msg.sender, address(this), fee.amount);
                    IERC20(link).forceApprove(feeManager.i_rewardManager(), fee.amount);
                }
                parameterPayload = abi.encode(link);
            }
        }
        bytes memory verified = verifierProxy.verify{value: msg.value}(signedReport, parameterPayload);
        return _store(verified);
    }

    function _store(bytes memory reportData) internal returns (bytes32 feedId, int192 price) {
        feedId = bytes32(reportData);
        uint16 version = uint16(uint256(feedId) >> 240);
        if (version != 3) revert UnsupportedReportVersion(version);
        // v3 schema: feedId, validFromTimestamp, observationsTimestamp, nativeFee, linkFee, expiresAt,
        // benchmarkPrice, bid, ask
        (, , uint32 observedAt, , , uint32 expiresAt, int192 benchmark, , ) = abi.decode(
            reportData, (bytes32, uint32, uint32, uint192, uint192, uint32, int192, int192, int192)
        );
        if (benchmark <= 0) revert NonPositivePrice();
        Observation storage o = latest[feedId];
        if (observedAt <= o.observedAt) revert StaleReport();
        latest[feedId] = Observation(benchmark, observedAt, expiresAt);
        emit ReportAccepted(feedId, benchmark, observedAt, msg.sender);
        return (feedId, benchmark);
    }

    // ------------------------------------------------------------------ prices

    /// @notice The oracle's price for `poolId` as a pool sqrt price, if fresh.
    function oracleSqrtPrice(PoolId poolId) public view returns (bool ok, uint160 sqrtPriceX96) {
        FeedConfig memory cfg = feedOf[poolId];
        if (!cfg.enabled) return (false, 0);
        Observation memory o = latest[cfg.feedId];
        if (o.observedAt == 0 || block.timestamp > uint256(o.observedAt) + cfg.maxStaleness) return (false, 0);
        return (true, toSqrtPriceX96(o.price, cfg));
    }

    /// @notice Convert an 18-decimal feed price (token0 in token1 units, or the inverse) to sqrtPriceX96.
    function toSqrtPriceX96(int192 price, FeedConfig memory cfg) public pure returns (uint160) {
        uint256 p = uint256(int256(price));
        // raw price of token0 in token1 = p * 10^dec1 / (1e18 * 10^dec0); as Q192 fixed point.
        uint256 num = 10 ** uint256(cfg.decimals1);
        uint256 den = 10 ** (18 + uint256(cfg.decimals0));
        uint256 priceX192;
        if (cfg.invert) {
            // feed quotes token1 in token0: raw = 1e18 * 10^dec1 / (p * 10^dec0)
            priceX192 = FullMath.mulDiv(1e18 * num, 1 << 192, p * (10 ** uint256(cfg.decimals0)));
        } else {
            priceX192 = FullMath.mulDiv(p * num, 1 << 192, den);
        }
        uint256 s = Math.sqrt(priceX192);
        if (s < TickMath.MIN_SQRT_PRICE) s = TickMath.MIN_SQRT_PRICE;
        if (s >= TickMath.MAX_SQRT_PRICE) s = TickMath.MAX_SQRT_PRICE - 1;
        return uint160(s);
    }

    /// @inheritdoc IPriceGuard
    function consensus(PoolKey calldata key, uint16 toleranceBps, uint32 twapWindow)
        public
        view
        returns (Consensus memory c)
    {
        PoolId id = key.toId();
        (, c.spotTick,,) = poolManager.getSlot0(id);

        (bool oracleOk, uint160 oracleSqrt) = oracleSqrtPrice(id);
        if (!oracleOk) {
            c.reason = feedOf[id].enabled ? 2 : 1;
            return c;
        }
        c.oracleTick = TickMath.getTickAtSqrtPrice(oracleSqrt);
        if (_diff(c.spotTick, c.oracleTick) > toleranceBps) {
            c.reason = 5;
            return c;
        }

        (bool twapOk, int24 twapTick) = hook.observe(id, twapWindow);
        if (twapOk) {
            c.twapTick = twapTick;
            if (_diff(c.spotTick, twapTick) > toleranceBps) {
                c.reason = 4;
                return c;
            }
            if (_diff(twapTick, c.oracleTick) > toleranceBps) {
                c.reason = 6;
                return c;
            }
            c.refTick = twapTick;
        } else {
            // Warm-up: the pool is younger than the TWAP window. Spot must still match the verified
            // oracle, and the oracle is the reference until the TWAP covers a full window.
            uint32 createdAt = hook.poolCreatedAt(id);
            if (createdAt == 0 || block.timestamp >= uint256(createdAt) + twapWindow) {
                c.reason = 3;
                return c;
            }
            c.twapTick = c.oracleTick;
            c.refTick = c.oracleTick;
        }
        c.ok = true;
        c.refSqrtPriceX96 = TickMath.getSqrtPriceAtTick(c.refTick);
    }

    /// @inheritdoc IPriceGuard
    /// @dev Oracle-free check used by withdrawals and the safety paths: invariant 8 says withdrawals never
    /// depend on oracle availability.
    function spotTwap(PoolKey calldata key, uint16 toleranceBps, uint32 twapWindow)
        external
        view
        returns (bool ok, int24 refTick, uint160 refSqrtPriceX96)
    {
        PoolId id = key.toId();
        (uint160 spotSqrt, int24 spot,,) = poolManager.getSlot0(id);
        (bool twapOk, int24 twapTick) = hook.observe(id, twapWindow);
        if (!twapOk) {
            uint32 createdAt = hook.poolCreatedAt(id);
            // Young pool: no history to compare against yet; spot is the only price.
            if (createdAt != 0 && block.timestamp < uint256(createdAt) + twapWindow) return (true, spot, spotSqrt);
            return (false, spot, spotSqrt);
        }
        if (_diff(spot, twapTick) > toleranceBps) return (false, twapTick, TickMath.getSqrtPriceAtTick(twapTick));
        return (true, twapTick, TickMath.getSqrtPriceAtTick(twapTick));
    }

    function _diff(int24 a, int24 b) internal pure returns (uint256) {
        return a > b ? uint256(int256(a) - int256(b)) : uint256(int256(b) - int256(a));
    }
}
