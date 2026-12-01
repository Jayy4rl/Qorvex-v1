// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {QorvexFixture, IVault} from "./utils/QorvexFixture.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {IAllowanceTransfer} from "permit2/src/interfaces/IAllowanceTransfer.sol";
import {PositionManager} from "@uniswap/v4-periphery/src/PositionManager.sol";
import {IPositionDescriptor} from "@uniswap/v4-periphery/src/interfaces/IPositionDescriptor.sol";
import {IWETH9} from "@uniswap/v4-periphery/src/interfaces/external/IWETH9.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";
import {IReactive} from "@reactive/interfaces/IReactive.sol";

import {MorphoAdapter, IAdapterQorvexVault} from "../src/adapters/MorphoAdapter.sol";
import {MigrationRouter, IVaultRegistryFlag} from "../src/migration/MigrationRouter.sol";
import {QorvexReactive} from "../src/reactive/QorvexReactive.sol";
import {QorvexCallback, ICallbackSentinel} from "../src/reactive/QorvexCallback.sol";
import {IPriceGuard, IQorvexRegistry, IPassportAttester} from "../src/interfaces/IQorvex.sol";
import {RebalanceIntent} from "../src/libraries/Types.sol";
import {Valuation} from "../src/libraries/Valuation.sol";

interface IMorphoV2 {
    function setCurator(address) external;
    function submit(bytes calldata) external;
    function setIsAllocator(address, bool) external;
    function addAdapter(address) external;
    function increaseAbsoluteCap(bytes memory, uint256) external;
    function increaseRelativeCap(bytes memory, uint256) external;
    function allocate(address adapter, bytes memory data, uint256 assets) external;
    function deallocate(address adapter, bytes memory data, uint256 assets) external;
    function deposit(uint256 assets, address onBehalf) external returns (uint256);
    function totalAssets() external view returns (uint256);
    function allocation(bytes32) external view returns (uint256);
    function accrueInterest() external;
}

interface IVaultV2Factory {
    function createVaultV2(address owner, address asset, bytes32 salt) external returns (address);
}

