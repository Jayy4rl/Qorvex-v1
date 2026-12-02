// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IEAS} from "@eas/IEAS.sol";
import {ISchemaRegistry} from "@eas/ISchemaRegistry.sol";
import {ISchemaResolver} from "@eas/resolver/ISchemaResolver.sol";

interface IV3NpmL {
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

    function createAndInitializePoolIfNecessary(address, address, uint24, uint160) external returns (address);
    function mint(MintParams calldata) external returns (uint256, uint128, uint256, uint256);
}

interface IV3PoolL {
    function increaseObservationCardinalityNext(uint16) external;
}

interface IIndexerL {
    function INDEXER_ROLE() external view returns (bytes32);
    function grantRole(bytes32, address) external;
}

interface IPanopticFactoryL {
    function deployNewPool(address, address, uint24, uint96) external returns (address);
}

interface IPanopticPoolL {
    function collateralToken0() external view returns (address);
    function collateralToken1() external view returns (address);
}

interface ICollateralTrackerL {
    function deposit(uint256, address) external returns (uint256);
}

/// @notice EIP-2470 SingletonFactory (same `deploy` semantics as the canonical contract at 0xce0042…cf9f on Base,
/// which Zodiac Roles v2.1 uses to store packed conditions).
contract SingletonFactory {
    function deploy(bytes memory initCode, bytes32 salt) external returns (address payable created) {
        assembly {
            created := create2(0, add(initCode, 0x20), mload(initCode), salt)
        }
    }
}

/// @notice Local stand-ins for integrations whose canonical contracts live at fixed addresses on Base, and
/// deployments of third-party protocols from their published or pinned-source artifacts.
abstract contract LocalIntegrations is Script {
    address internal constant OP_EAS_PREDEPLOY = 0x4200000000000000000000000000000000000021;
    address internal constant SINGLETON_FACTORY = 0xce0042B868300000d44A59004Da54A005ffdcf9f;

    struct V3 {
        address factory;
        address npm;
        address router;
        address pool;
    }

    /// @dev Copies `src`'s runtime code to `at`: in the script's simulation (vm.etch) and on the anvil node.
    function _placeCode(address at, bytes memory code) internal {
        vm.etch(at, code);
        vm.rpc("anvil_setCode", string.concat('["', vm.toString(at), '","', vm.toString(code), '"]'));
    }

    /// @dev Places a linked external library at the address its users were linked against.
    function _placeLibrary(string memory artifact, address at) internal {
        address tmp = deployCode(artifact);
        _placeCode(at, tmp.code);
    }

    function _sqrtPriceX96(uint256 ethUsd18, bool wethIs0) internal pure returns (uint160) {
        uint256 priceX192 = FullMath.mulDiv(ethUsd18 * 1e6, 1 << 192, 1e36);
        if (!wethIs0) priceX192 = FullMath.mulDiv(1 << 192, 1 << 192, priceX192);
        return uint160(Math.sqrt(priceX192));
    }

    /// @dev Uniswap v3 (published artifacts) with a WETH/USDC 0.05% pool, full-range liquidity and an oracle ring.
    function _deployV3(address weth, address t0, address t1, uint160 sqrtP, address lp) internal returns (V3 memory v) {
        v.factory = deployCode("node_modules/@uniswap/v3-core/artifacts/contracts/UniswapV3Factory.sol/UniswapV3Factory.json");
        v.npm = deployCode(
            "node_modules/@uniswap/v3-periphery/artifacts/contracts/NonfungiblePositionManager.sol/NonfungiblePositionManager.json",
            abi.encode(v.factory, weth, address(0))
        );
        v.router = deployCode(
            "node_modules/@uniswap/swap-router-contracts/artifacts/contracts/SwapRouter02.sol/SwapRouter02.json",
            abi.encode(address(0), v.factory, v.npm, weth)
        );
        v.pool = IV3NpmL(v.npm).createAndInitializePoolIfNecessary(t0, t1, 500, sqrtP);
        IV3PoolL(v.pool).increaseObservationCardinalityNext(200);
        IERC20(t0).approve(v.npm, type(uint256).max);
        IERC20(t1).approve(v.npm, type(uint256).max);
        (uint256 a0, uint256 a1) = t0 == weth ? (uint256(2_000 ether), uint256(6_000_000e6)) : (uint256(6_000_000e6), uint256(2_000 ether));
        IV3NpmL(v.npm).mint(IV3NpmL.MintParams(t0, t1, 500, -887270, 887270, a0, a1, 0, 0, lp, block.timestamp + 1 hours));
    }

    /// @dev Coinbase Verifications' AttestationIndexer (pinned source) reading EAS at the OP-stack predeploy.
    function _deployCoinbase(IEAS eas, ISchemaRegistry sr, address admin) internal returns (address indexer, bytes32 schema) {
        _placeCode(OP_EAS_PREDEPLOY, address(eas).code);
        schema = sr.register("bool verifiedAccount", ISchemaResolver(address(0)), true);
        address impl = deployCode("AttestationIndexer.sol:AttestationIndexer");
        indexer = address(new ERC1967Proxy(impl, abi.encodeWithSignature("initialize(address)", admin)));
        IIndexerL(indexer).grantRole(IIndexerL(indexer).INDEXER_ROLE(), admin);
    }

    function _pan(string memory name) internal pure returns (string memory) {
        return string.concat("test/fixtures/panoptic/", name, ".json");
    }

    /// @dev Panoptic v1 (pinned source, scripts/build-external-fixtures.sh) on the v3 pool, funded by PLPs.
    function _deployPanoptic(address v3Factory, address t0, address t1, address plp)
        internal
        returns (address pool, address sfpm)
    {
        _placeLibrary(_pan("InteractionHelper"), address(0xa11c1));
        _placeLibrary(_pan("PanopticMath"), address(0xa11c2));
        _placeLibrary(_pan("FeesCalc"), address(0xa11c3));
        _placeLibrary(_pan("PositionBalanceLibrary"), address(0xa11c4));
        sfpm = deployCode(_pan("SemiFungiblePositionManager"), abi.encode(v3Factory, 10 ** 13, 0));
        address collRef = deployCode(_pan("CollateralTracker"), abi.encode(10, 2000, 1000, -128, 5000, 9000, 20_000));
        address poolRef = deployCode(_pan("PanopticPool"), abi.encode(sfpm));
        address factory = deployCode(
            _pan("PanopticFactory"),
            abi.encode(sfpm, v3Factory, poolRef, collRef, new bytes32[](0), new uint256[][](0), new uint256[][](0))
        );
        IERC20(t0).approve(factory, type(uint256).max);
        IERC20(t1).approve(factory, type(uint256).max);
        pool = IPanopticFactoryL(factory).deployNewPool(t0, t1, 500, 0);
        address ct0 = IPanopticPoolL(pool).collateralToken0();
        address ct1 = IPanopticPoolL(pool).collateralToken1();
        IERC20(t0).approve(ct0, type(uint256).max);
        IERC20(t1).approve(ct1, type(uint256).max);
        uint256 bal0 = IERC20(t0).balanceOf(plp);
        uint256 bal1 = IERC20(t1).balanceOf(plp);
        ICollateralTrackerL(ct0).deposit(bal0 / 10, plp);
        ICollateralTrackerL(ct1).deposit(bal1 / 10, plp);
    }
}
