// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {IEAS} from "@eas/IEAS.sol";
import {ISchemaRegistry} from "@eas/ISchemaRegistry.sol";
import {MarketParams, IMorpho} from "@morpho-blue/interfaces/IMorpho.sol";

import {LinkedDeploy} from "./lib/LinkedDeploy.sol";
import {LocalToken} from "./lib/LocalToken.sol";
import {
    IV3SlotL,
    IHypervisorFactoryL,
    IHypervisorL,
    IArrakisFactoryL,
    IArrakisL,
    ArrakisInitializePayloadL,
    ArrakisPositionLiquidityL,
    ArrakisRangeL,
    ArrakisRebalanceL,
    ArrakisSwapPayloadL,
    ISafeL,
    ISafeFactoryL
} from "./DeployLocalExtras.s.sol";
import {PassportAttester} from "../src/PassportAttester.sol";
import {IPassportAttester, IQorvexRegistry, IPriceGuard} from "../src/interfaces/IQorvex.sol";
import {QorvexRegistry} from "../src/QorvexRegistry.sol";
import {ProtocolConfig} from "../src/governance/ProtocolConfig.sol";
import {ShareClassFactory} from "../src/classes/ShareClassFactory.sol";
import {CollateralOracle, ICollateralVault} from "../src/lending/CollateralOracle.sol";
import {MigrationRouter} from "../src/migration/MigrationRouter.sol";
import {MorphoAdapter, IAdapterQorvexVault} from "../src/adapters/MorphoAdapter.sol";
import {MandateRolesCondition, IV3FactoryLike, INPMLike} from "../src/zodiac/MandateRolesCondition.sol";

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

interface IModuleProxyFactory {
    function deployModule(address masterCopy, bytes memory initializer, uint256 saltNonce) external returns (address proxy);
}