contract MorphoAdapterTest is QorvexFixture {
    IMorphoV2 internal mv;
    MorphoAdapter internal adapter;
    address internal morphoCurator = makeAddr("morphoCurator");
    address internal allocator = makeAddr("allocator");

    function setUp() public override {
        super.setUp();
        depositAs(alice, 10 ether, 30_000e6);
        elapse(31 minutes, ETH_PRICE);
        (int24 l, int24 u) = centredRange(300);
        rebalanceTo(l, u);

        address f = deployCode("VaultV2Factory.sol:VaultV2Factory");
        mv = IMorphoV2(IVaultV2Factory(f).createVaultV2(address(this), address(usdc), bytes32(0)));
        adapter = new MorphoAdapter(
            address(mv),
            IAdapterQorvexVault(address(vault)),
            IPriceGuard(address(q.guard)),
            IQorvexRegistry(address(q.registry)),
            IPassportAttester(address(q.passport)),
            q.config,
            0,
            100
        );
        mv.setCurator(morphoCurator);
        bytes memory idData = abi.encode("this", address(adapter));
        _curate(abi.encodeCall(IMorphoV2.setIsAllocator, (allocator, true)));
        _curate(abi.encodeCall(IMorphoV2.addAdapter, (address(adapter))));
        _curate(abi.encodeCall(IMorphoV2.increaseAbsoluteCap, (idData, 1_000_000e6)));
        _curate(abi.encodeCall(IMorphoV2.increaseRelativeCap, (idData, 1e18)));

        usdc.mint(bob, 50_000e6);
        vm.startPrank(bob);
        usdc.approve(address(mv), type(uint256).max);
        mv.deposit(50_000e6, bob);
        vm.stopPrank();
    }

    function _curate(bytes memory data) internal {
        vm.prank(morphoCurator);
        mv.submit(data);
        vm.prank(morphoCurator);
        (bool ok, bytes memory err) = address(mv).call(data);
        require(ok, string(err));
    }

    function test_morpho_allocateAndReport() public {
        uint256 supplyBefore = vault.totalSupply();
        vm.prank(allocator);
        mv.allocate(address(adapter), abi.encode(uint256(0)), 20_000e6);
        assertGt(vault.balanceOf(address(adapter)), 0);
        assertGt(vault.totalSupply(), supplyBefore);
        uint256 ra = adapter.realAssets();
        // valued at the reference price minus a 1% haircut (and the zap's venue fee)
        assertApproxEqRel(ra, 20_000e6 * 99 / 100, 0.005e18);
        assertEq(mv.allocation(adapter.adapterId()), ra);
        assertSolvent();
    }

    function test_morpho_deallocateReturnsAsset() public {
        vm.prank(allocator);
        mv.allocate(address(adapter), "", 20_000e6);
        uint256 before = usdc.balanceOf(address(mv));
        vm.prank(allocator);
        mv.deallocate(address(adapter), "", 10_000e6);
        assertEq(usdc.balanceOf(address(mv)), before + 10_000e6);
        assertSolvent();
    }

    function test_morpho_passportGate() public {
        adapter.setParams(1, 100, 100); // owner of the Morpho vault requires the Proven tier
        vm.prank(allocator);
        vm.expectRevert(abi.encodeWithSelector(MorphoAdapter.TierTooLow.selector, uint8(0), uint8(1)));
        mv.allocate(address(adapter), "", 1_000e6);
    }

    function test_morpho_realAssetsNeverReverts() public {
        vm.prank(allocator);
        mv.allocate(address(adapter), "", 20_000e6);
        vm.warp(vm.getBlockTimestamp() + 3 hours); // oracle stale
        uint256 ra = adapter.realAssets();
        assertGt(ra, 0);
        mv.accrueInterest();
    }

    function test_morpho_onlyParent() public {
        vm.expectRevert(MorphoAdapter.NotParentVault.selector);
        adapter.allocate("", 1, bytes4(0), address(0));
    }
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

    function createAndInitializePoolIfNecessary(address, address, uint24, uint160) external payable returns (address);
    function mint(MintParams calldata) external payable returns (uint256 tokenId, uint128, uint256, uint256);
    function approve(address, uint256) external;
    function ownerOf(uint256) external view returns (address);
}

