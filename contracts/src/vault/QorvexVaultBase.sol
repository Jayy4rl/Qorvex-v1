// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {ERC20Upgradeable} from "@openzeppelin/contracts-upgradeable/token/ERC20/ERC20Upgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TransientStateLibrary} from "@uniswap/v4-core/src/libraries/TransientStateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {FixedPoint128} from "@uniswap/v4-core/src/libraries/FixedPoint128.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta, BalanceDeltaLibrary} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {ISignatureTransfer} from "permit2/src/interfaces/ISignatureTransfer.sol";

import {Mandate, RebalanceIntent, RemovalPurpose, ShareClass} from "../libraries/Types.sol";
import {AlphaLedger} from "../libraries/AlphaLedger.sol";
import {Valuation} from "../libraries/Valuation.sol";
import {RebalanceMath} from "../libraries/RebalanceMath.sol";
import {CapacityLib} from "../libraries/CapacityLib.sol";
import {IPriceGuard, IQorvexRegistry, IPassportAttester, IQorvexVaultExitState} from "../interfaces/IQorvex.sol";
import {IntentVerifier} from "../IntentVerifier.sol";
import {ProtocolConfig} from "../governance/ProtocolConfig.sol";

/// @title QorvexVaultBase
/// @notice Storage, events, errors and shared internals of a Qorvex vault (PRD §5, §6). The vault is split
/// in two contracts sharing this layout: QorvexVault (deposits, exits, intents, PoolManager callbacks) and
/// QorvexVaultExtension (checkpoint, bond, sentinel actions), reached by delegatecall from the vault's fallback.
abstract contract QorvexVaultBase is Initializable, ERC20Upgradeable, IQorvexVaultExitState {
    using SafeERC20 for IERC20;
    using StateLibrary for IPoolManager;
    using TransientStateLibrary for IPoolManager;
    using PoolIdLibrary for PoolKey;
    using BalanceDeltaLibrary for BalanceDelta;

    // ------------------------------------------------------------------ constants

    uint256 internal constant BPS = 10_000;
    uint256 internal constant ONE = 1e18;
    uint8 internal constant ACTION_REDEEM = 1;
    uint8 internal constant ACTION_REBALANCE = 2;
    uint8 internal constant ACTION_POKE = 3;
    uint8 internal constant ACTION_DERISK = 4;
    uint8 internal constant ACTION_ZAP = 5;
    /// @dev keccak256("qorvex.vault.lock") - 1, transient reentrancy lock.
    bytes32 internal constant LOCK_SLOT = 0x1e19bba9745fa0f0fadd330826bd553294b4f0c2e2dedef52e91f455043f321e;

    // ------------------------------------------------------------------ immutables (shared by all proxies)

    IPoolManager public immutable poolManager;
    IQorvexRegistry public immutable registry;
    IntentVerifier public immutable verifier;
    IPriceGuard public immutable guard;
    IPassportAttester public immutable passport;
    ProtocolConfig public immutable config;
    ISignatureTransfer public immutable permit2;
    address public immutable factory;

    // ------------------------------------------------------------------ types

    struct Request {
        address owner;
        address receiver;
        uint128 shares;
        uint64 batchId;
        bool claimed;
    }

    struct Batch {
        uint128 shares;
        uint128 claimedShares;
        uint256 amount0;
        uint256 amount1;
        uint256 paid0;
        uint256 paid1;
        bool processed;
        bool junior;
    }

    struct RebalanceResult {
        uint256 valueBefore;
        uint256 valueAfter;
        uint256 cost;
        uint256 movedBps;
        uint256 swapIn;
        uint256 swapOut;
        bool zeroForOne;
    }

    // ------------------------------------------------------------------ storage

    PoolKey internal _key;
    PoolId public poolId;
    IERC20 public token0;
    IERC20 public token1;
    uint256 public shareScale; // 10^(18 - decimals1): first deposit's token1 value -> 18-dec shares

    // balances (tracked internally; direct transfers are ignored)
    uint256 public idle0;
    uint256 public idle1;
    uint256 public reserved0; // owed to processed, unclaimed exits
    uint256 public reserved1;

    // position (salt 0)
    int24 public tickLower;
    int24 public tickUpper;
    uint128 public liquidity;

    // alpha ledger
    uint256 public basket0;
    uint256 public basket1;
    uint256 public highWaterMark;
    uint256 public peakAlpha;
    uint256 public epochStartAlpha;
    uint256 public epochMaxDrawdownBps;
    uint256 public feesSince0; // fees collected since the last rebalance (cost cap)
    uint256 public feesSince1;

    // epoch & curator activity
    uint64 public epoch;
    uint64 public epochStart;
    uint64 public lastRebalanceAt;
    uint64 public lastCuratorEpoch;
    uint64 public frozenUntil;
    uint32 public rebalancesThisEpoch;
    uint32 public rejectionsThisEpoch;
    uint32 public movedBpsThisEpoch;

    // capacity
    uint256 public capacityCap; // min(tier cap, impact cap) recomputed at checkpoints, token1 units

    // curator bond (shares escrowed in this contract)
    uint256 public bondShares;

    // exit queue
    mapping(uint256 => Request) public requests;
    mapping(uint256 => Batch) public batches;
    uint64 public nextRequestId;
    uint64 public nextBatchId;
    uint64 public openSeniorBatch;
    uint64 public openJuniorBatch;
    uint256 public pendingSeniorShares;
    uint256 public pendingJuniorShares;

    // submitter tips (curator-funded shares in escrow, PRD §10)
    uint256 public tipShares;

    uint256[39] private __gap;

    // ------------------------------------------------------------------ events

    event Deposited(
        address indexed sender, address indexed receiver, uint256 shares, uint256 amount0, uint256 amount1, uint256 tvlAfter
    );
    event WithdrawInstant(
        address indexed owner, address indexed receiver, uint256 shares, uint256 amount0, uint256 amount1, bool junior
    );
    event WithdrawQueued(uint256 indexed requestId, address indexed owner, uint256 shares, uint64 batchId, bool junior);
    event BatchProcessed(uint64 indexed batchId, uint256 shares, uint256 amount0, uint256 amount1, bool junior);
    event Claimed(uint256 indexed requestId, address indexed receiver, uint256 amount0, uint256 amount1);
    event IntentExecuted(
        uint256 indexed nonce,
        address indexed submitter,
        int24 tickLower,
        int24 tickUpper,
        uint128 liquidity,
        uint256 cost,
        uint256 movedBps,
        uint256 swapIn,
        uint256 swapOut,
        bool zeroForOne
    );
    event IntentRejected(uint256 indexed nonce, bytes4 reason);
    event Checkpoint(
        uint64 indexed epoch,
        bool priceOk,
        uint256 alphaIndex,
        uint256 highWaterMark,
        uint256 feeShares,
        uint256 tvl,
        uint256 capacity,
        bytes32 attestation
    );
    event FeesSettled(uint256 alphaIndex, uint256 curatorShares, uint256 protocolShares, uint256 newHighWaterMark);
    event BondPosted(address indexed curator, uint256 shares);
    event BondWithdrawn(address indexed curator, uint256 shares);
    event BondSlashed(uint256 shares, bool violation);
    event Derisked(address indexed sentinel, uint128 liquidityRemoved);
    event CuratorFrozen(address indexed sentinel, uint64 until);
    event WidenedToSafeRange(address indexed caller, int24 tickLower, int24 tickUpper);
    event Heartbeat(address indexed curator, uint64 epoch);
    event TipsFunded(address indexed curator, uint256 shares);
    event TipsWithdrawn(address indexed curator, uint256 shares);
    event TipPaid(uint256 indexed nonce, address indexed submitter, uint256 shares);
    event NettedFill(address indexed filler, bool zeroForOne, uint256 amountIn, uint256 amountOut);
    event ClassDeposit(uint8 indexed class_, address indexed module, address indexed receiver, uint256 shares);

    // ------------------------------------------------------------------ errors

    error Reentrancy();
    error OnlyFactory();
    error OnlyPoolManager();
    error OnlyCurator();
    error OnlySentinel();
    error OnlyRegistry();
    error OnlySelf();
    error UnsupportedShareClass();
    error ZeroAmount();
    error SlippageExceeded();
    error CapacityExceeded(uint256 tvlAfter, uint256 cap);
    error PriceDisagreement(uint8 reason);
    error WrongVault();
    error CuratorIsFrozen(uint64 until);
    error NettingUnavailable();
    error QueuedExitsPayInKind();
    error NotClaimable();
    error ExitParityBond();
    error BondBelowMinimum();
    error EpochNotOver(uint64 endsAt);
    error FreezeTooLong();
    error NotAbsent();
    error NoDrawdownBreach();
    error NotAMandateViolation(bytes reason);
    error InvalidPermit();
    error VaultEmpty();
    // mandate violations (counted by reportRejectedIntent)
    error RangeWidth(uint256 width);
    error RangeMisaligned();
    error RangeOffCentre(uint256 offsetBps);
    error TooFrequent(uint64 nextAllowed);
    error EpochRebalanceLimit();
    error SlippageAboveMandate();
    error MoveTooLarge(uint256 movedBps);
    error EpochMoveLimit(uint256 movedBps);
    error CostCapExceeded(uint256 cost, uint256 cap);
    error SwapPriceTooLow(uint256 out, uint256 minOut);
    error NettingRequired();
    error NotFiller();
    error NettedFillShort(uint256 out, uint256 minOut);
    error InvalidTip();

    constructor(
        IPoolManager _poolManager,
        IQorvexRegistry _registry,
        IntentVerifier _verifier,
        IPriceGuard _guard,
        IPassportAttester _passport,
        ProtocolConfig _config,
        ISignatureTransfer _permit2,
        address _factory
    ) {
        poolManager = _poolManager;
        registry = _registry;
        verifier = _verifier;
        guard = _guard;
        passport = _passport;
        config = _config;
        permit2 = _permit2;
        factory = _factory;
        _disableInitializers();
    }

    // ------------------------------------------------------------------ modifiers

    modifier nonReentrant() {
        bytes32 slot = LOCK_SLOT;
        uint256 locked;
        assembly ("memory-safe") {
            locked := tload(slot)
        }
        if (locked != 0) revert Reentrancy();
        assembly ("memory-safe") {
            tstore(slot, 1)
        }
        _;
        assembly ("memory-safe") {
            tstore(slot, 0)
        }
    }

    /// @dev Transient netting context set by executeIntentWithOptions for the duration of one rebalance.
    bytes32 internal constant NET_FILLER_SLOT = 0x8a4c3b8e6f3d7a1bd6a1f0c2a7b3e9c4d5f6a7b8c9d0e1f2a3b4c5d6e7f8a9b0;
    bytes32 internal constant NET_MAX_SLOT = 0x8a4c3b8e6f3d7a1bd6a1f0c2a7b3e9c4d5f6a7b8c9d0e1f2a3b4c5d6e7f8a9b1;

    function _netFiller() internal view returns (address f) {
        bytes32 slot = NET_FILLER_SLOT;
        assembly ("memory-safe") {
            f := tload(slot)
        }
    }

    function _netMax() internal view returns (uint256 m) {
        bytes32 slot = NET_MAX_SLOT;
        assembly ("memory-safe") {
            m := tload(slot)
        }
    }

    function _setNet(address filler, uint256 maxIn) internal {
        bytes32 a = NET_FILLER_SLOT;
        bytes32 b = NET_MAX_SLOT;
        assembly ("memory-safe") {
            tstore(a, filler)
            tstore(b, maxIn)
        }
    }

    function _isLocked() internal view returns (bool l) {
        bytes32 slot = LOCK_SLOT;
        assembly ("memory-safe") {
            l := tload(slot)
        }
    }

    function _onlySelfLocked() internal view {
        if (msg.sender != address(this) || !_isLocked()) revert OnlySelf();
    }

    function _onlySentinel() internal view {
        if (msg.sender != registry.sentinelOf(address(this))) revert OnlySentinel();
    }

    function _onlyCurator() internal view {
        if (msg.sender != registry.curatorOf(address(this))) revert OnlyCurator();
    }

    // ------------------------------------------------------------------ views

    function poolKey() external view returns (PoolKey memory) {
        return _key;
    }

    function decimals() public pure override returns (uint8) {
        return 18;
    }

    /// @notice Vault holdings (excluding reserved exits) if the pool sat at `sqrtPriceX96`.
    function totalsAt(uint160 sqrtPriceX96) public view returns (uint256 t0, uint256 t1) {
        t0 = idle0;
        t1 = idle1;
        if (liquidity > 0) {
            (uint256 a0, uint256 a1) = Valuation.amountsForLiquidity(
                sqrtPriceX96, TickMath.getSqrtPriceAtTick(tickLower), TickMath.getSqrtPriceAtTick(tickUpper), liquidity
            );
            (uint256 f0, uint256 f1) = pendingFees();
            t0 += a0 + f0;
            t1 += a1 + f1;
        }
    }

    /// @notice Swap fees accrued to the position and not yet collected.
    function pendingFees() public view returns (uint256 f0, uint256 f1) {
        if (liquidity == 0) return (0, 0);
        (uint128 liq, uint256 last0, uint256 last1) =
            poolManager.getPositionInfo(poolId, address(this), tickLower, tickUpper, bytes32(0));
        (uint256 g0, uint256 g1) = poolManager.getFeeGrowthInside(poolId, tickLower, tickUpper);
        unchecked {
            f0 = FullMath.mulDiv(g0 - last0, liq, FixedPoint128.Q128);
            f1 = FullMath.mulDiv(g1 - last1, liq, FixedPoint128.Q128);
        }
    }

    /// @notice Vault value and HODL basket value at `sqrtPriceX96`, in token1 units.
    function valuesAt(uint160 sqrtPriceX96) public view returns (uint256 vaultValue, uint256 basketValue) {
        (uint256 t0, uint256 t1) = totalsAt(sqrtPriceX96);
        vaultValue = Valuation.value(t0, t1, sqrtPriceX96);
        basketValue = Valuation.value(basket0, basket1, sqrtPriceX96);
    }

    /// @notice Current deposit ceiling (token1 units) given the vault's TVL `tvl`.
    function depositCap(uint256 tvl) public view returns (uint256 cap) {
        Mandate memory m = registry.mandateOf(address(this));
        cap = CapacityLib.min(capacityCap, m.maxTvl);
        cap = CapacityLib.min(cap, CapacityLib.bondCap(bondShares, totalSupply(), tvl, m.minBondBps));
    }

    function _observeAlpha(uint160 ref) internal {
        (uint256 v, uint256 b) = valuesAt(ref);
        if (b == 0) return;
        uint256 e = AlphaLedger.index(v, b);
        if (e > peakAlpha) peakAlpha = e;
        uint256 dd = FullMath.mulDiv(peakAlpha - e, BPS, peakAlpha);
        if (dd > epochMaxDrawdownBps) epochMaxDrawdownBps = dd;
    }

}
