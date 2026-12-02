// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";

import {IShareClassModule, IPriceGuard, IQorvexRegistry} from "../interfaces/IQorvex.sol";
import {Mandate} from "../libraries/Types.sol";
import {Valuation} from "../libraries/Valuation.sol";
import {ClassToken, IClassTokenGate} from "./ClassToken.sol";
import {ProtocolConfig} from "../governance/ProtocolConfig.sol";

/// @notice Panoptic v1 PanopticPool (github.com/panoptic-labs/panoptic-v1-core). TokenId is a uint256.
interface IPanopticPool {
    function mintOptions(
        uint256[] calldata positionIdList,
        uint128 positionSize,
        uint64 effectiveLiquidityLimitX32,
        int24 tickLimitLow,
        int24 tickLimitHigh
    ) external;
    function burnOptions(uint256 tokenId, uint256[] calldata newPositionIdList, int24 tickLimitLow, int24 tickLimitHigh)
        external;
    function univ3pool() external view returns (address);
    function collateralToken0() external view returns (ICollateralTracker);
    function collateralToken1() external view returns (ICollateralTracker);
}

/// @notice Panoptic CollateralTracker (ERC-4626).
interface ICollateralTracker {
    function deposit(uint256 assets, address receiver) external returns (uint256);
    function redeem(uint256 shares, address receiver, address owner) external returns (uint256);
    function convertToAssets(uint256 shares) external view returns (uint256);
    function balanceOf(address) external view returns (uint256);
}

interface ISFPM {
    function getPoolId(address univ3pool) external view returns (uint64);
}

interface IV3PoolMeta {
    function token0() external view returns (address);
    function token1() external view returns (address);
    function tickSpacing() external view returns (int24);
}

/// @notice Panoptic TokenId encoding (types/TokenId.sol): 64-bit pool id, then 48 bits per leg:
/// asset(1) | optionRatio(7) | isLong(1) | tokenType(1) | riskPartner(2) | strike(24) | width(12).
library PanopticTokenId {
    function shortCall(uint64 poolId, int24 strike, int24 width) internal pure returns (uint256 id) {
        id = uint256(poolId);
        id |= uint256(0) << 64; // asset: token0
        id |= uint256(1) << 65; // optionRatio 1
        id |= uint256(0) << 72; // isLong: short
        id |= uint256(0) << 73; // tokenType: token0 (call)
        id |= uint256(0) << 74; // riskPartner: itself
        id |= (uint256(int256(strike)) & 0xFFFFFF) << 76;
        id |= (uint256(uint24(width)) % 4096) << 100;
    }

    function ticks(int24 strike, int24 width, int24 spacing) internal pure returns (int24 lo, int24 hi) {
        int24 down = (width * spacing) / 2;
        int24 up = int24((uint24(width) * uint24(spacing) + 1) / 2);
        return (strike - down, strike + up);
    }
}

interface IHedgeVault {
    function poolKey() external view returns (PoolKey memory);
    function totalsAt(uint160 sqrtPriceX96) external view returns (uint256, uint256);
    function totalSupply() external view returns (uint256);
    function requestWithdraw(uint256, uint8, address, uint8, uint256, uint256) external returns (uint256);
}

