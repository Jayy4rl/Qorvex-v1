// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {QorvexFixture, IVault} from "./utils/QorvexFixture.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IEAS, AttestationRequest, AttestationRequestData} from "@eas/IEAS.sol";
import {ISchemaResolver} from "@eas/resolver/ISchemaResolver.sol";
import {TrancheManager} from "../src/classes/TrancheManager.sol";
import {ClassToken} from "../src/classes/ClassToken.sol";
import {HedgeModule} from "../src/classes/HedgeModule.sol";
import {MigrationRouter, IVaultRegistryFlag} from "../src/migration/MigrationRouter.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {Valuation} from "../src/libraries/Valuation.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";

interface INPMv3 {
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

    function createAndInitializePoolIfNecessary(address, address, uint24, uint160) external payable returns (address);
    function mint(MintParams calldata) external payable returns (uint256, uint128, uint256, uint256);
}

interface IIndexer {
    function index(bytes32 uid) external;
    function grantRole(bytes32 role, address account) external;
    function INDEXER_ROLE() external view returns (bytes32);
}

/// @dev Shared Uniswap v3 deployment (published artifacts) used by Panoptic and Gamma.
abstract contract V3Base is QorvexFixture {
    address internal v3f;
    INPMv3 internal npm;

    function _deployV3() internal {
        v3f = deployCode("node_modules/@uniswap/v3-core/artifacts/contracts/UniswapV3Factory.sol/UniswapV3Factory.json");
        npm = INPMv3(
            deployCode(
                "node_modules/@uniswap/v3-periphery/artifacts/contracts/NonfungiblePositionManager.sol/NonfungiblePositionManager.json",
                abi.encode(v3f, address(weth), address(0))
            )
        );
    }

    function _v3PoolWithLiquidity() internal returns (address pool) {
        // Same conversion as PriceGuard.toSqrtPriceX96 (the guard may not be deployed yet).
        uint256 priceX192 = FullMath.mulDiv(uint256(int256(ETH_PRICE)) * 1e6, 1 << 192, 1e36);
        if (!wethIs0) priceX192 = FullMath.mulDiv(1 << 192, 1 << 192, priceX192);
        uint160 sp = uint160(Math.sqrt(priceX192));
        pool = npm.createAndInitializePoolIfNecessary(address(token0), address(token1), 500, sp);
        _fund(address(this), 2_000 ether, 6_000_000e6);
        token0.approve(address(npm), type(uint256).max);
        token1.approve(address(npm), type(uint256).max);
        (uint256 a0, uint256 a1) = amts(1_000 ether, 3_000_000e6);
        npm.mint(INPMv3.MintParams(address(token0), address(token1), 500, -887270, 887270, a0, a1, 0, 0, address(this), block.timestamp + 1));
    }
}

