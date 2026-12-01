// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {TestToken} from "./utils/QorvexFixture.sol";
import {MandateRolesCondition} from "../src/zodiac/MandateRolesCondition.sol";

interface ISafe {
    function setup(address[] calldata, uint256, address, bytes calldata, address, address, uint256, address) external;
    function execTransaction(
        address to,
        uint256 value,
        bytes calldata data,
        uint8 operation,
        uint256 safeTxGas,
        uint256 baseGas,
        uint256 gasPrice,
        address gasToken,
        address refundReceiver,
        bytes calldata signatures
    ) external payable returns (bool);
    function enableModule(address) external;
}

interface IRoles {
    function execTransactionWithRole(address to, uint256 value, bytes calldata data, uint8 op, bytes32 roleKey, bool shouldRevert)
        external
        returns (bool);
}

interface INPM {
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

    struct DecreaseLiquidityParams {
        uint256 tokenId;
        uint128 liquidity;
        uint256 amount0Min;
        uint256 amount1Min;
        uint256 deadline;
    }

    struct CollectParams {
        uint256 tokenId;
        address recipient;
        uint128 amount0Max;
        uint128 amount1Max;
    }

    function createAndInitializePoolIfNecessary(address, address, uint24, uint160) external returns (address);
    function mint(MintParams calldata) external returns (uint256, uint128, uint256, uint256);
    function decreaseLiquidity(DecreaseLiquidityParams calldata) external returns (uint256, uint256);
    function collect(CollectParams calldata) external returns (uint256, uint256);
    function positions(uint256)
        external
        view
        returns (uint96, address, address, address, uint24, int24, int24, uint128, uint256, uint256, uint128, uint128);
    function ownerOf(uint256) external view returns (address);
}

interface ISwapRouter02 {
    struct ExactInputSingleParams {
        address tokenIn;
        address tokenOut;
        uint24 fee;
        address recipient;
        uint256 amountIn;
        uint256 amountOutMinimum;
        uint160 sqrtPriceLimitX96;
    }

    function exactInputSingle(ExactInputSingleParams calldata) external payable returns (uint256);
}

interface IPoolOracle {
    function increaseObservationCardinalityNext(uint16) external;
}

interface IPoolState {
    function slot0() external view returns (uint160, int24, uint16, uint16, uint16, uint8, bool);
    function liquidity() external view returns (uint128);
}

/// @notice EIP-2470 SingletonFactory (same `deploy` semantics as the canonical 0xce0042…cf9f contract present on
/// Base). Roles v2.1 stores packed conditions through it (WriteOnce.sol).
contract SingletonFactory {
    function deploy(bytes memory initCode, bytes32 salt) external returns (address payable created) {
        assembly {
            created := create2(0, add(initCode, 0x20), mload(initCode), salt)
        }
    }
}

