// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {PoolManager} from "@uniswap/v4-core/src/PoolManager.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {IAllowanceTransfer} from "permit2/src/interfaces/IAllowanceTransfer.sol";
import {PositionManager} from "@uniswap/v4-periphery/src/PositionManager.sol";
import {IPositionDescriptor} from "@uniswap/v4-periphery/src/interfaces/IPositionDescriptor.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {IWETH9} from "@uniswap/v4-periphery/src/interfaces/external/IWETH9.sol";
import {IEAS} from "@eas/IEAS.sol";
import {ISchemaRegistry} from "@eas/ISchemaRegistry.sol";

import {QorvexDeployment} from "./lib/QorvexDeployment.sol";
import {QorvexDefaults} from "./lib/QorvexDefaults.sol";
import {LocalToken} from "./lib/LocalToken.sol";
import {PriceGuard, IDataStreamsVerifierProxy} from "../src/PriceGuard.sol";
import {VaultFactory} from "../src/VaultFactory.sol";
import {Mandate} from "../src/libraries/Types.sol";
import {MorphoAdapter, IAdapterQorvexVault} from "../src/adapters/MorphoAdapter.sol";
import {MigrationRouter, IVaultRegistryFlag} from "../src/migration/MigrationRouter.sol";
import {IPriceGuard, IQorvexRegistry, IPassportAttester} from "../src/interfaces/IQorvex.sol";
import {DataStreamsSigner, ILLOVerifierProxy} from "../test/utils/DataStreamsSigner.sol";
import {LocalIntegrations} from "./lib/LocalIntegrations.sol";
import {ExclusiveDutchOrderReactor} from "UniswapX/src/reactors/ExclusiveDutchOrderReactor.sol";
import {IPermit2} from "permit2/src/interfaces/IPermit2.sol";

interface IVaultV2FactoryL {
    function createVaultV2(address owner, address asset, bytes32 salt) external returns (address);
}

interface IMorphoV2L {
    function setCurator(address) external;
    function submit(bytes calldata) external;
    function setIsAllocator(address, bool) external;
    function addAdapter(address) external;
    function increaseAbsoluteCap(bytes memory, uint256) external;
    function increaseRelativeCap(bytes memory, uint256) external;
}

/// @notice Deploys the full Qorvex stack and every integration it talks to on a local anvil chain:
/// Uniswap v4 PoolManager + PositionManager, Permit2, EAS, Chainlink Data Streams Verifier/VerifierProxy (with a
/// local signer set as the DON), Uniswap v3 + SwapRouter02 (published artifacts), UniswapX's
/// ExclusiveDutchOrderReactor, Panoptic v1 and Coinbase's attestation indexer (pinned sources), Morpho Vault V2, a
/// vanilla WETH/USDC v4 pool as swap venue, and a first curator vault. Addresses are written to
/// deployments/local.json; script/DeployLocalExtras.s.sol adds the release 3/4 demo integrations.
///
/// Run: forge script script/DeployLocal.s.sol --rpc-url http://127.0.0.1:8545 --broadcast
struct LocalExtras {
    address reactor;
    address brevisRequest;
    address cbIndexer;
    bytes32 cbSchema;
    address cbAttester;
    address panopticPool;
    address sfpm;
}