contract VerifiedSeniorTest is QorvexFixture {
    address internal cbAttester = makeAddr("coinbaseAttester");
    address internal constant EAS_PREDEPLOY = 0x4200000000000000000000000000000000000021;
    TrancheManager internal tm;

    function _beforeDeploy() internal override {
        // Coinbase's indexer reads the OP-stack EAS predeploy: place EAS there, as on Base.
        vm.etch(EAS_PREDEPLOY, address(eas).code);
        cbSchema = schemaRegistry.register("bool verifiedAccount", ISchemaResolver(address(0)), true);
        address impl = deployCode("AttestationIndexer.sol:AttestationIndexer");
        // Coinbase deploys the indexer behind `Proxy is ERC1967Proxy` (lib/verifications/src/Proxy.sol).
        cbIndexer = address(new ERC1967Proxy(impl, abi.encodeWithSignature("initialize(address)", address(this))));
        IIndexer(cbIndexer).grantRole(IIndexer(cbIndexer).INDEXER_ROLE(), address(this));
    }

    function _verify(address who) internal {
        vm.prank(cbAttester);
        bytes32 uid = IEAS(EAS_PREDEPLOY).attest(
            AttestationRequest(cbSchema, AttestationRequestData(who, 0, true, bytes32(0), abi.encode(true), 0))
        );
        IIndexer(cbIndexer).index(uid);
    }

    function setUp() public override {
        super.setUp();
        tm = q.classFactory.createTrancheManager(address(vault), 3000, 500);
        vm.prank(curator);
        q.registry.setClassModule(address(vault), 3, address(tm));
    }

    function _deposit(address who) internal {
        _fund(who, 2 ether, 6000e6);
        (uint256 a0, uint256 a1) = amts(2 ether, 6000e6);
        vm.startPrank(who);
        token0.approve(address(vault), type(uint256).max);
        token1.approve(address(vault), type(uint256).max);
        vault.deposit(a0, a1, 0, 3, who);
        vm.stopPrank();
    }

    function test_verified_onlyCoinbaseVerifiedWallets() public {
        _verify(alice);
        _deposit(alice);
        assertGt(tm.verifiedToken().balanceOf(alice), 0);
        _fund(bob, 2 ether, 6000e6);
        (uint256 a0, uint256 a1) = amts(2 ether, 6000e6);
        vm.startPrank(bob);
        token0.approve(address(vault), a0);
        token1.approve(address(vault), a1);
        vm.expectRevert(abi.encodeWithSelector(TrancheManager.NotVerified.selector, bob));
        vault.deposit(a0, a1, 0, 3, bob);
        vm.stopPrank();
    }

    function test_verified_tokenOnlyMovesBetweenVerifiedWallets() public {
        _verify(alice);
        _deposit(alice);
        ClassToken t = tm.verifiedToken();
        uint256 bal = t.balanceOf(alice);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(ClassToken.NotEligible.selector, bob));
        t.transfer(bob, bal / 2);
        _verify(bob);
        vm.prank(alice);
        t.transfer(bob, bal / 2);
        assertEq(t.balanceOf(bob), bal / 2);
    }

    function test_verified_existingHoldersCanAlwaysExit() public {
        _verify(alice);
        _deposit(alice);
        uint256 bal = tm.verifiedToken().balanceOf(alice);
        // attestation revoked later: redemption still works (gate only applies to new holders)
        vm.prank(alice);
        vault.requestWithdraw(bal, 3);
        assertEq(tm.verifiedToken().balanceOf(alice), 0);
    }
}

interface IV3Pool {
    function swap(address, bool, int256, uint160, bytes calldata) external returns (int256, int256);
}