contract MigrationTest is QorvexFixture {
    MigrationRouter internal router;
    INPM internal npm;
    PositionManager internal posm;

    function setUp() public override {
        super.setUp();
        depositAs(alice, 10 ether, 30_000e6);
        elapse(31 minutes, ETH_PRICE);
        (int24 l, int24 u) = centredRange(300);
        rebalanceTo(l, u);

        // Real Uniswap v3 from its published npm artifacts.
        address v3f = deployCode("node_modules/@uniswap/v3-core/artifacts/contracts/UniswapV3Factory.sol/UniswapV3Factory.json");
        npm = INPM(
            deployCode(
                "node_modules/@uniswap/v3-periphery/artifacts/contracts/NonfungiblePositionManager.sol/NonfungiblePositionManager.json",
                abi.encode(v3f, address(weth), address(0))
            )
        );
        posm = new PositionManager(
            IPoolManager(address(pm)), IAllowanceTransfer(permit2), 300_000, IPositionDescriptor(address(0)), IWETH9(address(weth))
        );
        router = new MigrationRouter(address(this), IVaultRegistryFlag(address(q.factory)), IPositionManager(address(posm)));
        router.setManager(address(npm), true);
    }

    function test_migrate_v3PositionInOneTx() public {
        npm.createAndInitializePoolIfNecessary(address(token0), address(token1), 500, oraclePrice());
        _fund(bob, 3 ether, 9_000e6);
        (uint256 a0, uint256 a1) = amts(3 ether, 9_000e6);
        int24 t = spotTick() / 10 * 10;
        vm.startPrank(bob);
        token0.approve(address(npm), type(uint256).max);
        token1.approve(address(npm), type(uint256).max);
        (uint256 tokenId,, uint256 used0, uint256 used1) = npm.mint(
            INPM.MintParams(address(token0), address(token1), 500, t - 600, t + 600, a0, a1, 0, 0, bob, block.timestamp + 1)
        );
        npm.approve(address(router), tokenId);
        uint256 shares = router.migrateV3(address(npm), tokenId, address(vault), 0, block.timestamp + 1);
        vm.stopPrank();
        assertGt(shares, 0);
        assertEq(vault.balanceOf(bob), shares);
        vm.expectRevert(); // burned
        npm.ownerOf(tokenId);
        // value preserved (minus venue fee on the zap)
        (uint256 v,) = vault.valuesAt(refSqrt());
        // value received ~= value of the tokens put into the v3 position (venue fee on the zap aside)
        assertApproxEqRel(v * shares / vault.totalSupply(), Valuation.value(used0, used1, refSqrt()), 0.005e18);
        assertSolvent();
    }

    function test_migrate_v4PositionInOneTx() public {
        _fund(bob, 3 ether, 9_000e6);
        int24 t = spotTick() / 10 * 10;
        vm.startPrank(bob);
        token0.approve(permit2, type(uint256).max);
        token1.approve(permit2, type(uint256).max);
        IAllowanceTransfer(permit2).approve(address(token0), address(posm), type(uint160).max, type(uint48).max);
        IAllowanceTransfer(permit2).approve(address(token1), address(posm), type(uint160).max, type(uint48).max);
        bytes memory actions = abi.encodePacked(uint8(Actions.MINT_POSITION), uint8(Actions.SETTLE_PAIR));
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(venueKey, t - 600, t + 600, uint256(5e14), type(uint128).max, type(uint128).max, bob, bytes(""));
        params[1] = abi.encode(venueKey.currency0, venueKey.currency1);
        uint256 tokenId = posm.nextTokenId();
        posm.modifyLiquidities(abi.encode(actions, params), block.timestamp + 1);
        posm.approve(address(router), tokenId);
        uint256 shares = router.migrateV4(tokenId, address(vault), 0, block.timestamp + 1);
        vm.stopPrank();
        assertGt(shares, 0);
        assertEq(vault.balanceOf(bob), shares);
        assertSolvent();
    }

    function test_migrate_rejectsForeignPair() public {
        vm.expectRevert(MigrationRouter.ManagerNotAllowed.selector);
        router.migrateV3(address(0xdead), 1, address(vault), 0, block.timestamp);
        vm.expectRevert(MigrationRouter.NotQorvexVault.selector);
        router.migrateV4(0, address(0xbeef), 0, block.timestamp);
    }
}