/// @title HedgeModule
/// @notice The hedged share class (PRD §4, release 3): Standard vault shares delta-hedged with Panoptic
/// perpetual options. The vault's LP position is long the pair's base token (token0 when it is WETH); the
/// module neutralises that delta by selling deep in-the-money calls on the pair's Panoptic pool (a short call
/// whose range sits below spot owes a fixed amount of token0), margined in both of Panoptic's CollateralTrackers.
///
/// Delta accounting: minting the short ITM with Panoptic's swap credits its intrinsic value to the seller in the
/// token0 tracker (`f · size`, f = intrinsic fraction of the range), and the position owes `size` token0 back.
/// The class's token0 exposure is therefore shares0 + margin0 (credit included) and the short offsets it when
/// size = (shares0 + margin0 ex-credit) / (1 - f).
///
/// `rehedge()` is permissionless (keeper / Reactive): it funds margin from the class's own shares, then resizes
/// the short so its token0 obligation matches the class's token0 exposure, rolling the strike down when spot
/// approaches the range. If Panoptic is unavailable the class simply stays unhedged (PRD §9 fallback) and
/// `hedgeActive` reports it.
contract HedgeModule is IShareClassModule {
    using SafeERC20 for IERC20;

    uint8 public constant HEDGED = 4;
    uint256 internal constant BPS = 10_000;
    int24 internal constant HEDGE_WIDTH = 2;

    address public immutable vault;
    IPriceGuard public immutable guard;
    IQorvexRegistry public immutable registry;
    ProtocolConfig public immutable config;
    IPanopticPool public immutable panoptic;
    ICollateralTracker public immutable margin; // token1 tracker
    ICollateralTracker public immutable margin0; // token0 tracker (ITM credit + token0 margin)
    IERC20 public immutable token0;
    IERC20 public immutable token1;
    uint64 public immutable panopticPoolId;
    int24 public immutable panopticSpacing;
    ClassToken public immutable classToken;

    uint16 public immutable marginBps; // margin kept in Panoptic as a share of class value
    uint16 public immutable rehedgeBps; // resize when |hedge - target| exceeds this share of target
    int24 public immutable itmTicks; // distance of the short call's range below spot

    uint256 public poolShares; // Standard shares held for the class
    uint256 public hedgeId;
    int24 public hedgeStrike;
    uint128 public hedgeSize; // token0 units owed by the short
    bool public hedgeActive;
    /// @notice Tracker shares owed to holders who left while the hedge could not be closed (claim with claimMargin).
    mapping(address => uint256) public marginClaim0;
    mapping(address => uint256) public marginClaim1;

    event Rehedged(uint128 size, int24 strike, uint256 marginAssets, uint256 targetExposure0);
    event HedgeUnavailable(bytes reason);
    event ClassMinted(address indexed receiver, uint256 shares, uint256 tokens);
    event ClassBurned(address indexed owner, uint256 tokens, uint256 shares, uint256 marginPaid0, uint256 marginPaid1);
    event MarginClaimRecorded(address indexed owner, uint256 shares0, uint256 shares1);

    error OnlyVault();
    error PairMismatch();
    error HedgeStillOpen();

    constructor(
        address _vault,
        IPriceGuard _guard,
        IQorvexRegistry _registry,
        ProtocolConfig _config,
        IPanopticPool _panoptic,
        ISFPM _sfpm,
        uint16 _marginBps,
        uint16 _rehedgeBps,
        int24 _itmTicks
    ) {
        vault = _vault;
        guard = _guard;
        registry = _registry;
        config = _config;
        panoptic = _panoptic;
        PoolKey memory k = IHedgeVault(_vault).poolKey();
        token0 = IERC20(Currency.unwrap(k.currency0));
        token1 = IERC20(Currency.unwrap(k.currency1));
        IV3PoolMeta v3 = IV3PoolMeta(_panoptic.univ3pool());
        if (v3.token0() != address(token0) || v3.token1() != address(token1)) revert PairMismatch();
        margin = _panoptic.collateralToken1();
        margin0 = _panoptic.collateralToken0();
        panopticPoolId = _sfpm.getPoolId(address(v3));
        panopticSpacing = v3.tickSpacing();
        marginBps = _marginBps;
        rehedgeBps = _rehedgeBps;
        itmTicks = _itmTicks;
        classToken = new ClassToken("Qorvex Hedged", "qHDG", address(this), IClassTokenGate(address(0)));
        token1.forceApprove(address(margin), type(uint256).max);
        token0.forceApprove(address(margin0), type(uint256).max);
    }

    // ------------------------------------------------------------------ valuation

    function _ref() internal view returns (uint160 ref, int24 tick) {
        PoolKey memory k = IHedgeVault(vault).poolKey();
        Mandate memory m = registry.mandateOf(vault);
        IPriceGuard.Consensus memory c = guard.consensus(k, m.priceToleranceBps, m.twapWindow);
        if (c.ok) return (c.refSqrtPriceX96, c.refTick);
        (, tick, ref) = guard.spotTwap(k, config.exitPriceToleranceBps(), m.twapWindow);
    }

    /// @notice Value of one Standard share in token1 units (1e18 shares) at the reference price.
    function shareValue(uint160 ref) public view returns (uint256) {
        uint256 supply = IHedgeVault(vault).totalSupply();
        if (supply == 0) return 0;
        (uint256 t0, uint256 t1) = IHedgeVault(vault).totalsAt(ref);
        return FullMath.mulDiv(Valuation.value(t0, t1, ref), 1e18, supply);
    }

    /// @notice Intrinsic value of the short call: chunk value now minus the token0 owed, both at `tick`.
    function hedgeValue(int24 tick, uint160 ref) public view returns (int256) {
        if (!hedgeActive) return 0;
        (int24 lo, int24 hi) = PanopticTokenId.ticks(hedgeStrike, HEDGE_WIDTH, panopticSpacing);
        uint160 sa = TickMath.getSqrtPriceAtTick(lo);
        uint160 sb = TickMath.getSqrtPriceAtTick(hi);
        uint128 l = LiquidityAmounts.getLiquidityForAmount0(sa, sb, hedgeSize);
        (uint256 x, uint256 y) = Valuation.amountsForLiquidity(TickMath.getSqrtPriceAtTick(tick), sa, sb, l);
        uint256 owed0 = SqrtPriceMath.getAmount0Delta(sa, sb, l, true);
        return int256(Valuation.value(x, y, ref)) - int256(Valuation.token0InToken1(owed0, ref));
    }

    /// @notice Margin in both trackers, valued in token1 at the reference price.
    function marginAssets() public view returns (uint256) {
        (uint160 ref,) = _ref();
        return margin.convertToAssets(margin.balanceOf(address(this)))
            + Valuation.token0InToken1(margin0.convertToAssets(margin0.balanceOf(address(this))), ref);
    }

    /// @notice Class NAV in token1 units: shares + margin + hedge P&L.
    function classValue() public view returns (uint256) {
        (uint160 ref, int24 tick) = _ref();
        int256 v = int256(FullMath.mulDiv(poolShares, shareValue(ref), 1e18) + marginAssets()) + hedgeValue(tick, ref);
        return v > 0 ? uint256(v) : 0;
    }

    /// @notice Long token0 exposure of the class (shares + token0 margin incl. the ITM credit): what the hedge offsets.
    function exposure0() public view returns (uint256) {
        (uint160 ref,) = _ref();
        return _shares0(ref) + margin0.convertToAssets(margin0.balanceOf(address(this)));
    }

    /// @notice Net token0 delta of the class: exposure minus the short's token0 obligation.
    function netDelta0() external view returns (int256) {
        return int256(exposure0()) - int256(uint256(hedgeActive ? hedgeSize : 0));
    }

    function _shares0(uint160 ref) internal view returns (uint256) {
        uint256 supply = IHedgeVault(vault).totalSupply();
        if (supply == 0) return 0;
        (uint256 t0,) = IHedgeVault(vault).totalsAt(ref);
        return FullMath.mulDiv(t0, poolShares, supply);
    }

    /// @dev Intrinsic fraction f (1e18) of a short call at `strike`, valued at `sqrtP`: 1 - range token1 / (size · price).
    function _itmFraction(int24 strike, uint160 sqrtP) internal view returns (uint256) {
        (int24 lo, int24 hi) = PanopticTokenId.ticks(strike, HEDGE_WIDTH, panopticSpacing);
        uint160 sa = TickMath.getSqrtPriceAtTick(lo);
        uint160 sb = TickMath.getSqrtPriceAtTick(hi);
        uint256 unit = 1e18;
        uint128 l = LiquidityAmounts.getLiquidityForAmount0(sa, sb, unit);
        uint256 y = SqrtPriceMath.getAmount1Delta(sa, sb, l, false);
        uint256 v = Valuation.token0InToken1(unit, sqrtP);
        return v <= y ? 0 : FullMath.mulDiv(v - y, 1e18, v);
    }

    // ------------------------------------------------------------------ vault callbacks

    function onClassDeposit(uint8, address receiver, uint256 shares, address) external {
        if (msg.sender != vault) revert OnlyVault();
        (uint160 ref,) = _ref();
        uint256 supply = classToken.totalSupply();
        uint256 nav = classValue();
        uint256 depositValue = FullMath.mulDiv(shares, shareValue(ref), 1e18);
        uint256 tokens = supply == 0 || nav == 0 ? shares : FullMath.mulDiv(depositValue, supply, nav);
        poolShares += shares;
        classToken.mint(receiver, tokens);
        emit ClassMinted(receiver, shares, tokens);
    }

    /// @dev Redemptions close the hedge (freeing margin), pay the holder's slice of margin in token1 directly and
    /// escrow their slice of Standard shares for the vault exit. The keeper re-opens the hedge for the rest.
    function onClassWithdraw(uint8, address owner_, uint256 tokens) external returns (uint256 shares) {
        if (msg.sender != vault) revert OnlyVault();
        uint256 supply = classToken.totalSupply();
        _closeHedge();
        shares = FullMath.mulDiv(tokens, poolShares, supply);
        uint256 m0 = FullMath.mulDiv(tokens, margin0.balanceOf(address(this)) - _claimed0, supply);
        uint256 m1 = FullMath.mulDiv(tokens, margin.balanceOf(address(this)) - _claimed1, supply);
        classToken.burn(owner_, tokens);
        poolShares -= shares;
        IERC20(vault).safeTransfer(vault, shares);
        (uint256 paid0, uint256 paid1) = (0, 0);
        if (hedgeActive) {
            // Panoptic locks margin while a position is open: the exit still completes; the margin slice is
            // recorded and paid by claimMargin once the hedge closes.
            marginClaim0[owner_] += m0;
            marginClaim1[owner_] += m1;
            _claimed0 += m0;
            _claimed1 += m1;
            emit MarginClaimRecorded(owner_, m0, m1);
        } else {
            if (m0 > 0) paid0 = margin0.redeem(m0, owner_, address(this));
            if (m1 > 0) paid1 = margin.redeem(m1, owner_, address(this));
        }
        emit ClassBurned(owner_, tokens, shares, paid0, paid1);
    }

    uint256 internal _claimed0;
    uint256 internal _claimed1;

    /// @notice Pay a recorded margin claim (closes the hedge first if needed; the next rehedge reopens it).
    function claimMargin(address owner_) external returns (uint256 paid0, uint256 paid1) {
        _closeHedge();
        if (hedgeActive) revert HedgeStillOpen();
        uint256 c0 = marginClaim0[owner_];
        uint256 c1 = marginClaim1[owner_];
        marginClaim0[owner_] = 0;
        marginClaim1[owner_] = 0;
        _claimed0 -= c0;
        _claimed1 -= c1;
        if (c0 > 0) paid0 = margin0.redeem(c0, owner_, address(this));
        if (c1 > 0) paid1 = margin.redeem(c1, owner_, address(this));
    }

    // ------------------------------------------------------------------ hedging

    /// @notice Fund margin and resize the hedge to the class's current token0 exposure. Permissionless.
    function rehedge() external {
        (uint160 ref, int24 tick) = _ref();
        uint256 nav = classValue();
        // 1) margin: top up from the class's own shares (instant exit zapped to token1)
        uint256 wantMargin = FullMath.mulDiv(nav, marginBps, BPS);
        uint256 have = marginAssets();
        if (have < wantMargin && poolShares > 0) {
            uint256 sv = shareValue(ref);
            uint256 sharesToSell = sv == 0 ? 0 : FullMath.mulDiv(wantMargin - have, 1e18, sv);
            if (sharesToSell > poolShares) sharesToSell = poolShares;
            if (sharesToSell > 0) {
                poolShares -= sharesToSell;
                uint256 b0 = token0.balanceOf(address(this));
                uint256 b1 = token1.balanceOf(address(this));
                // pro-rata exit (no zap): token0 margins the call's settlement, token1 its value
                IHedgeVault(vault).requestWithdraw(sharesToSell, 0, address(this), 0, 0, 0);
                uint256 got0 = token0.balanceOf(address(this)) - b0;
                uint256 got1 = token1.balanceOf(address(this)) - b1;
                if (got0 > 0) margin0.deposit(got0, address(this));
                if (got1 > 0) margin.deposit(got1, address(this));
            }
        }
        // target: short size whose obligation offsets shares0 + margin0 once its own ITM credit is booked
        int24 strikeTarget = _strike(tick);
        uint256 f = _itmFraction(strikeTarget, ref);
        uint256 credit = hedgeActive ? FullMath.mulDiv(hedgeSize, _itmFraction(hedgeStrike, ref), 1e18) : 0;
        uint256 base = exposure0();
        base = base > credit ? base - credit : 0;
        uint256 target = f >= 1e18 ? 0 : FullMath.mulDiv(base, 1e18, 1e18 - f);
        // 2) resize / roll the short call when off target or when spot nears its range
        bool drift = hedgeSize == 0 ? target > 0 : _absDiff(hedgeSize, target) * BPS > uint256(rehedgeBps) * target;
        bool roll;
        if (hedgeActive) {
            (, int24 hi) = PanopticTokenId.ticks(hedgeStrike, HEDGE_WIDTH, panopticSpacing);
            roll = tick < hi + itmTicks / 4 || tick > hi + 2 * itmTicks;
        }
        if (!drift && !roll) return;
        _closeHedge();
        if (target == 0) return;
        uint256 id = PanopticTokenId.shortCall(panopticPoolId, strikeTarget, HEDGE_WIDTH);
        uint256[] memory list = new uint256[](1);
        list[0] = id;
        // tickLimitLow > tickLimitHigh asks Panoptic to swap the in-the-money amounts at mint.
        try panoptic.mintOptions(list, uint128(target), 0, TickMath.MAX_TICK, TickMath.MIN_TICK) {
            hedgeId = id;
            hedgeStrike = strikeTarget;
            hedgeSize = uint128(target);
            hedgeActive = true;
            emit Rehedged(uint128(target), strikeTarget, marginAssets(), target);
        } catch (bytes memory reason) {
            emit HedgeUnavailable(reason);
        }
    }


    function _closeHedge() internal {
        if (!hedgeActive) return;
        hedgeActive = false;
        hedgeSize = 0;
        try panoptic.burnOptions(hedgeId, new uint256[](0), TickMath.MAX_TICK, TickMath.MIN_TICK) {}
        catch (bytes memory reason) {
            emit HedgeUnavailable(reason);
        }
    }

    /// @dev Strike `itmTicks` below spot, aligned to the Panoptic pool's spacing (range [strike-w, strike+w]).
    function _strike(int24 tick) internal view returns (int24) {
        int24 s = tick - itmTicks;
        s = s / panopticSpacing * panopticSpacing;
        return s;
    }

    function _absDiff(uint256 a, uint256 b) internal pure returns (uint256) {
        return a > b ? a - b : b - a;
    }
}