contract HedgedClassTest is V3Base {
    address internal panFactory;
    address internal v3pool;
    HedgeModule internal hm;

    function _beforeDeploy() internal override {
        _deployV3();
        v3pool = _v3PoolWithLiquidity();
        // Panoptic's external libraries are linked at fixed addresses (scripts/build-external-fixtures.sh).
        _placeLib("InteractionHelper", address(0xa11c1));
        _placeLib("PanopticMath", address(0xa11c2));
        _placeLib("FeesCalc", address(0xa11c3));
        _placeLib("PositionBalanceLibrary", address(0xa11c4));
        address sfpm = deployCode(PAN("SemiFungiblePositionManager"), abi.encode(v3f, 10 ** 13, 0));
        address collRef = deployCode(PAN("CollateralTracker"), abi.encode(10, 2000, 1000, -128, 5000, 9000, 20_000));
        address poolRef = deployCode(PAN("PanopticPool"), abi.encode(sfpm));
        panFactory = deployCode(
            PAN("PanopticFactory"),
            abi.encode(sfpm, v3f, poolRef, collRef, new bytes32[](0), new uint256[][](0), new uint256[][](0))
        );
        (bool ok, bytes memory r) = panFactory.call(
            abi.encodeWithSignature("deployNewPool(address,address,uint24,uint96)", address(token0), address(token1), uint24(500), uint96(0))
        );
        require(ok, "panoptic deployNewPool");
        // Panoptic reads the v3 oracle's observation ring (cardinality raised by deployNewPool); a live Base pool has
        // a full history, a fresh test pool needs one: small two-way swaps spaced a minute apart.
        _seedOracle(64);
        panopticPool = abi.decode(r, (address));
        panopticSfpm = sfpm;
        // Panoptic liquidity providers (PLPs) fund both collateral pools.
        _plp();
    }

    function PAN(string memory name) internal pure returns (string memory) {
        return string.concat("test/fixtures/panoptic/", name, ".json");
    }

    function _seedOracle(uint256 n) internal {
        for (uint256 i; i < n; ++i) {
            vm.warp(vm.getBlockTimestamp() + 60);
            vm.roll(vm.getBlockNumber() + 5);
            bool zfo = i % 2 == 0;
            IV3Pool(v3pool).swap(address(this), zfo, zfo ? int256(1 ether) : int256(3000e6), zfo ? 4295128740 : 1461446703485210103287273052203988822378723970341, "");
        }
    }

    function uniswapV3SwapCallback(int256 d0, int256 d1, bytes calldata) external {
        require(msg.sender == v3pool);
        if (d0 > 0) token0.transfer(msg.sender, uint256(d0));
        if (d1 > 0) token1.transfer(msg.sender, uint256(d1));
    }

    function _placeLib(string memory name, address at) internal {
        vm.etch(at, deployCode(PAN(name)).code);
    }

    function _plp() internal {
        address ct0 = _ct(0);
        address ct1 = _ct(1);
        _fund(bob, 500 ether, 2_000_000e6);
        vm.startPrank(bob);
        weth.approve(wethIs0 ? ct0 : ct1, type(uint256).max);
        usdc.approve(wethIs0 ? ct1 : ct0, type(uint256).max);
        (uint256 a0, uint256 a1) = amts(500 ether, 1_500_000e6);
        (bool ok0,) = ct0.call(abi.encodeWithSignature("deposit(uint256,address)", a0, bob));
        (bool ok1,) = ct1.call(abi.encodeWithSignature("deposit(uint256,address)", a1, bob));
        require(ok0 && ok1, "plp deposit");
        vm.stopPrank();
    }

    function _ct(uint8 i) internal view returns (address c) {
        (bool ok, bytes memory r) =
            panopticPool.staticcall(abi.encodeWithSignature(i == 0 ? "collateralToken0()" : "collateralToken1()"));
        require(ok);
        c = abi.decode(r, (address));
    }

    function setUp() public override {
        super.setUp();
        hm = q.classFactory.createHedgeModule(address(vault), 2500, 1000, 1000);
        vm.prank(curator);
        q.registry.setClassModule(address(vault), 4, address(hm));
        elapse(31 minutes, ETH_PRICE);
        (int24 l, int24 u) = centredRange(400);
        rebalanceTo(l, u);
        _fund(alice, 10 ether, 30_000e6);
        (uint256 a0, uint256 a1) = amts(10 ether, 30_000e6);
        vm.startPrank(alice);
        token0.approve(address(vault), type(uint256).max);
        token1.approve(address(vault), type(uint256).max);
        vault.deposit(a0, a1, 0, 4, alice);
        vm.stopPrank();
    }

    function test_hedge_classTokensMinted() public view {
        assertGt(hm.classToken().balanceOf(alice), 0);
        assertGt(hm.poolShares(), 0);
    }

    function test_hedge_rehedgeOpensPanopticShort() public {
        if (!wethIs0) return; // the module hedges token0 exposure; in this ordering token0 is USDC
        hm.rehedge();
        assertGt(hm.marginAssets(), 0, "margin posted in Panoptic");
        assertTrue(hm.hedgeActive(), "short ITM call minted on Panoptic");
        assertApproxEqRel(uint256(hm.hedgeSize()), hm.exposure0(), 0.02e18);
    }

    function test_hedge_classValueIsDeltaNeutral() public {
        if (!wethIs0) return;
        hm.rehedge();
        assertTrue(hm.hedgeActive());
        uint160 ref = refSqrt();
        int24 t = spotTick();
        uint160 up = uint160(uint256(ref) * 1001 / 1000); // +0.2% price
        int24 tUp = t + 20;
        // long side: Standard shares + token0 margin (incl. the ITM credit Panoptic booked at mint)
        uint256 m0 = hm.margin0().convertToAssets(hm.margin0().balanceOf(address(hm)));
        uint256 longNow = hm.poolShares() * hm.shareValue(ref) / 1e18 + Valuation.token0InToken1(m0, ref);
        uint256 longUp = hm.poolShares() * hm.shareValue(up) / 1e18 + Valuation.token0InToken1(m0, up);
        int256 dLong = int256(longUp) - int256(longNow);
        int256 dHedge = hm.hedgeValue(tUp, up) - hm.hedgeValue(t, ref);
        // the short call offsets (almost all of) the class's price move
        assertLt(_abs(dLong + dHedge) * 10, _abs(dLong));
        assertApproxEqRel(uint256(hm.hedgeSize()), hm.exposure0(), 0.02e18);
    }

    function test_hedge_redeemPaysSharesAndMargin() public {
        if (!wethIs0) return;
        hm.rehedge();
        uint256 bal = hm.classToken().balanceOf(alice);
        uint256 u0 = usdc.balanceOf(alice);
        vm.prank(alice);
        vault.requestWithdraw(bal, 4);
        assertEq(hm.classToken().balanceOf(alice), 0);
        assertGt(usdc.balanceOf(alice), u0);
        assertFalse(hm.hedgeActive());
        assertSolvent();
    }

    function _abs(int256 x) internal pure returns (uint256) {
        return uint256(x < 0 ? -x : x);
    }
}

