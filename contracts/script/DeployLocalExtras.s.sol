// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {IEAS} from "@eas/IEAS.sol";
import {ISchemaRegistry} from "@eas/ISchemaRegistry.sol";
import {MarketParams, IMorpho} from "@morpho-blue/interfaces/IMorpho.sol";

import {LocalIntegrations, SingletonFactory} from "./lib/LocalIntegrations.sol";
import {PassportAttester} from "../src/PassportAttester.sol";
import {IPassportAttester, IQorvexRegistry, IPriceGuard} from "../src/interfaces/IQorvex.sol";
import {QorvexRegistry} from "../src/QorvexRegistry.sol";
import {ProtocolConfig} from "../src/governance/ProtocolConfig.sol";
import {ShareClassFactory} from "../src/classes/ShareClassFactory.sol";
import {CollateralOracle, ICollateralVault} from "../src/lending/CollateralOracle.sol";
import {MigrationRouter} from "../src/migration/MigrationRouter.sol";
import {MandateRolesCondition, IV3FactoryLike, INPMLike} from "../src/zodiac/MandateRolesCondition.sol";

interface IV3SlotL {
    function slot0() external view returns (uint160, int24, uint16, uint16, uint16, uint8, bool);
}

interface IHypervisorFactoryL {
    function createHypervisor(address, address, uint24, string memory, string memory) external returns (address);
}

interface IHypervisorL {
    function setWhitelist(address) external;
    function deposit(uint256, uint256, address, address, uint256[4] memory) external returns (uint256);
    function rebalance(int24, int24, int24, int24, address, uint256[4] memory, uint256[4] memory) external;
}

struct ArrakisRangeL {
    int24 lowerTick;
    int24 upperTick;
    uint24 feeTier;
}

struct ArrakisPositionLiquidityL {
    uint128 liquidity;
    ArrakisRangeL range;
}

struct ArrakisSwapPayloadL {
    bytes payload;
    address router;
    uint256 amountIn;
    uint256 expectedMinReturn;
    bool zeroForOne;
}

struct ArrakisRebalanceL {
    ArrakisPositionLiquidityL[] burns;
    ArrakisPositionLiquidityL[] mints;
    ArrakisSwapPayloadL swap;
    uint256 minBurn0;
    uint256 minBurn1;
    uint256 minDeposit0;
    uint256 minDeposit1;
}

struct ArrakisInitializePayloadL {
    uint24[] feeTiers;
    address token0;
    address token1;
    address owner;
    uint256 init0;
    uint256 init1;
    address manager;
    address[] routers;
}

interface IArrakisFactoryL {
    function initialize(address) external;
    function deployVault(ArrakisInitializePayloadL calldata, bool) external returns (address);
    function vaults(uint256, uint256) external view returns (address[] memory);
}

interface IArrakisL {
    function mint(uint256, address) external returns (uint256, uint256);
    function rebalance(ArrakisRebalanceL calldata) external;
}

interface ISafeL {
    function setup(address[] calldata, uint256, address, bytes calldata, address, address, uint256, address) external;
    function execTransaction(
        address,
        uint256,
        bytes calldata,
        uint8,
        uint256,
        uint256,
        uint256,
        address,
        address,
        bytes calldata
    ) external payable returns (bool);
    function enableModule(address) external;
}

interface ISafeFactoryL {
    function createProxyWithNonce(address, bytes memory, uint256) external returns (address);
}

