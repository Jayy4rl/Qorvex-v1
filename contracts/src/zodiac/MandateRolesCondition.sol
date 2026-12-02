// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";

/// @notice Zodiac Roles v2.1 custom condition interface (zodiac-modifier-roles-v2, adapters/Types.sol).
/// `operation` is Safe's Enum.Operation (uint8 on the wire).
interface ICustomCondition {
    function check(
        address to,
        uint256 value,
        bytes calldata data,
        uint8 operation,
        uint256 location,
        uint256 size,
        bytes12 extra
    ) external view returns (bool success, bytes32 reason);
}

interface IV3FactoryLike {
    function getPool(address, address, uint24) external view returns (address);
}

interface IV3PoolLike {
    function slot0() external view returns (uint160, int24, uint16, uint16, uint16, uint8, bool);
    function liquidity() external view returns (uint128);
    function observe(uint32[] calldata) external view returns (int56[] memory, uint160[] memory);
}

interface INPMLike {
    function positions(uint256)
        external
        view
        returns (uint96, address, address, address, uint24, int24, int24, uint128, uint256, uint256, uint128, uint128);
}

/// @title MandateRolesCondition
/// @notice The parts of a Qorvex mandate that Zodiac Roles' built-in operators cannot express (they compare one
/// parameter to a constant), evaluated as a Roles custom condition. Used by the SDK's mandate → Roles compiler so
/// the same rulebook that the hook enforces on a Qorvex vault also bounds a curator's Safe-held Uniswap v3
/// positions (PRD §4 "Mandate", release 4).
///
/// `extra` (12 bytes, set per condition node by the compiler) selects the rule and carries its parameters:
///   MINT_RANGE / INCREASE_RANGE: mode | minWidth u24 | maxWidth u24 | maxCenterOffsetBps u16 | twapWindow u16 (s)
///   DECREASE_CAP:                mode | maxMoveBps u16
///   SWAP:                        mode | maxSwapBpsOfDepth u16 | priceToleranceBps u16 | twapWindow u16 (s)
/// The reference price is the v3 pool's own TWAP over `twapWindow` (the hook's spaced TWAP and Chainlink are
/// Qorvex-pool specific); a call is rejected if the pool lacks the observation history.
contract MandateRolesCondition is ICustomCondition {
    uint8 public constant MINT_RANGE = 1;
    uint8 public constant INCREASE_RANGE = 2;
    uint8 public constant DECREASE_CAP = 3;
    uint8 public constant SWAP = 4;

    bytes4 internal constant MINT = 0x88316456; // NonfungiblePositionManager.mint(MintParams)
    bytes4 internal constant INCREASE = 0x219f5d17; // increaseLiquidity(IncreaseLiquidityParams)
    bytes4 internal constant DECREASE = 0x0c49ccbe; // decreaseLiquidity(DecreaseLiquidityParams)
    bytes4 internal constant EXACT_INPUT_SINGLE = 0x04e45aaf; // SwapRouter02.exactInputSingle(params)

    uint256 internal constant BPS = 10_000;
    uint256 internal constant Q96 = 1 << 96;

    IV3FactoryLike public immutable factory;
    INPMLike public immutable positionManager;

    struct MintParams {
        address token0;
        address token1;
        uint24 fee;
        int24 tickLower;
        int24 tickUpper;
        uint256 amount0Desired;
        uint256 amount1Desired;
        uint256 amount0Min;
        uint256 amount1Min;
        address recipient;
        uint256 deadline;
    }

    struct ModifyParams {
        uint256 tokenId;
        uint256 a;
        uint256 b;
        uint256 c;
        uint256 d;
    }

    struct SwapParams {
        address tokenIn;
        address tokenOut;
        uint24 fee;
        address recipient;
        uint256 amountIn;
        uint256 amountOutMinimum;
        uint160 sqrtPriceLimitX96;
    }

    constructor(IV3FactoryLike _factory, INPMLike _positionManager) {
        factory = _factory;
        positionManager = _positionManager;
    }

    function check(address, uint256, bytes calldata data, uint8, uint256, uint256, bytes12 extra)
        external
        view
        returns (bool, bytes32)
    {
        if (data.length < 4) return (false, "short calldata");
        uint8 mode = uint8(extra[0]);
        bytes4 sel = bytes4(data[:4]);
        if (mode == MINT_RANGE && sel == MINT) {
            MintParams memory p = abi.decode(data[4:], (MintParams));
            return _range(factory.getPool(p.token0, p.token1, p.fee), p.tickLower, p.tickUpper, extra);
        }
        if (mode == INCREASE_RANGE && sel == INCREASE) {
            ModifyParams memory p = abi.decode(data[4:], (ModifyParams));
            (,, address t0, address t1, uint24 fee, int24 lo, int24 hi,,,,,) = positionManager.positions(p.tokenId);
            return _range(factory.getPool(t0, t1, fee), lo, hi, extra);
        }
        if (mode == DECREASE_CAP && sel == DECREASE) {
            ModifyParams memory p = abi.decode(data[4:], (ModifyParams));
            (,,,,,,, uint128 liq,,,,) = positionManager.positions(p.tokenId);
            uint256 maxMove = uint16(bytes2(extra << 8));
            // p.a is the liquidity to remove
            if (maxMove < BPS && p.a * BPS > uint256(liq) * maxMove) return (false, "move exceeds mandate");
            return (true, 0);
        }
        if (mode == SWAP && sel == EXACT_INPUT_SINGLE) {
            return _swap(abi.decode(data[4:], (SwapParams)), extra);
        }
        return (false, "mode/selector mismatch");
    }

    function _range(address pool, int24 lo, int24 hi, bytes12 extra) internal view returns (bool, bytes32) {
        if (pool == address(0)) return (false, "unknown pool");
        uint256 minWidth = uint24(bytes3(extra << 8));
        uint256 maxWidth = uint24(bytes3(extra << 32));
        uint256 maxOffsetBps = uint16(bytes2(extra << 56));
        uint32 window = uint16(bytes2(extra << 72));
        if (hi <= lo) return (false, "bad range");
        uint256 width = uint256(int256(hi) - int256(lo));
        if (width < minWidth) return (false, "range too narrow");
        if (width > maxWidth) return (false, "range too wide");
        (bool ok, int24 twap) = _twapTick(pool, window);
        if (!ok) return (false, "no twap");
        int256 centre2 = int256(lo) + int256(hi); // 2 x centre, avoids rounding
        uint256 off2 = uint256(centre2 > 2 * int256(twap) ? centre2 - 2 * int256(twap) : 2 * int256(twap) - centre2);
        // |centre - twap| <= maxOffsetBps * (width / 2)  <=>  2|centre - twap| * BPS <= maxOffsetBps * width
        if (off2 * BPS > maxOffsetBps * width) return (false, "range off centre");
        return (true, 0);
    }

    function _swap(SwapParams memory p, bytes12 extra) internal view returns (bool, bytes32) {
        uint256 maxDepthBps = uint16(bytes2(extra << 8));
        uint256 tolBps = uint16(bytes2(extra << 24));
        uint32 window = uint16(bytes2(extra << 40));
        address pool = factory.getPool(p.tokenIn, p.tokenOut, p.fee);
        if (pool == address(0)) return (false, "unknown pool");
        bool zeroForOne = p.tokenIn < p.tokenOut;
        (uint160 sqrtP,,,,,,) = IV3PoolLike(pool).slot0();
        uint256 l = IV3PoolLike(pool).liquidity();
        // in-range virtual reserve of the input token
        uint256 reserveIn = zeroForOne ? FullMath.mulDiv(l, Q96, sqrtP) : FullMath.mulDiv(l, sqrtP, Q96);
        if (p.amountIn * BPS > reserveIn * maxDepthBps) return (false, "swap exceeds depth share");
        (bool ok, int24 twap) = _twapTick(pool, window);
        if (!ok) return (false, "no twap");
        uint160 s = TickMath.getSqrtPriceAtTick(twap);
        uint256 priceX128 = FullMath.mulDiv(s, s, 1 << 64); // token1 per token0, Q128
        uint256 fair = zeroForOne ? FullMath.mulDiv(p.amountIn, priceX128, 1 << 128) : FullMath.mulDiv(p.amountIn, 1 << 128, priceX128);
        fair = fair * (1_000_000 - p.fee) / 1_000_000;
        if (p.amountOutMinimum * BPS < fair * (BPS - tolBps)) return (false, "min out below tolerance");
        return (true, 0);
    }

    function _twapTick(address pool, uint32 window) internal view returns (bool, int24) {
        if (window == 0) {
            (, int24 t,,,,,) = IV3PoolLike(pool).slot0();
            return (true, t);
        }
        uint32[] memory ago = new uint32[](2);
        ago[0] = window;
        try IV3PoolLike(pool).observe(ago) returns (int56[] memory cum, uint160[] memory) {
            int56 d = cum[1] - cum[0];
            int24 t = int24(d / int56(uint56(window)));
            if (d < 0 && (d % int56(uint56(window)) != 0)) t--;
            return (true, t);
        } catch {
            return (false, 0);
        }
    }
}