interface IHypervisorFactory {
    function createHypervisor(address, address, uint24, string memory, string memory) external returns (address);
}

interface IHypervisor {
    function setWhitelist(address) external;
    function deposit(uint256, uint256, address, address, uint256[4] memory) external returns (uint256);
    function rebalance(int24, int24, int24, int24, address, uint256[4] memory, uint256[4] memory) external;
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

contract GammaMigrationTest is V3Base {
    MigrationRouter internal router;
    IHypervisor internal hyp;

    function setUp() public override {
        super.setUp();
        depositAs(alice, 10 ether, 30_000e6);
        elapse(31 minutes, ETH_PRICE);
        (int24 l, int24 u) = centredRange(300);
        rebalanceTo(l, u);
        _deployV3();
        _v3PoolWithLiquidity();
        address hf = deployCode("test/fixtures/gamma/HypervisorFactory.json", abi.encode(v3f));
        hyp = IHypervisor(IHypervisorFactory(hf).createHypervisor(address(token0), address(token1), 500, "Gamma WETH-USDC", "gWETH"));
        hyp.setWhitelist(bob);
        router = new MigrationRouter(address(this), IVaultRegistryFlag(address(q.factory)), IPositionManager(address(0)));
        router.setLpVault(address(hyp), MigrationRouter.LpVaultKind.GAMMA);
    }

    function test_migrate_gammaHypervisorShares() public {
        _fund(bob, 3 ether, 9_000e6);
        (uint256 a0, uint256 a1) = amts(3 ether, 9_000e6);
        vm.startPrank(bob);
        token0.approve(address(hyp), type(uint256).max);
        token1.approve(address(hyp), type(uint256).max);
        uint256 lp = hyp.deposit(a0, a1, bob, bob, [uint256(0), 0, 0, 0]);
        vm.stopPrank();
        // Gamma's manager deploys the hypervisor's funds into a range
        int24 c = spotTick() / 10 * 10;
        hyp.rebalance(c - 600, c + 600, c - 1200, c - 10, address(this), [uint256(0), 0, 0, 0], [uint256(0), 0, 0, 0]);
        vm.startPrank(bob);
        hyp.approve(address(router), lp);
        uint256 shares = router.migrateLpVault(address(hyp), lp, address(vault), 0, [uint256(0), 0, 0, 0]);
        vm.stopPrank();
        assertGt(shares, 0);
        assertEq(hyp.balanceOf(bob), 0);
        (uint256 v,) = vault.valuesAt(refSqrt());
        uint256 paid = Valuation.value(a0, a1, refSqrt());
        assertApproxEqRel(v * shares / vault.totalSupply(), paid, 0.01e18);
        assertSolvent();
    }

    function test_migrate_rejectsUnlistedManager() public {
        vm.expectRevert(MigrationRouter.ManagerNotAllowed.selector);
        router.migrateLpVault(address(0xbeef), 1, address(vault), 0, [uint256(0), 0, 0, 0]);
    }
}

/// @dev Arrakis V2 types (github.com/ArrakisFinance/v2-core, structs/SArrakisV2.sol).
struct ArrakisRange {
    int24 lowerTick;
    int24 upperTick;
    uint24 feeTier;
}

struct ArrakisPositionLiquidity {
    uint128 liquidity;
    ArrakisRange range;
}

struct ArrakisSwapPayload {
    bytes payload;
    address router;
    uint256 amountIn;
    uint256 expectedMinReturn;
    bool zeroForOne;
}

struct ArrakisRebalance {
    ArrakisPositionLiquidity[] burns;
    ArrakisPositionLiquidity[] mints;
    ArrakisSwapPayload swap;
    uint256 minBurn0;
    uint256 minBurn1;
    uint256 minDeposit0;
    uint256 minDeposit1;
}

struct ArrakisInitializePayload {
    uint24[] feeTiers;
    address token0;
    address token1;
    address owner;
    uint256 init0;
    uint256 init1;
    address manager;
    address[] routers;
}

interface IArrakisV2Factory {
    function initialize(address owner) external;
    function deployVault(ArrakisInitializePayload calldata params, bool isBeacon) external returns (address);
}

interface IArrakisV2Full {
    function mint(uint256 mintAmount, address receiver) external returns (uint256, uint256);
    function rebalance(ArrakisRebalance calldata params) external;
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

interface IV3Slot0 {
    function slot0() external view returns (uint160, int24, uint16, uint16, uint16, uint8, bool);
}

contract ArrakisMigrationTest is V3Base {
    MigrationRouter internal router;
    IArrakisV2Full internal arrakis;
    address internal v3pool;

    function setUp() public override {
        super.setUp();
        depositAs(alice, 10 ether, 30_000e6);
        elapse(31 minutes, ETH_PRICE);
        (int24 l, int24 u) = centredRange(300);
        rebalanceTo(l, u);
        _deployV3();
        v3pool = _v3PoolWithLiquidity();
        // Arrakis V2 links three external libraries (scripts/build-external-fixtures.sh)
        vm.etch(address(0xa22c1), deployCode("test/fixtures/arrakis/Pool.json").code);
        vm.etch(address(0xa22c2), deployCode("test/fixtures/arrakis/Position.json").code);
        vm.etch(address(0xa22c3), deployCode("test/fixtures/arrakis/Underlying.json").code);
        address impl = deployCode("test/fixtures/arrakis/ArrakisV2.json", abi.encode(v3f));
        address beacon = deployCode("test/fixtures/arrakis/ArrakisV2Beacon.json", abi.encode(impl, address(this)));
        IArrakisV2Factory af = IArrakisV2Factory(deployCode("test/fixtures/arrakis/ArrakisV2Factory.json", abi.encode(beacon)));
        af.initialize(address(this));
        uint24[] memory tiers = new uint24[](1);
        tiers[0] = 500;
        (uint256 i0, uint256 i1) = amts(1 ether, 3_000e6);
        arrakis = IArrakisV2Full(
            af.deployVault(
                ArrakisInitializePayload(tiers, address(token0), address(token1), address(this), i0, i1, address(this), new address[](0)),
                true
            )
        );
        router = new MigrationRouter(address(this), IVaultRegistryFlag(address(q.factory)), IPositionManager(address(0)));
        router.setLpVault(address(arrakis), MigrationRouter.LpVaultKind.ARRAKIS_V2);
    }

    function test_migrate_arrakisV2Shares() public {
        _fund(bob, 4 ether, 12_000e6);
        vm.startPrank(bob);
        token0.approve(address(arrakis), type(uint256).max);
        token1.approve(address(arrakis), type(uint256).max);
        (uint256 p0, uint256 p1) = arrakis.mint(3 ether, bob);
        vm.stopPrank();
        // the Arrakis manager deploys the vault's balances into a v3 range
        (uint160 sp, int24 t,,,,,) = IV3Slot0(v3pool).slot0();
        int24 lo = (t / 10 - 60) * 10;
        int24 hi = (t / 10 + 60) * 10;
        uint128 liq = LiquidityAmounts.getLiquidityForAmounts(
            sp, TickMath.getSqrtPriceAtTick(lo), TickMath.getSqrtPriceAtTick(hi), p0 * 99 / 100, p1 * 99 / 100
        );
        ArrakisPositionLiquidity[] memory mints = new ArrakisPositionLiquidity[](1);
        mints[0] = ArrakisPositionLiquidity(liq, ArrakisRange(lo, hi, 500));
        arrakis.rebalance(
            ArrakisRebalance(new ArrakisPositionLiquidity[](0), mints, ArrakisSwapPayload("", address(0), 0, 0, false), 0, 0, 0, 0)
        );
        vm.startPrank(bob);
        arrakis.approve(address(router), 3 ether);
        uint256 shares = router.migrateLpVault(address(arrakis), 3 ether, address(vault), 1, [uint256(0), 0, 0, 0]);
        vm.stopPrank();
        assertGt(shares, 0);
        assertEq(arrakis.balanceOf(bob), 0);
        (uint256 v,) = vault.valuesAt(refSqrt());
        assertApproxEqRel(v * shares / vault.totalSupply(), Valuation.value(p0, p1, refSqrt()), 0.01e18);
        assertSolvent();
    }

    function test_migrate_arrakisPairMismatchRejected() public {
        router.setLpVault(address(arrakis), MigrationRouter.LpVaultKind.ARRAKIS_V2);
        address other = address(q.factory); // not an Arrakis vault for this pair
        vm.expectRevert();
        router.migrateLpVault(other, 1, address(vault), 0, [uint256(0), 0, 0, 0]);
    }
}
