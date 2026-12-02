// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {IEAS} from "@eas/IEAS.sol";
import {ISchemaRegistry} from "@eas/ISchemaRegistry.sol";
import {ExclusiveDutchOrderReactor} from "UniswapX/src/reactors/ExclusiveDutchOrderReactor.sol";
import {IPermit2} from "permit2/src/interfaces/IPermit2.sol";

import {QorvexDeployment} from "./lib/QorvexDeployment.sol";
import {QorvexDefaults} from "./lib/QorvexDefaults.sol";
import {LocalToken} from "./lib/LocalToken.sol";
import {LinkedDeploy} from "./lib/LinkedDeploy.sol";
import {IV3NpmL, IV3PoolL, IPanopticFactoryL, IPanopticPoolL, ICollateralTrackerL} from "./lib/LocalIntegrations.sol";
import {PriceGuard, IDataStreamsVerifierProxy} from "../src/PriceGuard.sol";
import {VaultFactory} from "../src/VaultFactory.sol";
import {Mandate} from "../src/libraries/Types.sol";
import {MigrationRouter, IVaultRegistryFlag} from "../src/migration/MigrationRouter.sol";
import {DataStreamsSigner, ILLOVerifierProxy} from "../test/utils/DataStreamsSigner.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

/// @notice Deploys Qorvex to Base Sepolia (84532) as a working testnet product.
///
/// Official Base Sepolia contracts (addresses from the protocols' docs repositories, checked on-chain):
///   Uniswap v4 PoolManager / PositionManager / PoolModifyLiquidityTest, Uniswap v3 factory / NPM / SwapRouter02,
///   Permit2, EAS + SchemaRegistry predeploys, Coinbase Verifications indexer + "Verified Account" schema + attester.
/// Deployed from pinned sources (not on Base Sepolia): UniswapX ExclusiveDutchOrderReactor, Panoptic v1 (libraries
///   linked at their real addresses).
/// Tokens: mintable test WETH/USDC (tWETH/tUSDC) so the faucet, venue pool and demos work; the real ones have no
///   testnet liquidity.
/// Oracle: ORACLE_MODE=self (default) deploys Chainlink's llo-feeds Verifier/VerifierProxy configured with an
///   operator-held signer set (ORACLE_KEY_1..4; the services sign reports with the same keys). ORACLE_MODE=chainlink
///   uses Chainlink's official VerifierProxy 0x8Ac491b7c118a0cdcF048e0f707247fD8C9575f9 (needs Data Streams API
///   credentials for the price pusher; the first vault is then launched from the app once reports flow).
///
/// Env: DEPLOYER_KEY, CURATOR_KEY, CURATOR_SIGNING_ADDRESS, KEEPER_ADDRESS, MARKET_ADDRESS, BREVIS_BRIDGE_ADDRESS,
///   ORACLE_KEY_1..4 (self mode), optional GOVERNANCE / SENTINEL_OWNER (default: deployer), FEED_ID.
/// Run: scripts/testnet-deploy.sh (wraps: forge script script/DeployTestnet.s.sol --rpc-url $RPC --broadcast)
contract DeployTestnet is QorvexDeployment, LinkedDeploy {
    // Official Base Sepolia addresses
    address constant POOL_MANAGER = 0x05E73354cFDd6745C338b50BcFDfA3Aa6fA03408;
    address constant POSITION_MANAGER = 0x4B2C77d209D3405F41a037Ec6c77F7F5b8e2ca80;
    address constant LP_ROUTER = 0x37429cD17Cb1454C34E7F50b09725202Fd533039;
    address constant SWAP_ROUTER_V4 = 0x8B5bcC363ddE2614281aD875bad385E0A785D3B9;
    address constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    address constant EAS = 0x4200000000000000000000000000000000000021;
    address constant SCHEMA_REGISTRY = 0x4200000000000000000000000000000000000020;
    address constant V3_FACTORY = 0x4752ba5DBc23f44D87826276BF6Fd6b1C372aD24;
    address constant V3_NPM = 0x27F971cb582BF9E50F397e4d29a5C7A34f11faA2;
    address constant V3_ROUTER = 0x94cC0AaC535CCDB3C01d6787D6413C739ae12bc4;
    address constant CHAINLINK_VERIFIER_PROXY = 0x8Ac491b7c118a0cdcF048e0f707247fD8C9575f9;
    address constant CB_INDEXER = 0xd147a19c3B085Fb9B0c15D2EAAFC6CB086ea849B;
    address constant CB_ATTESTER = 0xB5644397a9733f86Cacd928478B29b4cD6041C45;
    bytes32 constant CB_VERIFIED_ACCOUNT = 0x2f34a2ffe5f87b2f45fbc7c784896b768d77261e2f24f77341ae43751c765a69;

    string internal constant PATH = "deployments/base-sepolia.json";
    bytes32 internal constant VK_TRACKRECORD = keccak256("qorvex/brevis/trackrecord/v1");
    bytes32 internal constant VK_BACKTEST = keccak256("qorvex/brevis/backtest/v1");

    uint256 internal deployerPk;
    address internal deployer;
    bool internal selfOracle;
    bytes32 internal feedId;
    address internal verifierProxy;
    address internal verifier;
    address internal t0;
    address internal t1;
    bool internal wethIs0;
    LocalToken internal weth;
    LocalToken internal usdc;
    address internal v3Pool;
    address internal panopticPool;
    address internal sfpm;
    address internal reactor;
    Deployed internal d;
    address internal vault;
    uint256 internal startBlock;
    address internal migrationRouter;

    function run() external {
        require(block.chainid == 84532, "Base Sepolia only");
        startBlock = block.number;
        deployerPk = vm.envUint("DEPLOYER_KEY");
        deployer = vm.addr(deployerPk);
        selfOracle = keccak256(bytes(vm.envOr("ORACLE_MODE", string("self")))) == keccak256("self");
        feedId = vm.envOr("FEED_ID", DataStreamsSigner.ETH_USD_FEED);

        vm.startBroadcast(deployerPk);
        _tokens();
        _oracle();
        _fundRoles();
        reactor = address(new ExclusiveDutchOrderReactor(IPermit2(PERMIT2), address(0)));
        _v3();
        _panoptic();
        _core();
        _venueAndFeed();
        vm.stopBroadcast();

        if (selfOracle) _launchDemoVault();
        _write();
    }

    function _tokens() internal {
        weth = new LocalToken("Qorvex Test WETH", "tWETH", 18);
        usdc = new LocalToken("Qorvex Test USDC", "tUSDC", 6);
        wethIs0 = address(weth) < address(usdc);
        (t0, t1) = wethIs0 ? (address(weth), address(usdc)) : (address(usdc), address(weth));
        weth.mint(deployer, 30_000 ether);
        usdc.mint(deployer, 90_000_000e6);
    }

    function _oracle() internal {
        if (!selfOracle) {
            verifierProxy = CHAINLINK_VERIFIER_PROXY;
            return;
        }
        verifierProxy = deployCode("VerifierProxy.sol:VerifierProxy", abi.encode(address(0)));
        verifier = deployCode("Verifier.sol:Verifier", abi.encode(verifierProxy));
        ILLOVerifierProxy(verifierProxy).initializeVerifier(verifier);
        DataStreamsSigner.configureWith(
            verifier,
            feedId,
            [
                vm.addr(vm.envUint("ORACLE_KEY_1")),
                vm.addr(vm.envUint("ORACLE_KEY_2")),
                vm.addr(vm.envUint("ORACLE_KEY_3")),
                vm.addr(vm.envUint("ORACLE_KEY_4"))
            ]
        );
    }

    /// Gas for the service accounts (keeper, market simulator, Brevis bridge, curator, curator signing key).
    function _fundRoles() internal {
        uint256 amt = vm.envOr("ROLE_GAS_WEI", uint256(0.002 ether));
        address[5] memory roles = [
            vm.envAddress("KEEPER_ADDRESS"),
            vm.envAddress("MARKET_ADDRESS"),
            vm.envAddress("BREVIS_BRIDGE_ADDRESS"),
            vm.addr(vm.envUint("CURATOR_KEY")),
            vm.envAddress("CURATOR_SIGNING_ADDRESS")
        ];
        for (uint256 i; i < roles.length; ++i) {
            if (roles[i].balance < amt) payable(roles[i]).transfer(amt);
        }
        address curator = vm.addr(vm.envUint("CURATOR_KEY"));
        weth.mint(curator, 200 ether);
        usdc.mint(curator, 600_000e6);
    }

    function _sqrtPriceX96(uint256 ethUsd18) internal view returns (uint160) {
        uint256 priceX192 = FullMath.mulDiv(ethUsd18 * 1e6, 1 << 192, 1e36);
        if (!wethIs0) priceX192 = FullMath.mulDiv(1 << 192, 1 << 192, priceX192);
        return uint160(Math.sqrt(priceX192));
    }

    /// Official Uniswap v3: tWETH/tUSDC 0.05% pool with full-range liquidity and an oracle ring (Panoptic, Zodiac).
    function _v3() internal {
        v3Pool = IV3NpmL(V3_NPM).createAndInitializePoolIfNecessary(t0, t1, 500, _sqrtPriceX96(3000e18));
        IV3PoolL(v3Pool).increaseObservationCardinalityNext(200);
        IERC20(t0).approve(V3_NPM, type(uint256).max);
        IERC20(t1).approve(V3_NPM, type(uint256).max);
        (uint256 a0, uint256 a1) = wethIs0 ? (uint256(2_000 ether), uint256(6_000_000e6)) : (uint256(6_000_000e6), uint256(2_000 ether));
        IV3NpmL(V3_NPM).mint(IV3NpmL.MintParams(t0, t1, 500, -887270, 887270, a0, a1, 0, 0, deployer, block.timestamp + 1 hours));
    }

    function _pan(string memory n) internal pure returns (string memory) {
        return string.concat("test/fixtures/panoptic/", n, ".json");
    }

    /// Panoptic v1 from the pinned source, its four external libraries deployed and linked at their real addresses.
    function _panoptic() internal {
        Links memory l;
        l.from = new address[](4);
        l.to = new address[](4);
        l.from[0] = address(0xa11c2); // PanopticMath first: the others link it
        l.to[0] = _deployArtifact(_pan("PanopticMath"), "", _noLinks());
        l.from[1] = address(0xa11c1);
        l.from[2] = address(0xa11c3);
        l.from[3] = address(0xa11c4);
        Links memory mathOnly;
        mathOnly.from = new address[](1);
        mathOnly.to = new address[](1);
        mathOnly.from[0] = l.from[0];
        mathOnly.to[0] = l.to[0];
        l.to[1] = _deployArtifact(_pan("InteractionHelper"), "", mathOnly);
        l.to[2] = _deployArtifact(_pan("FeesCalc"), "", mathOnly);
        l.to[3] = _deployArtifact(_pan("PositionBalanceLibrary"), "", mathOnly);
        sfpm = _deployArtifact(_pan("SemiFungiblePositionManager"), abi.encode(V3_FACTORY, 10 ** 13, 0), l);
        address collRef = _deployArtifact(_pan("CollateralTracker"), abi.encode(10, 2000, 1000, -128, 5000, 9000, 20_000), l);
        address poolRef = _deployArtifact(_pan("PanopticPool"), abi.encode(sfpm), l);
        address factory = _deployArtifact(
            _pan("PanopticFactory"),
            abi.encode(sfpm, V3_FACTORY, poolRef, collRef, new bytes32[](0), new uint256[][](0), new uint256[][](0)),
            l
        );
        IERC20(t0).approve(factory, type(uint256).max);
        IERC20(t1).approve(factory, type(uint256).max);
        panopticPool = IPanopticFactoryL(factory).deployNewPool(t0, t1, 500, 0);
        address ct0 = IPanopticPoolL(panopticPool).collateralToken0();
        address ct1 = IPanopticPoolL(panopticPool).collateralToken1();
        IERC20(t0).approve(ct0, type(uint256).max);
        IERC20(t1).approve(ct1, type(uint256).max);
        ICollateralTrackerL(ct0).deposit(IERC20(t0).balanceOf(deployer) / 10, deployer);
        ICollateralTrackerL(ct1).deposit(IERC20(t1).balanceOf(deployer) / 10, deployer);
    }

    function _core() internal {
        Deployed memory dd = _deployQorvex(
            External({
                poolManager: IPoolManager(POOL_MANAGER),
                permit2: PERMIT2,
                eas: IEAS(EAS),
                schemaRegistry: ISchemaRegistry(SCHEMA_REGISTRY),
                verifierProxy: IDataStreamsVerifierProxy(verifierProxy),
                governance: vm.envOr("GOVERNANCE", deployer),
                treasury: vm.envOr("TREASURY", deployer),
                sentinelOwner: vm.envOr("SENTINEL_OWNER", deployer),
                hookDeployer: CREATE2_FACTORY,
                uniswapXReactor: reactor,
                brevisRequest: vm.envAddress("BREVIS_BRIDGE_ADDRESS"),
                coinbaseIndexer: CB_INDEXER,
                coinbaseSchema: CB_VERIFIED_ACCOUNT,
                coinbaseAttester: CB_ATTESTER,
                panopticPool: panopticPool,
                panopticSfpm: sfpm
            })
        );
        d = dd;
        if (vm.envOr("GOVERNANCE", deployer) == deployer) {
            d.importer.setVk(VK_TRACKRECORD, true);
            d.backtests.setVk(VK_BACKTEST, true);
            d.filler.setOperator(vm.envAddress("KEEPER_ADDRESS"), true);
        }
    }

    function _key() internal view returns (PoolKey memory) {
        return PoolKey(Currency.wrap(t0), Currency.wrap(t1), 500, 10, IHooks(address(d.hook)));
    }

    function _cfg() internal view returns (PriceGuard.FeedConfig memory) {
        return PriceGuard.FeedConfig({
            feedId: feedId,
            decimals0: wethIs0 ? 18 : 6,
            decimals1: wethIs0 ? 6 : 18,
            invert: !wethIs0,
            maxStaleness: 1 hours,
            enabled: true
        });
    }

    /// Vanilla tWETH/tUSDC v4 pool on the official PoolManager as swap venue; feed config; first verified report.
    function _venueAndFeed() internal {
        PoolKey memory venue = PoolKey(Currency.wrap(t0), Currency.wrap(t1), 500, 10, IHooks(address(0)));
        d.guard.setFeed(_key(), _cfg());
        IPoolManager(POOL_MANAGER).initialize(venue, d.guard.toSqrtPriceX96(3000e18, _cfg()));
        IERC20(t0).approve(LP_ROUTER, type(uint256).max);
        IERC20(t1).approve(LP_ROUTER, type(uint256).max);
        PoolModifyLiquidityTest(LP_ROUTER).modifyLiquidity(venue, ModifyLiquidityParams(-887270, 887270, 200_000_000e9, 0), "");
        d.config.setSwapVenue(_key(), venue);
        if (selfOracle) {
            d.guard.submitReport(
                DataStreamsSigner.signWith(
                    verifier, feedId, 3000e18, uint32(block.timestamp), 1, [vm.envUint("ORACLE_KEY_1"), vm.envUint("ORACLE_KEY_2")]
                )
            );
        }
        MigrationRouter router =
            new MigrationRouter(deployer, IVaultRegistryFlag(address(d.factory)), IPositionManager(POSITION_MANAGER));
        router.setManager(V3_NPM, true);
        migrationRouter = address(router);
    }

    /// First curator vault (curator operator = CURATOR_KEY, cold signing key = CURATOR_SIGNING_ADDRESS).
    function _launchDemoVault() internal {
        uint256 curatorPk = vm.envUint("CURATOR_KEY");
        vm.startBroadcast(curatorPk);
        IERC20(t0).approve(address(d.factory), type(uint256).max);
        IERC20(t1).approve(address(d.factory), type(uint256).max);
        Mandate memory m = QorvexDefaults.ethUsdcMandate(10, wethIs0 ? uint128(5_000_000e6) : uint128(1_700 ether));
        (uint256 b0, uint256 b1) = wethIs0 ? (uint256(5 ether), uint256(15_000e6)) : (uint256(15_000e6), uint256(5 ether));
        vault = d.factory.createVault(
            _key(), m, vm.envAddress("CURATOR_SIGNING_ADDRESS"), address(d.sentinel), m.performanceFeeBps, VaultFactory.Bond(b0, b1)
        );
        vm.stopBroadcast();
    }

    function _write() internal {
        string memory o = "deployment";
        vm.serializeUint(o, "chainId", block.chainid);
        vm.serializeUint(o, "startBlock", startBlock);
        vm.serializeString(o, "oracleMode", selfOracle ? "self" : "chainlink");
        vm.serializeAddress(o, "poolManager", POOL_MANAGER);
        vm.serializeAddress(o, "permit2", PERMIT2);
        vm.serializeAddress(o, "eas", EAS);
        vm.serializeAddress(o, "schemaRegistry", SCHEMA_REGISTRY);
        vm.serializeAddress(o, "dataStreamsVerifierProxy", verifierProxy);
        if (selfOracle) vm.serializeAddress(o, "dataStreamsVerifier", verifier);
        vm.serializeBytes32(o, "feedId", feedId);
        vm.serializeAddress(o, "weth", address(weth));
        vm.serializeAddress(o, "usdc", address(usdc));
        vm.serializeAddress(o, "token0", t0);
        vm.serializeAddress(o, "token1", t1);
        vm.serializeAddress(o, "config", address(d.config));
        vm.serializeAddress(o, "registry", address(d.registry));
        vm.serializeAddress(o, "passport", address(d.passport));
        vm.serializeBytes32(o, "passportSchema", d.passport.schemaUID());
        vm.serializeAddress(o, "factory", address(d.factory));
        vm.serializeAddress(o, "hook", address(d.hook));
        vm.serializeAddress(o, "priceGuard", address(d.guard));
        vm.serializeAddress(o, "intentVerifier", address(d.verifier));
        vm.serializeAddress(o, "vaultImplementation", address(d.implementation));
        vm.serializeAddress(o, "vaultExtension", address(d.extension));
        vm.serializeAddress(o, "vaultAdmin", address(d.admin));
        vm.serializeAddress(o, "vaultFlows", address(d.flows));
        vm.serializeAddress(o, "beacon", address(d.beacon));
        vm.serializeAddress(o, "intentBoard", address(d.board));
        vm.serializeAddress(o, "sentinelModule", address(d.sentinel));
        vm.serializeAddress(o, "swapRouter", SWAP_ROUTER_V4);
        vm.serializeAddress(o, "lpRouter", LP_ROUTER);
        vm.serializeAddress(o, "positionManager", POSITION_MANAGER);
        vm.serializeAddress(o, "v3Factory", V3_FACTORY);
        vm.serializeAddress(o, "v3PositionManager", V3_NPM);
        vm.serializeAddress(o, "v3SwapRouter", V3_ROUTER);
        vm.serializeAddress(o, "v3Pool", v3Pool);
        vm.serializeAddress(o, "migrationRouter", migrationRouter);
        vm.serializeAddress(o, "uniswapXReactor", reactor);
        vm.serializeAddress(o, "filler", address(d.filler));
        vm.serializeAddress(o, "mandateVoting", address(d.voting));
        vm.serializeAddress(o, "classFactory", address(d.classFactory));
        vm.serializeAddress(o, "verifiedGate", address(d.verifiedGate));
        vm.serializeAddress(o, "coinbaseIndexer", CB_INDEXER);
        vm.serializeBytes32(o, "coinbaseSchema", CB_VERIFIED_ACCOUNT);
        vm.serializeAddress(o, "coinbaseAttester", CB_ATTESTER);
        vm.serializeAddress(o, "opEasPredeploy", EAS);
        vm.serializeAddress(o, "panopticPool", panopticPool);
        vm.serializeAddress(o, "panopticSfpm", sfpm);
        vm.serializeAddress(o, "brevisRequest", vm.envAddress("BREVIS_BRIDGE_ADDRESS"));
        vm.serializeAddress(o, "trackRecordImporter", address(d.importer));
        vm.serializeAddress(o, "backtestVerifier", address(d.backtests));
        vm.serializeBytes32(o, "vkTrackRecord", VK_TRACKRECORD);
        vm.serializeBytes32(o, "vkBacktest", VK_BACKTEST);
        if (vault != address(0)) vm.serializeAddress(o, "demoVault", vault);
        vm.serializeUint(o, "poolFee", 500);
        vm.serializeInt(o, "tickSpacing", 10);
        string memory json = vm.serializeBool(o, "wethIsToken0", wethIs0);
        vm.writeJson(json, PATH);
        console2.log("Qorvex Base Sepolia deployment written to", PATH);
        console2.log("demo vault", vault);
    }
}