/// @notice Adds the release 3/4 demo integrations to a local deployment (run after DeployLocal):
/// Morpho Blue market against vault shares (CollateralOracle), Gamma Hypervisor and Arrakis V2 vaults holding
/// depositor liquidity to migrate, a curator Safe with Zodiac Roles v2.1 and the MandateRolesCondition, share-class
/// modules (tranches, verified senior, hedged) on the demo vault, and a second passport deployment with a seeded
/// epoch history standing in for Qorvex on another chain (the source of the Brevis track-record import).
///
/// Run: forge script script/DeployLocalExtras.s.sol --rpc-url http://127.0.0.1:8545 --broadcast
contract DeployLocalExtras is LocalIntegrations {
    string internal constant MNEMONIC = "test test test test test test test test test test test junk";
    string internal constant PATH = "deployments/local.json";

    string internal json;
    uint256 internal deployerPk;
    uint256 internal curatorPk;
    uint256 internal alicePk;
    address internal deployer;
    address internal curator;
    address internal alice;
    address internal t0;
    address internal t1;
    address internal weth;
    address internal vault;

    function _a(string memory k) internal view returns (address) {
        return vm.parseJsonAddress(json, string.concat(".", k));
    }

    function _load() internal {
        json = vm.readFile(PATH);
        deployerPk = vm.deriveKey(MNEMONIC, 0);
        curatorPk = vm.deriveKey(MNEMONIC, 1);
        alicePk = vm.deriveKey(MNEMONIC, 4);
        deployer = vm.addr(deployerPk);
        curator = vm.addr(curatorPk);
        alice = vm.addr(alicePk);
        t0 = _a("token0");
        t1 = _a("token1");
        weth = _a("weth");
        vault = _a("demoVault");
    }

    function run() external {
        _load();
        (address morpho, address oracle) = _lending();
        (address hyp, address arrakisFactory) = _liquidityManagers();
        (address safe, address roles, address condition) = _zodiac();
        (address tranches, address hedge) = _classes();
        address legacy = _legacyPassport();

        vm.writeJson(vm.toString(morpho), PATH, ".morphoBlue");
        vm.writeJson(vm.toString(oracle), PATH, ".collateralOracle");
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

    function _wethIs0() internal view returns (bool) {
        return t0 == weth;
    }

    function _amts(uint256 wethAmt, uint256 usdcAmt) internal view returns (uint256, uint256) {
        return _wethIs0() ? (wethAmt, usdcAmt) : (usdcAmt, wethAmt);
    }

    /// Morpho Blue market lending USDC against vault shares priced by the CollateralOracle (5% haircut, 77% LLTV).
    function _lending() internal returns (address morpho, address oracle) {
        address usdc = _a("usdc");
        vm.startBroadcast(deployerPk);
        morpho = deployCode("Morpho.sol:Morpho", abi.encode(deployer));
        oracle = address(
            new CollateralOracle(
                ICollateralVault(vault),
                IPriceGuard(_a("priceGuard")),
                IQorvexRegistry(_a("registry")),
                ProtocolConfig(_a("config")),
                usdc,
                500
            )
        );
        IMorpho(morpho).enableIrm(address(0));
        IMorpho(morpho).enableLltv(0.77e18);
        MarketParams memory mp = MarketParams(usdc, vault, oracle, address(0), 0.77e18);
        IMorpho(morpho).createMarket(mp);
        IERC20(usdc).approve(morpho, type(uint256).max);
        IMorpho(morpho).supply(mp, 2_000_000e6, 0, deployer, "");
        vm.stopBroadcast();
    }

    /// Gamma Hypervisor on the v3 pool holding Alice's liquidity, and an Arrakis V2 factory + vault (migration
    /// sources). The Arrakis vault address depends on block.number (its CREATE2 salt), so its setup runs in a
    /// second invocation that reads the real address from the factory: `--sig "arrakisSetup()"`.
    function _liquidityManagers() internal returns (address hyp, address af) {
        address v3f = _a("v3Factory");
        (, int24 tick,,,,,) = IV3SlotL(_a("v3Pool")).slot0();
        int24 c = tick / 10 * 10;
        MigrationRouter router = MigrationRouter(_a("migrationRouter"));

        vm.startBroadcast(deployerPk);
        address hf = deployCode("test/fixtures/gamma/HypervisorFactory.json", abi.encode(v3f));
        hyp = IHypervisorFactoryL(hf).createHypervisor(t0, t1, 500, "Gamma WETH-USDC", "gWETH-USDC");
        IHypervisorL(hyp).setWhitelist(alice);
        _placeLibrary("test/fixtures/arrakis/Pool.json", address(0xa22c1));
        _placeLibrary("test/fixtures/arrakis/Position.json", address(0xa22c2));
        _placeLibrary("test/fixtures/arrakis/Underlying.json", address(0xa22c3));
        address impl = deployCode("test/fixtures/arrakis/ArrakisV2.json", abi.encode(v3f));
        address beacon = deployCode("test/fixtures/arrakis/ArrakisV2Beacon.json", abi.encode(impl, deployer));
        af = deployCode("test/fixtures/arrakis/ArrakisV2Factory.json", abi.encode(beacon));
        IArrakisFactoryL(af).initialize(deployer);
        uint24[] memory tiers = new uint24[](1);
        tiers[0] = 500;
        (uint256 i0, uint256 i1) = _amts(1 ether, 3_000e6);
        IArrakisFactoryL(af).deployVault(ArrakisInitializePayloadL(tiers, t0, t1, deployer, i0, i1, deployer, new address[](0)), true);
        router.setLpVault(hyp, MigrationRouter.LpVaultKind.GAMMA);
        vm.stopBroadcast();

        vm.startBroadcast(alicePk);
        IERC20(t0).approve(hyp, type(uint256).max);
        IERC20(t1).approve(hyp, type(uint256).max);
        (uint256 a0, uint256 a1) = _amts(4 ether, 12_000e6);
        IHypervisorL(hyp).deposit(a0, a1, alice, alice, [uint256(0), 0, 0, 0]);
        vm.stopBroadcast();

        // Gamma's manager deploys the deposit into a range around spot
        vm.startBroadcast(deployerPk);
        IHypervisorL(hyp).rebalance(c - 600, c + 600, c - 1200, c - 10, deployer, [uint256(0), 0, 0, 0], [uint256(0), 0, 0, 0]);
        vm.stopBroadcast();
    }

    /// Second invocation: allowlist the Arrakis vault in the migration router, Alice deposits, the manager deploys it.
    function arrakisSetup() external {
        _load();
        address arrakis = IArrakisFactoryL(_a("arrakisFactory")).vaults(0, 1)[0];
        (, int24 tick,,,,,) = IV3SlotL(_a("v3Pool")).slot0();
        int24 c = tick / 10 * 10;
        vm.startBroadcast(deployerPk);
        MigrationRouter(_a("migrationRouter")).setLpVault(arrakis, MigrationRouter.LpVaultKind.ARRAKIS_V2);
        vm.stopBroadcast();
        vm.startBroadcast(alicePk);
        IERC20(t0).approve(arrakis, type(uint256).max);
        IERC20(t1).approve(arrakis, type(uint256).max);
        (uint256 p0, uint256 p1) = IArrakisL(arrakis).mint(3 ether, alice);
        vm.stopBroadcast();
        vm.startBroadcast(deployerPk);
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

    /// Curator Safe 1.3.0 with Zodiac Roles v2.1.1 enabled; the policy itself is compiled from the mandate and applied
    /// from the app (Curator → Zodiac).
    function _zodiac() internal returns (address safe, address roles, address condition) {
        vm.startBroadcast(deployerPk);
        _placeCode(SINGLETON_FACTORY, address(new SingletonFactory()).code);
        _placeLibrary("test/fixtures/zodiac/Integrity.json", address(0xa33c1));
        _placeLibrary("test/fixtures/zodiac/Packer.json", address(0xa33c2));
        address singleton = deployCode("test/fixtures/zodiac/GnosisSafe.json");
        address sf = deployCode("test/fixtures/zodiac/GnosisSafeProxyFactory.json");
        address[] memory owners = new address[](1);
        owners[0] = curator;
        bytes memory setup = abi.encodeCall(ISafeL.setup, (owners, 1, address(0), "", address(0), address(0), 0, address(0)));
        safe = ISafeFactoryL(sf).createProxyWithNonce(singleton, setup, 1);
        roles = deployCode("test/fixtures/zodiac/Roles.json", abi.encode(safe, safe, safe));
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

    /// Senior/junior/verified-senior tranches and the Panoptic-hedged class on the demo vault.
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

    /// A second passport deployment (its own EAS) with 12 epochs of the curator's history, written through the open
    /// passport standard: the local stand-in for Qorvex on another chain, which the Brevis import proves.
    function _legacyPassport() internal returns (address p) {
        vm.startBroadcast(deployerPk);
        ISchemaRegistry sr2 = ISchemaRegistry(deployCode("SchemaRegistry.sol:SchemaRegistry"));
        IEAS eas2 = IEAS(deployCode("EAS.sol:EAS", abi.encode(sr2)));
        PassportAttester pa =
            new PassportAttester(deployer, eas2, sr2, IQorvexRegistry(_a("registry")), PassportAttester(_a("passport")).defaultTiers());
        pa.setWriter(deployer, true);
        address subject = address(uint160(uint256(keccak256("qorvex/legacy-vault"))));
        int16[12] memory moves = [int16(42), 35, -18, 51, 27, -40, 33, 46, 12, -9, 38, 29]; // bps per epoch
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