/// @notice Release 2-4 integrations on Base Sepolia, after DeployTestnet (reads deployments/base-sepolia.json):
///   - Morpho Blue (official 0xBBBB…FFCb): tUSDC market against vault shares priced by the CollateralOracle
///     (zero-rate IRM and 77% LLTV are enabled on Base Sepolia), plus a Morpho Vault V2 (pinned source) with the
///     MorphoAdapter;
///   - curator Safe (official Safe 1.3.0 L2 singleton + proxy factory) with Zodiac Roles v2.1 (official mastercopy
///     deployed through Zodiac's ModuleProxyFactory) and the MandateRolesCondition on the official v3 contracts;
///   - share-class modules (tranches incl. Coinbase-verified senior, Panoptic-hedged) on the demo vault;
///   - Gamma Hypervisor and Arrakis V2 (pinned sources, Arrakis libraries linked at their real addresses) as
///     migration sources; the Arrakis vault's setup runs in a second invocation (`--sig "arrakisSetup()"`) since its
///     CREATE2 salt includes block.number;
///   - a second passport deployment (own SchemaRegistry + EAS) with a seeded epoch history: the source of the
///     Brevis track-record import.
/// Env: DEPLOYER_KEY, CURATOR_KEY, optional OPERATOR_ADDRESS (co-owner of the curator Safe, e.g. your wallet).
contract DeployTestnetExtras is LinkedDeploy {
    string internal constant PATH = "deployments/base-sepolia.json";
    address constant MORPHO_BLUE = 0xBBBBBbbBBb9cC5e90e3b3Af64bdAF62C37EEFFCb;
    address constant SAFE_L2_SINGLETON = 0x3E5c63644E683549055b9Be8653de26E0B4CD36E;
    address constant SAFE_PROXY_FACTORY = 0xa6B71E26C5e0845f74c812102Ca7114b6a896AB2;
    address constant ROLES_MASTERCOPY = 0x9646fDAD06d3e24444381f44362a3B0eB343D337;
    address constant MODULE_PROXY_FACTORY = 0x000000000000aDdB49795b0f9bA5BC298cDda236;

    string internal json;
    uint256 internal deployerPk;
    uint256 internal curatorPk;
    address internal deployer;
    address internal curator;
    address internal t0;
    address internal t1;
    address internal weth;
    address internal vault;

    function _a(string memory k) internal view returns (address) {
        return vm.parseJsonAddress(json, string.concat(".", k));
    }

    function _load() internal {
        require(block.chainid == 84532, "Base Sepolia only");
        json = vm.readFile(PATH);
        deployerPk = vm.envUint("DEPLOYER_KEY");
        curatorPk = vm.envUint("CURATOR_KEY");
        deployer = vm.addr(deployerPk);
        curator = vm.addr(curatorPk);
        t0 = _a("token0");
        t1 = _a("token1");
        weth = _a("weth");
        vault = _a("demoVault");
    }

    function _amts(uint256 wethAmt, uint256 usdcAmt) internal view returns (uint256, uint256) {
        return t0 == weth ? (wethAmt, usdcAmt) : (usdcAmt, wethAmt);
    }

    function run() external {
        _load();
        (address oracle, address mv, address adapter) = _lending();
        (address hyp, address arrakisFactory) = _liquidityManagers();
        (address safe, address roles, address condition) = _zodiac();
        (address tranches, address hedge) = _classes();
        address legacy = _legacyPassport();
        vm.writeJson(vm.toString(MORPHO_BLUE), PATH, ".morphoBlue");
        vm.writeJson(vm.toString(oracle), PATH, ".collateralOracle");
        vm.writeJson(vm.toString(mv), PATH, ".morphoVault");
        vm.writeJson(vm.toString(adapter), PATH, ".morphoAdapter");
        vm.writeJson(vm.toString(hyp), PATH, ".gammaHypervisor");
        vm.writeJson(vm.toString(arrakisFactory), PATH, ".arrakisFactory");
        vm.writeJson(vm.toString(safe), PATH, ".curatorSafe");
        vm.writeJson(vm.toString(roles), PATH, ".zodiacRoles");
        vm.writeJson(vm.toString(condition), PATH, ".mandateRolesCondition");
        vm.writeJson(vm.toString(tranches), PATH, ".trancheManager");
        vm.writeJson(vm.toString(hedge), PATH, ".hedgeModule");
        vm.writeJson(vm.toString(legacy), PATH, ".legacyPassport");
        console2.log("extras written to", PATH);
    }

    function _lending() internal returns (address oracle, address mv, address adapter) {
        address usdc = _a("usdc");
        vm.startBroadcast(deployerPk);
        oracle = address(
            new CollateralOracle(
                ICollateralVault(vault), IPriceGuard(_a("priceGuard")), IQorvexRegistry(_a("registry")), ProtocolConfig(_a("config")), usdc, 500
            )
        );
        MarketParams memory mp = MarketParams(usdc, vault, oracle, address(0), 0.77e18);
        IMorpho(MORPHO_BLUE).createMarket(mp);
        LocalToken(usdc).mint(deployer, 2_000_000e6);
        IERC20(usdc).approve(MORPHO_BLUE, type(uint256).max);
        IMorpho(MORPHO_BLUE).supply(mp, 2_000_000e6, 0, deployer, "");
        // Morpho Vault V2 (pinned source; not deployed on Base Sepolia) routing tUSDC into the vault via the adapter
        address mvFactory = deployCode("VaultV2Factory.sol:VaultV2Factory");
        mv = IVaultV2FactoryL(mvFactory).createVaultV2(deployer, usdc, bytes32(0));
        adapter = address(
            new MorphoAdapter(
                mv,
                IAdapterQorvexVault(vault),
                IPriceGuard(_a("priceGuard")),
                IQorvexRegistry(_a("registry")),
                IPassportAttester(_a("passport")),
                ProtocolConfig(_a("config")),
                0,
                100
            )
        );
        IMorphoV2L(mv).setCurator(deployer);
        _curate(mv, abi.encodeCall(IMorphoV2L.setIsAllocator, (deployer, true)));
        _curate(mv, abi.encodeCall(IMorphoV2L.addAdapter, (adapter)));
        _curate(mv, abi.encodeCall(IMorphoV2L.increaseAbsoluteCap, (abi.encode("this", adapter), 1_000_000e6)));
        _curate(mv, abi.encodeCall(IMorphoV2L.increaseRelativeCap, (abi.encode("this", adapter), 1e18)));
        vm.stopBroadcast();
    }

    function _curate(address mv, bytes memory data) internal {
        IMorphoV2L(mv).submit(data);
        (bool ok,) = mv.call(data);
        require(ok, "morpho curate");
    }

    function _liquidityManagers() internal returns (address hyp, address af) {
        address v3f = _a("v3Factory");
        (, int24 tick,,,,,) = IV3SlotL(_a("v3Pool")).slot0();
        int24 c = tick / 10 * 10;
        vm.startBroadcast(deployerPk);
        address hf = _deployArtifact("test/fixtures/gamma/HypervisorFactory.json", abi.encode(v3f), _noLinks());
        hyp = IHypervisorFactoryL(hf).createHypervisor(t0, t1, 500, "Gamma tWETH-tUSDC", "gtWETH-tUSDC");
        IHypervisorL(hyp).setWhitelist(deployer);
        IERC20(t0).approve(hyp, type(uint256).max);
        IERC20(t1).approve(hyp, type(uint256).max);
        (uint256 a0, uint256 a1) = _amts(4 ether, 12_000e6);
        IHypervisorL(hyp).deposit(a0, a1, deployer, deployer, [uint256(0), 0, 0, 0]);
        IHypervisorL(hyp).rebalance(c - 600, c + 600, c - 1200, c - 10, deployer, [uint256(0), 0, 0, 0], [uint256(0), 0, 0, 0]);
        MigrationRouter(_a("migrationRouter")).setLpVault(hyp, MigrationRouter.LpVaultKind.GAMMA);

        Links memory l;
        l.from = new address[](3);
        l.to = new address[](3);
        l.from[0] = address(0xa22c1);
        l.from[1] = address(0xa22c2);
        l.from[2] = address(0xa22c3);
        l.to[0] = _deployArtifact("test/fixtures/arrakis/Pool.json", "", _noLinks());
        l.to[1] = _deployArtifact("test/fixtures/arrakis/Position.json", "", _noLinks());
        l.to[2] = _deployArtifact("test/fixtures/arrakis/Underlying.json", "", _noLinks());
        address impl = _deployArtifact("test/fixtures/arrakis/ArrakisV2.json", abi.encode(v3f), l);
        address beacon = _deployArtifact("test/fixtures/arrakis/ArrakisV2Beacon.json", abi.encode(impl, deployer), _noLinks());
        af = _deployArtifact("test/fixtures/arrakis/ArrakisV2Factory.json", abi.encode(beacon), _noLinks());
        IArrakisFactoryL(af).initialize(deployer);
        uint24[] memory tiers = new uint24[](1);
        tiers[0] = 500;
        (uint256 i0, uint256 i1) = _amts(1 ether, 3_000e6);
        IArrakisFactoryL(af).deployVault(ArrakisInitializePayloadL(tiers, t0, t1, deployer, i0, i1, deployer, new address[](0)), true);
        vm.stopBroadcast();
    }

    /// Second invocation: allowlist the Arrakis vault, seed it and deploy its liquidity (Arrakis mints are open,
    /// so testnet users can mint shares themselves and migrate them).
    function arrakisSetup() external {
        _load();
        address arrakis = IArrakisFactoryL(_a("arrakisFactory")).vaults(0, 1)[0];
        (, int24 tick,,,,,) = IV3SlotL(_a("v3Pool")).slot0();
        int24 c = tick / 10 * 10;
        vm.startBroadcast(deployerPk);
        MigrationRouter(_a("migrationRouter")).setLpVault(arrakis, MigrationRouter.LpVaultKind.ARRAKIS_V2);
        IERC20(t0).approve(arrakis, type(uint256).max);
        IERC20(t1).approve(arrakis, type(uint256).max);
        (uint256 p0, uint256 p1) = IArrakisL(arrakis).mint(3 ether, deployer);
        (uint160 sp,,,,,,) = IV3SlotL(_a("v3Pool")).slot0();
        uint128 liq = LiquidityAmounts.getLiquidityForAmounts(
            sp, TickMath.getSqrtPriceAtTick(c - 600), TickMath.getSqrtPriceAtTick(c + 600), p0 * 99 / 100, p1 * 99 / 100
        );
        ArrakisPositionLiquidityL[] memory mints = new ArrakisPositionLiquidityL[](1);
        mints[0] = ArrakisPositionLiquidityL(liq, ArrakisRangeL(c - 600, c + 600, 500));
        IArrakisL(arrakis).rebalance(
            ArrakisRebalanceL(new ArrakisPositionLiquidityL[](0), mints, ArrakisSwapPayloadL("", address(0), 0, 0, false), 0, 0, 0, 0)
        );
        vm.stopBroadcast();
        vm.writeJson(vm.toString(arrakis), PATH, ".arrakisVault");
    }

    function _zodiac() internal returns (address safe, address roles, address condition) {
        address op = vm.envOr("OPERATOR_ADDRESS", address(0));
        address[] memory owners = new address[](op == address(0) ? 1 : 2);
        owners[0] = curator;
        if (op != address(0)) owners[1] = op;
        vm.startBroadcast(deployerPk);
        bytes memory setup = abi.encodeCall(ISafeL.setup, (owners, 1, address(0), "", address(0), address(0), 0, address(0)));
        safe = ISafeFactoryL(SAFE_PROXY_FACTORY).createProxyWithNonce(SAFE_L2_SINGLETON, setup, uint256(keccak256(abi.encode(vault, "qorvex-curator-safe"))));
        roles = IModuleProxyFactory(MODULE_PROXY_FACTORY).deployModule(
            ROLES_MASTERCOPY, abi.encodeWithSignature("setUp(bytes)", abi.encode(safe, safe, safe)), uint256(uint160(safe))
        );
        condition = address(new MandateRolesCondition(IV3FactoryLike(_a("v3Factory")), INPMLike(_a("v3PositionManager"))));
        (uint256 a0, uint256 a1) = _amts(20 ether, 60_000e6);
        IERC20(t0).transfer(safe, a0);
        IERC20(t1).transfer(safe, a1);
        vm.stopBroadcast();
        vm.startBroadcast(curatorPk);
        bytes memory sig = abi.encodePacked(uint256(uint160(curator)), uint256(0), uint8(1));
        ISafeL(safe).execTransaction(safe, 0, abi.encodeCall(ISafeL.enableModule, (roles)), 0, 0, 0, 0, address(0), address(0), sig);
        vm.stopBroadcast();
    }

    function _classes() internal returns (address tranches, address hedge) {
        ShareClassFactory cf = ShareClassFactory(_a("classFactory"));
        vm.startBroadcast(deployerPk);
        tranches = address(cf.createTrancheManager(vault, 3000, 500));
        hedge = address(cf.createHedgeModule(vault, 2000, 500, 600));
        vm.stopBroadcast();
        QorvexRegistry reg = QorvexRegistry(_a("registry"));
        vm.startBroadcast(curatorPk);
        reg.setClassModule(vault, 1, tranches);
        reg.setClassModule(vault, 2, tranches);
        reg.setClassModule(vault, 3, tranches);
        reg.setClassModule(vault, 4, hedge);
        vm.stopBroadcast();
    }

    function _legacyPassport() internal returns (address p) {
        vm.startBroadcast(deployerPk);
        ISchemaRegistry sr2 = ISchemaRegistry(deployCode("SchemaRegistry.sol:SchemaRegistry"));
        IEAS eas2 = IEAS(deployCode("EAS.sol:EAS", abi.encode(sr2)));
        PassportAttester pa =
            new PassportAttester(deployer, eas2, sr2, IQorvexRegistry(_a("registry")), PassportAttester(_a("passport")).defaultTiers());
        pa.setWriter(deployer, true);
        address subject = address(uint160(uint256(keccak256("qorvex/legacy-vault"))));
        int16[12] memory moves = [int16(42), 35, -18, 51, 27, -40, 33, 46, 12, -9, 38, 29];
        uint256 e = 1e18;
        uint256 peak = e;
        for (uint256 i; i < 12; ++i) {
            uint256 next = moves[i] >= 0 ? e * (10_000 + uint16(moves[i])) / 10_000 : e * (10_000 - uint16(-moves[i])) / 10_000;
            if (next > peak) peak = next;
            pa.attestExternal(
                curator,
                subject,
                uint64(i + 1),
                IPassportAttester.EpochStats({
                    epoch: uint64(i + 1),
                    alphaIndex: next,
                    epochReturnBps: int256(moves[i]),
                    maxDrawdownBps: (peak - next) * 10_000 / peak,
                    rebalanceCount: 3,
                    intentRejections: 0,
                    tvl: 750_000e6 + i * 25_000e6
                })
            );
            e = next;
        }
        p = address(pa);
        vm.stopBroadcast();
    }
}
