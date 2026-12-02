// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {PoolManager} from "@uniswap/v4-core/src/PoolManager.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {IEAS} from "@eas/IEAS.sol";
import {ISchemaRegistry} from "@eas/ISchemaRegistry.sol";

import {QorvexDeployment} from "../../script/lib/QorvexDeployment.sol";
import {QorvexDefaults} from "../../script/lib/QorvexDefaults.sol";
import {PriceGuard, IDataStreamsVerifierProxy} from "../../src/PriceGuard.sol";
import {VaultFactory} from "../../src/VaultFactory.sol";
import {QorvexVault} from "../../src/vault/QorvexVault.sol";
import {QorvexVaultExtension} from "../../src/vault/QorvexVaultExtension.sol";
import {QorvexVaultAdmin} from "../../src/vault/QorvexVaultAdmin.sol";
import {Mandate, RebalanceIntent} from "../../src/libraries/Types.sol";
import {DataStreamsSigner, ILLOVerifierProxy} from "./DataStreamsSigner.sol";

contract TestToken is ERC20 {
    uint8 internal immutable _dec;

    constructor(string memory n, string memory s, uint8 d) ERC20(n, s) {
        _dec = d;
    }

    function decimals() public view override returns (uint8) {
        return _dec;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

/// @notice The whole vault surface (core + delegatecall extensions) behind one address.
interface IVault {
    // core
    function poolKey() external view returns (PoolKey memory);
    function totalSupply() external view returns (uint256);
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function approve(address, uint256) external returns (bool);
    function idle0() external view returns (uint256);
    function idle1() external view returns (uint256);
    function reserved0() external view returns (uint256);
    function reserved1() external view returns (uint256);
    function liquidity() external view returns (uint128);
    function tickLower() external view returns (int24);
    function tickUpper() external view returns (int24);
    function basket0() external view returns (uint256);
    function basket1() external view returns (uint256);
    function highWaterMark() external view returns (uint256);
    function peakAlpha() external view returns (uint256);
    function epoch() external view returns (uint64);
    function epochStart() external view returns (uint64);
    function bondShares() external view returns (uint256);
    function tipShares() external view returns (uint256);
    function epochStartAlpha() external view returns (uint256);
    function executeIntentWithOptions(RebalanceIntent calldata, bytes calldata, uint256, uint256, bytes calldata) external;
    function fundTips(uint256) external;
    function withdrawTips(uint256) external;
    function capacityCap() external view returns (uint256);
    function frozenUntil() external view returns (uint64);
    function rebalancesThisEpoch() external view returns (uint32);
    function rejectionsThisEpoch() external view returns (uint32);
    function pendingSeniorShares() external view returns (uint256);
    function pendingJuniorShares() external view returns (uint256);
    function lastCuratorEpoch() external view returns (uint64);
    function totalsAt(uint160) external view returns (uint256, uint256);
    function valuesAt(uint160) external view returns (uint256, uint256);
    function requestWithdraw(uint256 shares, uint8 shareClass) external returns (uint256);
    function requestWithdraw(uint256, uint8, address, uint8, uint256, uint256) external returns (uint256);
    function requests(uint256)
        external
        view
        returns (address owner, address receiver, uint128 shares, uint64 batchId, bool claimed);
    // extension
    function deposit(uint256, uint256, uint256, uint8, address) external returns (uint256, uint256, uint256);
    function quoteDeposit(uint256, uint256, uint256, uint8) external view returns (uint256, uint256, uint256, uint160);
    function executeIntent(RebalanceIntent calldata, bytes calldata) external;
    function reportRejectedIntent(RebalanceIntent calldata, bytes calldata) external returns (bool);
    function checkpoint() external returns (bool);
    // admin
    function processQueue() external returns (bool);
    function claim(uint256) external returns (uint256, uint256);
    function zapDeposit(uint256, uint256, uint256, address) external returns (uint256);
    function postBond(uint256) external;
    function withdrawBond(uint256) external;
    function slashBond(uint16, bool) external;
    function derisk() external;
    function freezeCurator(uint64) external;
    function widenToSafeRange() external;
    function heartbeat() external;
}

abstract contract QorvexFixture is Test, QorvexDeployment {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    int192 internal constant ETH_PRICE = 3000e18;
    bytes32 internal constant FEED = DataStreamsSigner.ETH_USD_FEED;

    PoolManager internal pm;
    address internal permit2;
    IEAS internal eas;
    ISchemaRegistry internal schemaRegistry;
    address internal llProxy;
    address internal llVerifier;
    Deployed internal q;

    TestToken internal weth;
    TestToken internal usdc;
    TestToken internal token0;
    TestToken internal token1;
    bool internal wethIs0;

    PoolKey internal key;
    PoolKey internal venueKey;
    PoolSwapTest internal swapRouter;
    PoolModifyLiquidityTest internal lpRouter;

    IVault internal vault;

    address internal treasury = makeAddr("treasury");
    address internal curator = makeAddr("curator");
    uint256 internal curatorKeyPk = 0xC0FFEE;
    address internal curatorKey;
    address internal sentinelOwner = makeAddr("sentinelOwner");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal trader = makeAddr("trader");

    uint32 internal reportRound = 1;

    // optional integrations, set by suites in `_beforeDeploy`
    address internal xReactor;
    address internal brevisRequest = address(0xB4E715);
    address internal cbIndexer;
    bytes32 internal cbSchema;
    address internal panopticPool;
    address internal panopticSfpm;

    /// @dev Hook for suites that deploy extra integrations (UniswapX, Panoptic, Coinbase indexer) before Qorvex.
    function _beforeDeploy() internal virtual {}
    uint256 internal nextNonce = 1;

    function setUp() public virtual {
        vm.warp(1_760_000_000);
        curatorKey = vm.addr(curatorKeyPk);

        pm = new PoolManager(address(this));
        permit2 = deployCode("Permit2.sol:Permit2");
        schemaRegistry = ISchemaRegistry(deployCode("SchemaRegistry.sol:SchemaRegistry"));
        eas = IEAS(deployCode("EAS.sol:EAS", abi.encode(schemaRegistry)));
        llProxy = deployCode("VerifierProxy.sol:VerifierProxy", abi.encode(address(0)));
        llVerifier = deployCode("Verifier.sol:Verifier", abi.encode(llProxy));
        ILLOVerifierProxy(llProxy).initializeVerifier(llVerifier);
        DataStreamsSigner.configure(llVerifier, FEED);

        weth = new TestToken("Wrapped Ether", "WETH", 18);
        usdc = new TestToken("USD Coin", "USDC", 6);
        wethIs0 = address(weth) < address(usdc);
        (token0, token1) = wethIs0 ? (weth, usdc) : (usdc, weth);

        _beforeDeploy();
        q = _deployQorvex(
            External({
                poolManager: IPoolManager(address(pm)),
                permit2: permit2,
                eas: eas,
                schemaRegistry: schemaRegistry,
                verifierProxy: IDataStreamsVerifierProxy(llProxy),
                governance: address(this),
                treasury: treasury,
                sentinelOwner: sentinelOwner,
                hookDeployer: address(this),
                uniswapXReactor: xReactor,
                brevisRequest: brevisRequest,
                coinbaseIndexer: cbIndexer,
                coinbaseSchema: cbSchema,
                coinbaseAttester: address(0),
                panopticPool: panopticPool,
                panopticSfpm: panopticSfpm
            })
        );

        key = PoolKey(Currency.wrap(address(token0)), Currency.wrap(address(token1)), 500, 10, IHooks(address(q.hook)));
        venueKey = PoolKey(Currency.wrap(address(token0)), Currency.wrap(address(token1)), 500, 10, IHooks(address(0)));
        q.guard.setFeed(key, feedConfig());

        swapRouter = new PoolSwapTest(IPoolManager(address(pm)));
        lpRouter = new PoolModifyLiquidityTest(IPoolManager(address(pm)));
        _fund(address(this), 10_000 ether, 50_000_000e6);
        _approveRouters(address(this));

        // A deep vanilla v4 pool of the same pair: the governance-allowed swap venue (the canonical pool on Base).
        pm.initialize(venueKey, oraclePrice());
        lpRouter.modifyLiquidity(venueKey, ModifyLiquidityParams(-887270, 887270, 200_000_000e9, 0), "");
        q.config.setSwapVenue(key, venueKey);

        pushPrice(ETH_PRICE);
        vault = IVault(_createVault(curator, curatorKey, defaultMandate()));
    }

    // ------------------------------------------------------------------ helpers

    function feedConfig() internal view returns (PriceGuard.FeedConfig memory) {
        return PriceGuard.FeedConfig({
            feedId: FEED,
            decimals0: wethIs0 ? 18 : 6,
            decimals1: wethIs0 ? 6 : 18,
            invert: !wethIs0,
            maxStaleness: 1 hours,
            enabled: true
        });
    }

    function oraclePrice() internal view returns (uint160) {
        return q.guard.toSqrtPriceX96(ETH_PRICE, feedConfig());
    }

    function priceSqrt(int192 p) internal view returns (uint160) {
        return q.guard.toSqrtPriceX96(p, feedConfig());
    }

    function defaultMandate() internal pure returns (Mandate memory m) {
        m = QorvexDefaults.ethUsdcMandate(10, 10_000_000e6);
    }

    /// @dev amounts of (weth, usdc) mapped to (token0, token1)
    function amts(uint256 wethAmt, uint256 usdcAmt) internal view returns (uint256 a0, uint256 a1) {
        return wethIs0 ? (wethAmt, usdcAmt) : (usdcAmt, wethAmt);
    }

    function _prepareCurator(address who) internal returns (VaultFactory.Bond memory bond) {
        _fund(who, 100 ether, 1_000_000e6);
        (uint256 b0, uint256 b1) = amts(1 ether, 3000e6);
        vm.startPrank(who);
        token0.approve(address(q.factory), type(uint256).max);
        token1.approve(address(q.factory), type(uint256).max);
        vm.stopPrank();
        bond = VaultFactory.Bond(b0, b1);
    }

    function _createVault(address who, address signer, Mandate memory m) internal returns (address v) {
        VaultFactory.Bond memory bond = _prepareCurator(who);
        vm.prank(who);
        v = q.factory.createVault(key, m, signer, address(q.sentinel), m.performanceFeeBps, bond);
    }

    function _fund(address who, uint256 wethAmt, uint256 usdcAmt) internal {
        weth.mint(who, wethAmt);
        usdc.mint(who, usdcAmt);
    }

    function _approveRouters(address who) internal {
        vm.startPrank(who);
        token0.approve(address(swapRouter), type(uint256).max);
        token1.approve(address(swapRouter), type(uint256).max);
        token0.approve(address(lpRouter), type(uint256).max);
        token1.approve(address(lpRouter), type(uint256).max);
        vm.stopPrank();
    }

    uint256 internal lastReportAt;

    function pushPrice(int192 p) internal {
        if (vm.getBlockTimestamp() <= lastReportAt) vm.warp(lastReportAt + 1);
        lastReportAt = vm.getBlockTimestamp();
        bytes memory report = DataStreamsSigner.sign(llVerifier, FEED, p, uint32(vm.getBlockTimestamp()), reportRound++);
        q.guard.submitReport(report);
    }

    function depositAs(address who, uint256 wethAmt, uint256 usdcAmt) internal returns (uint256 shares) {
        _fund(who, wethAmt, usdcAmt);
        (uint256 a0, uint256 a1) = amts(wethAmt, usdcAmt);
        vm.startPrank(who);
        token0.approve(address(vault), type(uint256).max);
        token1.approve(address(vault), type(uint256).max);
        (shares,,) = vault.deposit(a0, a1, 0, 0, who);
        vm.stopPrank();
    }

    /// @notice Trader swap that moves the Qorvex pool price by at most `ticks` (manipulation / market moves).
    function moveQorvex(bool zeroForOne, int24 ticks) internal {
        _fund(trader, 100_000 ether, 1_000_000_000e6);
        _approveRouters(trader);
        uint160 limit = TickMath.getSqrtPriceAtTick(zeroForOne ? spotTick() - ticks : spotTick() + ticks);
        vm.prank(trader);
        swapRouter.swap(key, SwapParams(zeroForOne, -int256(1e40), limit), PoolSwapTest.TestSettings(false, false), "");
    }

    function spotSqrt() internal view returns (uint160 s) {
        (s,,,) = IPoolManager(address(pm)).getSlot0(key.toId());
    }

    /// @notice Trader swap on the Qorvex pool (exact input).
    function swapQorvex(bool zeroForOne, uint256 amountIn) internal {
        _fund(trader, 1_000 ether, 10_000_000e6);
        _approveRouters(trader);
        vm.prank(trader);
        swapRouter.swap(
            key,
            SwapParams(zeroForOne, -int256(amountIn), zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1),
            PoolSwapTest.TestSettings(false, false),
            ""
        );
    }

    /// @notice Move time forward in one-minute steps with tiny swaps so the hook's TWAP gets observations,
    /// and keep the oracle fresh.
    function elapse(uint256 secs, int192 price) internal {
        uint256 steps = secs / 60;
        uint256 t = vm.getBlockTimestamp();
        for (uint256 i; i < steps; i++) {
            t += 60;
            vm.warp(t);
            if (i % 10 == 0 && q.hook.isQorvexPool(key.toId()) && IPoolManager(address(pm)).getLiquidity(key.toId()) > 0) {
                swapQorvex(true, 1e3);
            }
        }
        vm.warp(t + secs % 60);
        pushPrice(price);
    }

    /// @notice ETH/USD (18 decimals) implied by the Qorvex pool's spot price.
    function poolPrice() internal view returns (int192) {
        (uint160 sp,,,) = IPoolManager(address(pm)).getSlot0(key.toId());
        uint256 q96 = 1 << 96;
        uint256 p = wethIs0
            ? FullMath.mulDiv(FullMath.mulDiv(sp, sp, q96), 1e30, q96)
            : FullMath.mulDiv(FullMath.mulDiv(1e30, q96, sp), q96, sp);
        return int192(int256(p));
    }

    /// @notice Advance time (with TWAP observations) and publish an oracle report matching the pool.
    function elapseSynced(uint256 secs) internal {
        elapse(secs, poolPrice());
    }

    function spotTick() internal view returns (int24 t) {
        (, t,,) = IPoolManager(address(pm)).getSlot0(key.toId());
    }

    function centredRange(int24 halfWidth) internal view returns (int24 lower, int24 upper) {
        int24 t = spotTick();
        int24 c = t / 10 * 10;
        if (t < 0 && t % 10 != 0) c -= 10;
        return (c - halfWidth, c + halfWidth);
    }

    function makeIntent(int24 lower, int24 upper) internal returns (RebalanceIntent memory i) {
        i = RebalanceIntent({
            vault: address(vault),
            poolId: PoolId.unwrap(key.toId()),
            tickLower: lower,
            tickUpper: upper,
            maxSlippageBps: 30,
            minFeeOutBps: 0,
            validAfter: uint64(vm.getBlockTimestamp()),
            validUntil: uint64(vm.getBlockTimestamp() + 1 hours),
            nonce: nextNonce++
        });
    }

    function signIntent(RebalanceIntent memory i) internal view returns (bytes memory) {
        return signIntentWith(curatorKeyPk, i);
    }

    function signIntentWith(uint256 pk, RebalanceIntent memory i) internal view returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, q.verifier.digest(i));
        return abi.encodePacked(r, s, v);
    }

    function rebalanceTo(int24 lower, int24 upper) internal {
        RebalanceIntent memory i = makeIntent(lower, upper);
        vault.executeIntent(i, signIntent(i));
    }

    function refSqrt() internal view returns (uint160) {
        return q.guard.consensus(key, 50, 30 minutes).refSqrtPriceX96;
    }

    /// @notice The vault's real token balances always cover idle + reserved (solvency).
    function assertSolvent() internal view {
        assertGe(token0.balanceOf(address(vault)), vault.idle0() + vault.reserved0(), "solvency token0");
        assertGe(token1.balanceOf(address(vault)), vault.idle1() + vault.reserved1(), "solvency token1");
    }
}