contract ReactiveTest is QorvexFixture {
    using PoolIdLibrary for PoolKey;

    uint256 internal constant CRON_TOPIC = uint256(keccak256("Cron100(uint256)"));
    address internal constant SERVICE = 0x0000000000000000000000000000000000fffFfF;

    QorvexReactive internal rc;
    QorvexCallback internal cb;

    event Callback(uint256 indexed chain_id, address indexed _contract, uint64 indexed gas_limit, bytes payload);

    function setUp() public override {
        super.setUp();
        depositAs(alice, 10 ether, 30_000e6);
        elapse(31 minutes, ETH_PRICE);
        (int24 l, int24 u) = centredRange(300);
        rebalanceTo(l, u);
        // This test contract plays Reactive's callback proxy and is the deployer (RVM id) of the callback.
        cb = new QorvexCallback(address(this), ICallbackSentinel(address(q.sentinel)));
        vm.prank(sentinelOwner);
        q.sentinel.setTrigger(address(cb), true);
        rc = new QorvexReactive(
            block.chainid, address(pm), address(q.board), address(cb), address(vault), PoolId.unwrap(key.toId()),
            CRON_TOPIC, 200, 10, 5, 1
        );
    }

    function _log(address c, uint256 t0, uint256 t1, bytes memory data, uint256 blk)
        internal
        view
        returns (IReactive.LogRecord memory r)
    {
        r = IReactive.LogRecord(block.chainid, c, t0, t1, 0, 0, data, blk, 0, 0, 0, 0);
    }

    /// @dev Reactive replaces the first payload argument with the RVM id before delivery.
    function _deliver(bytes memory payload) internal {
        bytes memory p = payload;
        assembly {
            mstore(add(p, 36), address())
        }
        (bool ok, bytes memory err) = address(cb).call(p);
        require(ok, string(err));
    }

    function test_reactive_cronRequestsCheckpoint_endToEnd() public {
        vm.recordLogs();
        rc.react(_log(SERVICE, CRON_TOPIC, 0, abi.encode(uint256(1)), 1));
        bytes memory payload = _firstCallbackPayload();
        assertEq(bytes4(payload), QorvexCallback.checkpoint.selector);
        elapse(1 days, ETH_PRICE);
        _deliver(payload);
        assertEq(vault.epoch(), 1); // checkpoint ran on the vault
    }

    function test_reactive_postedIntentSubmittedWhenDue() public {
        elapse(61 minutes, ETH_PRICE);
        (int24 l, int24 u) = centredRange(400);
        RebalanceIntent memory i = makeIntent(l, u);
        i.validAfter = uint64(vm.getBlockTimestamp() + 5 minutes);
        bytes memory sig = signIntent(i);
        q.board.postIntent(i, sig);
        rc.react(
            _log(address(q.board), rc.INTENT_POSTED_TOPIC(), uint256(uint160(address(vault))), abi.encode(i.validAfter, i.validUntil, i, sig), 2)
        );
        assertEq(rc.pendingCount(), 1);
        // not yet due
        rc.react(_log(SERVICE, CRON_TOPIC, 0, "", 3));
        assertEq(rc.pendingCount(), 1);
        elapse(6 minutes, ETH_PRICE);
        vm.recordLogs();
        rc.react(_log(SERVICE, CRON_TOPIC, 0, "", 4));
        assertEq(rc.pendingCount(), 0);
        bytes[] memory payloads = _callbackPayloads();
        bytes memory exec = payloads[payloads.length - 1];
        assertEq(bytes4(exec), QorvexCallback.executeIntent.selector);
        _deliver(exec);
        assertEq(vault.tickLower(), l);
        assertTrue(q.verifier.nonceUsed(address(vault), i.nonce));
    }

    function test_reactive_priceShockTriggersVerifiedDerisk() public {
        int24 t0 = spotTick();
        rc.react(_swapLog(t0, 100));
        // real on-chain shock
        moveQorvex(true, 250);
        vm.recordLogs();
        rc.react(_swapLog(spotTick(), 101));
        bytes memory payload = _firstCallbackPayload();
        assertEq(bytes4(payload), QorvexCallback.derisk.selector);
        _deliver(payload);
        assertEq(vault.liquidity(), 0);
    }

    function test_callback_rejectsUnknownSender() public {
        vm.prank(alice);
        vm.expectRevert();
        cb.checkpoint(address(this), address(vault));
    }

    function _swapLog(int24 tick, uint256 blk) internal view returns (IReactive.LogRecord memory) {
        return _log(
            address(pm),
            rc.SWAP_TOPIC(),
            uint256(PoolId.unwrap(key.toId())),
            abi.encode(int128(0), int128(0), uint160(0), uint128(0), tick, uint24(500)),
            blk
        );
    }

    function _callbackPayloads() internal returns (bytes[] memory out) {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bytes32 sig = keccak256("Callback(uint256,address,uint64,bytes)");
        uint256 n;
        for (uint256 k; k < logs.length; k++) if (logs[k].topics[0] == sig) n++;
        out = new bytes[](n);
        n = 0;
        for (uint256 k; k < logs.length; k++) {
            if (logs[k].topics[0] == sig) out[n++] = abi.decode(logs[k].data, (bytes));
        }
    }

    function _firstCallbackPayload() internal returns (bytes memory) {
        bytes[] memory p = _callbackPayloads();
        require(p.length > 0, "no callback");
        return p[0];
    }
}

import {Vm} from "forge-std/Vm.sol";