/// @notice The SDK's mandate → Zodiac Roles compiler (packages/sdk/src/zodiac.ts), applied to the real Roles v2.1.1
/// modifier on a real Safe 1.3.0, governing the Safe's positions on real Uniswap v3 (published artifacts) and
/// SwapRouter02. The policy is test/fixtures/zodiac/policy.json, written by packages/sdk/scripts/zodiac-fixture.ts
/// against the fixed addresses below.
contract ZodiacRolesTest is Test {
    address constant TOKEN0 = 0x00000000000000000000000000000000000E1000;
    address constant TOKEN1 = 0x00000000000000000000000000000000000e2000;
    address constant FACTORY = 0x00000000000000000000000000000000000E3000;
    address constant NPM = 0x00000000000000000000000000000000000e4000;
    address constant ROUTER = 0x00000000000000000000000000000000000e5000;
    address constant CONDITION = 0x00000000000000000000000000000000000E6000;
    address constant ROLES = 0x00000000000000000000000000000000000e7000;
    address constant SAFE = 0x00000000000000000000000000000000000E8000;
    address constant CURATOR = 0x00000000000000000000000000000000000E9000;

    // Roles v2.1 PermissionChecker.Status
    uint8 constant OR_VIOLATION = 5;
    uint8 constant PARAMETER_NOT_ALLOWED = 7;
    uint8 constant PARAMETER_GREATER_THAN_ALLOWED = 9;
    uint8 constant CUSTOM_CONDITION_VIOLATION = 16;
    uint8 constant CALL_ALLOWANCE_EXCEEDED = 18;

    bytes4 constant CONDITION_VIOLATION = bytes4(keccak256("ConditionViolation(uint8,bytes32)"));

    bytes32 roleKey;
    bytes32 epochKey;
    bytes32 intervalKey;
    address pool;
    int24 constant START_TICK = -196250; // ~3000 USDC per WETH (18/6 decimals)

    function setUp() public {
        vm.warp(1_760_000_000);
        deployCodeTo("QorvexFixture.sol:TestToken", abi.encode("Wrapped Ether", "WETH", uint8(18)), TOKEN0);
        deployCodeTo("QorvexFixture.sol:TestToken", abi.encode("USD Coin", "USDC", uint8(6)), TOKEN1);
        deployCodeTo("node_modules/@uniswap/v3-core/artifacts/contracts/UniswapV3Factory.sol/UniswapV3Factory.json", FACTORY);
        deployCodeTo(
            "node_modules/@uniswap/v3-periphery/artifacts/contracts/NonfungiblePositionManager.sol/NonfungiblePositionManager.json",
            abi.encode(FACTORY, TOKEN0, address(0)),
            NPM
        );
        deployCodeTo(
            "node_modules/@uniswap/swap-router-contracts/artifacts/contracts/SwapRouter02.sol/SwapRouter02.json",
            abi.encode(address(0), FACTORY, NPM, TOKEN0),
            ROUTER
        );
        deployCodeTo("MandateRolesCondition.sol:MandateRolesCondition", abi.encode(FACTORY, NPM), CONDITION);

        // Safe 1.3.0 proxy with this test as its single owner
        address singleton = deployCode("test/fixtures/zodiac/GnosisSafe.json");
        deployCodeTo("test/fixtures/zodiac/GnosisSafeProxy.json", abi.encode(singleton), SAFE);
        address[] memory owners = new address[](1);
        owners[0] = address(this);
        ISafe(SAFE).setup(owners, 1, address(0), "", address(0), address(0), 0, address(0));

        vm.etch(0xce0042B868300000d44A59004Da54A005ffdcf9f, address(new SingletonFactory()).code);
        // Roles v2.1.1 (external libraries at the addresses linked in scripts/build-external-fixtures.sh)
        vm.etch(address(0xa33c1), deployCode("test/fixtures/zodiac/Integrity.json").code);
        vm.etch(address(0xa33c2), deployCode("test/fixtures/zodiac/Packer.json").code);
        deployCodeTo("test/fixtures/zodiac/Roles.json", abi.encode(SAFE, SAFE, SAFE), ROLES);
        _safeExec(SAFE, abi.encodeCall(ISafe.enableModule, (ROLES)));

        // the Safe applies the compiled policy (as a Safe Transaction Builder batch would)
        string memory json = vm.readFile("test/fixtures/zodiac/policy.json");
        roleKey = vm.parseJsonBytes32(json, ".roleKey");
        epochKey = vm.parseJsonBytes32(json, ".epochKey");
        intervalKey = vm.parseJsonBytes32(json, ".intervalKey");
        bytes[] memory calls = vm.parseJsonBytesArray(json, ".calls");
        assertEq(calls.length, 15);
        for (uint256 i; i < calls.length; ++i) {
            _safeExec(ROLES, calls[i]);
        }

        // v3 WETH/USDC 0.05% pool with deep full-range liquidity and a TWAP history
        pool = INPM(NPM).createAndInitializePoolIfNecessary(TOKEN0, TOKEN1, 500, TickMath.getSqrtPriceAtTick(START_TICK));
        // live pools keep a long observation ring; give the test pool one so later writes keep the history
        IPoolOracle(pool).increaseObservationCardinalityNext(64);
        TestToken(TOKEN0).mint(address(this), 1_000 ether);
        TestToken(TOKEN1).mint(address(this), 3_000_000e6);
        TestToken(TOKEN0).approve(NPM, type(uint256).max);
        TestToken(TOKEN1).approve(NPM, type(uint256).max);
        INPM(NPM).mint(
            INPM.MintParams(TOKEN0, TOKEN1, 500, -887270, 887270, 1_000 ether, 3_000_000e6, 0, 0, address(this), block.timestamp)
        );
        vm.warp(1_760_000_000 + 700);

        TestToken(TOKEN0).mint(SAFE, 20 ether);
        TestToken(TOKEN1).mint(SAFE, 60_000e6);
        _role(TOKEN0, abi.encodeWithSignature("approve(address,uint256)", NPM, type(uint256).max));
        _role(TOKEN1, abi.encodeWithSignature("approve(address,uint256)", NPM, type(uint256).max));
        _role(TOKEN0, abi.encodeWithSignature("approve(address,uint256)", ROUTER, type(uint256).max));
        _role(TOKEN1, abi.encodeWithSignature("approve(address,uint256)", ROUTER, type(uint256).max));
    }

    // ------------------------------------------------------------------ helpers

    function _safeExec(address to, bytes memory data) internal {
        bytes memory sig = abi.encodePacked(uint256(uint160(address(this))), uint256(0), uint8(1)); // pre-validated
        require(ISafe(SAFE).execTransaction(to, 0, data, 0, 0, 0, 0, address(0), address(0), sig), "safe tx");
    }

    function _role(address to, bytes memory data) internal returns (bytes memory) {
        vm.prank(CURATOR);
        IRoles(ROLES).execTransactionWithRole(to, 0, data, 0, roleKey, true);
        return "";
    }

    function _expectViolation(uint8 status, bytes32 info) internal {
        vm.expectRevert(abi.encodeWithSelector(CONDITION_VIOLATION, status, info));
    }

    function _tick() internal view returns (int24 t) {
        (, t,,,,,) = IPoolState(pool).slot0();
    }

    function _mintData(int24 lo, int24 hi, address recipient) internal view returns (bytes memory) {
        return abi.encodeCall(
            INPM.mint, (INPM.MintParams(TOKEN0, TOKEN1, 500, lo, hi, 1 ether, 3_000e6, 0, 0, recipient, block.timestamp))
        );
    }

    function _centred(int24 halfWidth) internal view returns (int24 lo, int24 hi) {
        int24 c = _tick() / 10 * 10;
        return (c - halfWidth, c + halfWidth);
    }

    function _mintPosition() internal returns (uint256 id) {
        (int24 lo, int24 hi) = _centred(500);
        vm.recordLogs();
        _role(NPM, _mintData(lo, hi, SAFE));
        // NPM token ids start at 1; the setup position is id 1
        id = 2;
        assertEq(INPM(NPM).ownerOf(id), SAFE);
    }

    function _swapData(bool zeroForOne, uint256 amountIn, uint256 minOut, address recipient) internal pure returns (bytes memory) {
        (address tin, address tout) = zeroForOne ? (TOKEN0, TOKEN1) : (TOKEN1, TOKEN0);
        return abi.encodeCall(
            ISwapRouter02.exactInputSingle, (ISwapRouter02.ExactInputSingleParams(tin, tout, 500, recipient, amountIn, minOut, 0))
        );
    }

    // ------------------------------------------------------------------ built-in operators

    function test_roles_approvalsOnlyToVenue() public {
        _expectViolation(OR_VIOLATION, 0);
        vm.prank(CURATOR);
        IRoles(ROLES).execTransactionWithRole(
            TOKEN0, 0, abi.encodeWithSignature("approve(address,uint256)", CURATOR, 1), 0, roleKey, true
        );
    }

    function test_roles_nonMemberRejected() public {
        vm.expectRevert(abi.encodeWithSelector(bytes4(keccak256("NotAuthorized(address)")), address(this)));
        IRoles(ROLES).execTransactionWithRole(TOKEN0, 0, abi.encodeWithSignature("approve(address,uint256)", NPM, 1), 0, roleKey, true);
    }

    function test_roles_unlistedFunctionRejected() public {
        // FunctionNotAllowed; info carries the selector
        vm.expectRevert(abi.encodeWithSelector(CONDITION_VIOLATION, uint8(3), bytes32(bytes4(0xa9059cbb))));
        vm.prank(CURATOR);
        IRoles(ROLES).execTransactionWithRole(
            TOKEN0, 0, abi.encodeWithSignature("transfer(address,uint256)", CURATOR, 1), 0, roleKey, true
        );
    }

    function test_mint_withinMandateSucceeds() public {
        uint256 id = _mintPosition();
        (,,,,, int24 lo, int24 hi, uint128 liq,,,,) = INPM(NPM).positions(id);
        assertEq(hi - lo, 1000);
        assertGt(liq, 0);
    }

    function test_mint_recipientMustBeSafe() public {
        (int24 lo, int24 hi) = _centred(500);
        _expectViolation(PARAMETER_NOT_ALLOWED, 0);
        vm.prank(CURATOR);
        IRoles(ROLES).execTransactionWithRole(NPM, 0, _mintData(lo, hi, CURATOR), 0, roleKey, true);
    }

    // ------------------------------------------------------------------ custom condition (mandate range rules)

    function test_mint_tooWideRejected() public {
        (int24 lo, int24 hi) = _centred(2500); // 5000 > maxWidth 4000
        _expectViolation(CUSTOM_CONDITION_VIOLATION, "range too wide");
        vm.prank(CURATOR);
        IRoles(ROLES).execTransactionWithRole(NPM, 0, _mintData(lo, hi, SAFE), 0, roleKey, true);
    }

    function test_mint_tooNarrowRejected() public {
        (int24 lo, int24 hi) = _centred(50); // 100 < minWidth 200
        _expectViolation(CUSTOM_CONDITION_VIOLATION, "range too narrow");
        vm.prank(CURATOR);
        IRoles(ROLES).execTransactionWithRole(NPM, 0, _mintData(lo, hi, SAFE), 0, roleKey, true);
    }

    function test_mint_offCentreRejected() public {
        (int24 lo, int24 hi) = _centred(500);
        // centre shifted by 300 ticks: 2*300*1e4 > 2000 bps * 1000 width
        _expectViolation(CUSTOM_CONDITION_VIOLATION, "range off centre");
        vm.prank(CURATOR);
        IRoles(ROLES).execTransactionWithRole(NPM, 0, _mintData(lo + 300, hi + 300, SAFE), 0, roleKey, true);
    }

    function test_mint_centreIsTwapNotSpot() public {
        // a large swap moves spot just before the curator acts; the TWAP (reference) barely moves, so a range
        // centred on the manipulated spot is rejected
        TestToken(TOKEN0).mint(address(this), 100 ether);
        TestToken(TOKEN0).approve(ROUTER, type(uint256).max);
        ISwapRouter02(ROUTER).exactInputSingle(ISwapRouter02.ExactInputSingleParams(TOKEN0, TOKEN1, 500, address(this), 60 ether, 0, 0));
        assertLt(_tick(), START_TICK - 200);
        (int24 lo, int24 hi) = _centred(500);
        _expectViolation(CUSTOM_CONDITION_VIOLATION, "range off centre");
        vm.prank(CURATOR);
        IRoles(ROLES).execTransactionWithRole(NPM, 0, _mintData(lo, hi, SAFE), 0, roleKey, true);
    }

    // ------------------------------------------------------------------ allowances (frequency rules)

    function test_mint_perEpochBudget() public {
        for (uint256 i; i < 3; ++i) {
            (int24 lo, int24 hi) = _centred(500);
            _role(NPM, _mintData(lo, hi, SAFE));
        }
        (int24 l, int24 h) = _centred(500);
        _expectViolation(CALL_ALLOWANCE_EXCEEDED, epochKey);
        vm.prank(CURATOR);
        IRoles(ROLES).execTransactionWithRole(NPM, 0, _mintData(l, h, SAFE), 0, roleKey, true);
        // the budget refills with the epoch
        vm.warp(vm.getBlockTimestamp() + 1 days);
        _role(NPM, _mintData(l, h, SAFE));
    }

    function test_decrease_moveCapAndInterval() public {
        uint256 id = _mintPosition();
        (,,,,,,, uint128 liq,,,,) = INPM(NPM).positions(id);
        // more than maxMoveBps (50%) of the position's liquidity
        bytes memory tooMuch = abi.encodeCall(
            INPM.decreaseLiquidity, (INPM.DecreaseLiquidityParams(id, liq * 6 / 10, 0, 0, vm.getBlockTimestamp()))
        );
        _expectViolation(CUSTOM_CONDITION_VIOLATION, "move exceeds mandate");
        vm.prank(CURATOR);
        IRoles(ROLES).execTransactionWithRole(NPM, 0, tooMuch, 0, roleKey, true);

        bytes memory half =
            abi.encodeCall(INPM.decreaseLiquidity, (INPM.DecreaseLiquidityParams(id, liq / 2, 0, 0, vm.getBlockTimestamp())));
        _role(NPM, half);
        // minRebalanceInterval: one removal per 600 s
        (,,,,,,, uint128 liq2,,,,) = INPM(NPM).positions(id);
        bytes memory again =
            abi.encodeCall(INPM.decreaseLiquidity, (INPM.DecreaseLiquidityParams(id, liq2 / 2, 0, 0, vm.getBlockTimestamp() + 1 hours)));
        _expectViolation(CALL_ALLOWANCE_EXCEEDED, intervalKey);
        vm.prank(CURATOR);
        IRoles(ROLES).execTransactionWithRole(NPM, 0, again, 0, roleKey, true);
        vm.warp(vm.getBlockTimestamp() + 600);
        _role(NPM, again);

        // fees and principal can only be collected to the Safe
        uint256 b0 = TestToken(TOKEN0).balanceOf(SAFE);
        _role(NPM, abi.encodeCall(INPM.collect, (INPM.CollectParams(id, SAFE, type(uint128).max, type(uint128).max))));
        assertGt(TestToken(TOKEN0).balanceOf(SAFE) + TestToken(TOKEN1).balanceOf(SAFE), b0);
        _expectViolation(PARAMETER_NOT_ALLOWED, 0);
        vm.prank(CURATOR);
        IRoles(ROLES).execTransactionWithRole(
            NPM, 0, abi.encodeCall(INPM.collect, (INPM.CollectParams(id, CURATOR, 1, 1))), 0, roleKey, true
        );
    }

    // ------------------------------------------------------------------ swaps (size and price rules)

    function _fairOut(bool zeroForOne, uint256 amountIn) internal view returns (uint256) {
        uint160 s = TickMath.getSqrtPriceAtTick(_tick());
        uint256 p = uint256(s) * uint256(s) >> 64; // Q128
        uint256 out = zeroForOne ? amountIn * p >> 128 : (amountIn << 128) / p;
        return out * 9995 / 10000;
    }

    function test_swap_withinMandateSucceeds() public {
        uint256 b1 = TestToken(TOKEN1).balanceOf(SAFE);
        _role(ROUTER, _swapData(true, 1 ether, _fairOut(true, 1 ether) * 995 / 1000, SAFE));
        assertGt(TestToken(TOKEN1).balanceOf(SAFE), b1);
    }

    function test_swap_unprotectedMinOutRejected() public {
        _expectViolation(CUSTOM_CONDITION_VIOLATION, "min out below tolerance");
        vm.prank(CURATOR);
        IRoles(ROLES).execTransactionWithRole(ROUTER, 0, _swapData(true, 1 ether, 0, SAFE), 0, roleKey, true);
    }

    function test_swap_beyondDepthShareRejected() public {
        // in-range virtual reserve of token0 is ~1000 WETH; 2% of depth = ~20 WETH
        _expectViolation(CUSTOM_CONDITION_VIOLATION, "swap exceeds depth share");
        vm.prank(CURATOR);
        IRoles(ROLES).execTransactionWithRole(ROUTER, 0, _swapData(true, 25 ether, 0, SAFE), 0, roleKey, true);
    }

    function test_swap_recipientMustBeSafe() public {
        bytes memory data = _swapData(true, 1 ether, _fairOut(true, 1 ether) * 995 / 1000, CURATOR);
        _expectViolation(PARAMETER_NOT_ALLOWED, 0);
        vm.prank(CURATOR);
        IRoles(ROLES).execTransactionWithRole(ROUTER, 0, data, 0, roleKey, true);
    }
}