contract DeployLocal is LocalIntegrations, QorvexDeployment {
    using PoolIdLibrary for PoolKey;

    string internal constant MNEMONIC = "test test test test test test test test test test test junk";
    /// @dev Verification-key hashes the local Brevis bridge (circuits/cmd/bridge) submits under. On Base these are
    /// the vk hashes of the compiled circuits registered with Brevis.
    bytes32 internal constant VK_TRACKRECORD = keccak256("qorvex/brevis/trackrecord/v1");
    bytes32 internal constant VK_BACKTEST = keccak256("qorvex/brevis/backtest/v1");
    V3 internal v3;

    struct Roles {
        uint256 deployerPk;
        uint256 curatorPk;
        uint256 curatorKeyPk;
        uint256 sentinelPk;
        uint256 alicePk;
        uint256 allocatorPk;
    }

    function run() external {
        Roles memory r = Roles(
            vm.deriveKey(MNEMONIC, 0),
            vm.deriveKey(MNEMONIC, 1),
            vm.deriveKey(MNEMONIC, 2),
            vm.deriveKey(MNEMONIC, 3),
            vm.deriveKey(MNEMONIC, 4),
            vm.deriveKey(MNEMONIC, 5)
        );
        address deployer = vm.addr(r.deployerPk);

        vm.startBroadcast(r.deployerPk);
        PoolManager pm = new PoolManager(deployer);
        address permit2 = deployCode("Permit2.sol:Permit2");
        ISchemaRegistry sr = ISchemaRegistry(deployCode("SchemaRegistry.sol:SchemaRegistry"));
        IEAS eas = IEAS(deployCode("EAS.sol:EAS", abi.encode(sr)));
        address llProxy = deployCode("VerifierProxy.sol:VerifierProxy", abi.encode(address(0)));
        address llVerifier = deployCode("Verifier.sol:Verifier", abi.encode(llProxy));
        ILLOVerifierProxy(llProxy).initializeVerifier(llVerifier);
        DataStreamsSigner.configure(llVerifier, DataStreamsSigner.ETH_USD_FEED);

        LocalToken weth = new LocalToken("Wrapped Ether", "WETH", 18);
        LocalToken usdc = new LocalToken("USD Coin", "USDC", 6);
        bool wethIs0 = address(weth) < address(usdc);
        (address t0, address t1) = wethIs0 ? (address(weth), address(usdc)) : (address(usdc), address(weth));
        weth.mint(deployer, 30_000 ether);
        usdc.mint(deployer, 90_000_000e6);

        // Integrations Qorvex is wired to at deploy time.
        LocalExtras memory ext;
        ext.brevisRequest = vm.addr(vm.deriveKey(MNEMONIC, 7)); // the local Brevis bridge's account
        ext.reactor = address(new ExclusiveDutchOrderReactor(IPermit2(permit2), address(0)));
        (ext.cbIndexer, ext.cbSchema) = _deployCoinbase(eas, sr, deployer);
        ext.cbAttester = vm.addr(vm.deriveKey(MNEMONIC, 6)); // stands in for Coinbase's attester
        v3 = _deployV3(address(weth), t0, t1, _sqrtPriceX96(3000e18, wethIs0), deployer);
        (ext.panopticPool, ext.sfpm) = _deployPanoptic(v3.factory, t0, t1, deployer);

        Deployed memory d = _deployQorvex(
            External({
                poolManager: IPoolManager(address(pm)),
                permit2: permit2,
                eas: eas,
                schemaRegistry: sr,
                verifierProxy: IDataStreamsVerifierProxy(llProxy),
                governance: deployer,
                treasury: deployer,
                sentinelOwner: vm.addr(r.sentinelPk),
                hookDeployer: CREATE2_FACTORY,
                uniswapXReactor: ext.reactor,
                brevisRequest: ext.brevisRequest,
                coinbaseIndexer: ext.cbIndexer,
                coinbaseSchema: ext.cbSchema,
                coinbaseAttester: ext.cbAttester,
                panopticPool: ext.panopticPool,
                panopticSfpm: ext.sfpm
            })
        );

        PoolKey memory key = PoolKey(Currency.wrap(t0), Currency.wrap(t1), 500, 10, IHooks(address(d.hook)));
        PoolKey memory venue = PoolKey(Currency.wrap(t0), Currency.wrap(t1), 500, 10, IHooks(address(0)));
        PriceGuard.FeedConfig memory cfg = PriceGuard.FeedConfig({
            feedId: DataStreamsSigner.ETH_USD_FEED,
            decimals0: wethIs0 ? 18 : 6,
            decimals1: wethIs0 ? 6 : 18,
            invert: !wethIs0,
            maxStaleness: 1 hours,
            enabled: true
        });
        d.guard.setFeed(key, cfg);

        // Swap venue: a deep vanilla v4 pool (stands in for the canonical WETH/USDC pool on Base).
        PoolSwapTest swapRouter = new PoolSwapTest(IPoolManager(address(pm)));
        PoolModifyLiquidityTest lpRouter = new PoolModifyLiquidityTest(IPoolManager(address(pm)));
        IERC20(t0).approve(address(lpRouter), type(uint256).max);
        IERC20(t1).approve(address(lpRouter), type(uint256).max);
        pm.initialize(venue, d.guard.toSqrtPriceX96(3000e18, cfg));
        lpRouter.modifyLiquidity(venue, ModifyLiquidityParams(-887270, 887270, 200_000_000e9, 0), "");
        d.config.setSwapVenue(key, venue);

        // First verified oracle report (signed by the local DON keys, verified by Chainlink's Verifier).
        d.guard.submitReport(
            DataStreamsSigner.sign(llVerifier, DataStreamsSigner.ETH_USD_FEED, 3000e18, uint32(block.timestamp), 1)
        );

        // Periphery: v4 PositionManager, Uniswap v3 (artifacts), migration router.
        PositionManager posm = new PositionManager(
            IPoolManager(address(pm)), IAllowanceTransfer(permit2), 300_000, IPositionDescriptor(address(0)), IWETH9(address(weth))
        );
        MigrationRouter router =
            new MigrationRouter(deployer, IVaultRegistryFlag(address(d.factory)), IPositionManager(address(posm)));
        router.setManager(v3.npm, true);
        d.importer.setVk(VK_TRACKRECORD, true);
        d.backtests.setVk(VK_BACKTEST, true);
        d.filler.setOperator(vm.addr(vm.deriveKey(MNEMONIC, 9)), true); // the services' keeper fills UniswapX orders

        // Fund demo users.
        address[4] memory users = [vm.addr(r.curatorPk), vm.addr(r.alicePk), vm.addr(r.allocatorPk), vm.addr(r.sentinelPk)];
        for (uint256 i; i < users.length; i++) {
            weth.mint(users[i], 200 ether);
            usdc.mint(users[i], 600_000e6);
        }
        vm.stopBroadcast();

        // First curator vault (curator = account 1, cold signing key = account 2, sentinel = SentinelModule).
        vm.startBroadcast(r.curatorPk);
        IERC20(t0).approve(address(d.factory), type(uint256).max);
        IERC20(t1).approve(address(d.factory), type(uint256).max);
        Mandate memory m = QorvexDefaults.ethUsdcMandate(10, wethIs0 ? uint128(5_000_000e6) : uint128(1_700 ether));
        (uint256 b0, uint256 b1) = wethIs0 ? (uint256(5 ether), uint256(15_000e6)) : (uint256(15_000e6), uint256(5 ether));
        address vault = d.factory.createVault(
            key, m, vm.addr(r.curatorKeyPk), address(d.sentinel), m.performanceFeeBps, VaultFactory.Bond(b0, b1)
        );
        vm.stopBroadcast();

        // Morpho Vault V2 (USDC) whose allocator can route capital into the vault through the adapter.
        vm.startBroadcast(r.allocatorPk);
        address mvFactory = deployCode("VaultV2Factory.sol:VaultV2Factory");
        address mv = IVaultV2FactoryL(mvFactory).createVaultV2(vm.addr(r.allocatorPk), address(usdc), bytes32(0));
        MorphoAdapter adapter = new MorphoAdapter(
            mv,
            IAdapterQorvexVault(vault),
            IPriceGuard(address(d.guard)),
            IQorvexRegistry(address(d.registry)),
            IPassportAttester(address(d.passport)),
            d.config,
            0,
            100
        );
        IMorphoV2L(mv).setCurator(vm.addr(r.allocatorPk));
        _curate(mv, abi.encodeCall(IMorphoV2L.setIsAllocator, (vm.addr(r.allocatorPk), true)));
        _curate(mv, abi.encodeCall(IMorphoV2L.addAdapter, (address(adapter))));
        _curate(mv, abi.encodeCall(IMorphoV2L.increaseAbsoluteCap, (abi.encode("this", address(adapter)), 1_000_000e6)));
        _curate(mv, abi.encodeCall(IMorphoV2L.increaseRelativeCap, (abi.encode("this", address(adapter)), 1e18)));
        vm.stopBroadcast();

        string memory o = "deployment";
        vm.serializeUint(o, "chainId", block.chainid);
        vm.serializeAddress(o, "poolManager", address(pm));
        vm.serializeAddress(o, "permit2", permit2);
        vm.serializeAddress(o, "eas", address(eas));
        vm.serializeAddress(o, "schemaRegistry", address(sr));
        vm.serializeAddress(o, "dataStreamsVerifierProxy", llProxy);
        vm.serializeAddress(o, "dataStreamsVerifier", llVerifier);
        vm.serializeBytes32(o, "feedId", DataStreamsSigner.ETH_USD_FEED);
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
        vm.serializeAddress(o, "beacon", address(d.beacon));
        vm.serializeAddress(o, "intentBoard", address(d.board));
        vm.serializeAddress(o, "sentinelModule", address(d.sentinel));
        vm.serializeAddress(o, "swapRouter", address(swapRouter));
        vm.serializeAddress(o, "lpRouter", address(lpRouter));
        vm.serializeAddress(o, "positionManager", address(posm));
        vm.serializeAddress(o, "v3Factory", v3.factory);
        vm.serializeAddress(o, "v3PositionManager", v3.npm);
        vm.serializeAddress(o, "v3SwapRouter", v3.router);
        vm.serializeAddress(o, "v3Pool", v3.pool);
        vm.serializeAddress(o, "uniswapXReactor", ext.reactor);
        vm.serializeAddress(o, "filler", address(d.filler));
        vm.serializeAddress(o, "mandateVoting", address(d.voting));
        vm.serializeAddress(o, "classFactory", address(d.classFactory));
        vm.serializeAddress(o, "verifiedGate", address(d.verifiedGate));
        vm.serializeAddress(o, "coinbaseIndexer", ext.cbIndexer);
        vm.serializeBytes32(o, "coinbaseSchema", ext.cbSchema);
        vm.serializeAddress(o, "coinbaseAttester", ext.cbAttester);
        vm.serializeAddress(o, "opEasPredeploy", OP_EAS_PREDEPLOY);
        vm.serializeAddress(o, "panopticPool", ext.panopticPool);
        vm.serializeAddress(o, "panopticSfpm", ext.sfpm);
        vm.serializeAddress(o, "brevisRequest", ext.brevisRequest);
        vm.serializeAddress(o, "trackRecordImporter", address(d.importer));
        vm.serializeAddress(o, "backtestVerifier", address(d.backtests));
        vm.serializeBytes32(o, "vkTrackRecord", VK_TRACKRECORD);
        vm.serializeBytes32(o, "vkBacktest", VK_BACKTEST);
        vm.serializeAddress(o, "vaultFlows", address(d.flows));
        vm.serializeAddress(o, "migrationRouter", address(router));
        vm.serializeAddress(o, "morphoVault", mv);
        vm.serializeAddress(o, "morphoAdapter", address(adapter));
        vm.serializeAddress(o, "demoVault", vault);
        vm.serializeUint(o, "poolFee", 500);
        vm.serializeInt(o, "tickSpacing", 10);
        string memory json = vm.serializeBool(o, "wethIsToken0", wethIs0);
        vm.writeJson(json, "deployments/local.json");
        console2.log("Qorvex local deployment written to deployments/local.json");
        console2.log("demo vault", vault);
    }

    function _curate(address mv, bytes memory data) internal {
        IMorphoV2L(mv).submit(data);
        (bool ok,) = mv.call(data);
        require(ok, "morpho curate");
    }
}
