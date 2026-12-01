// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {AbstractReactive} from "@reactive/abstract-base/AbstractReactive.sol";
import {IReactive} from "@reactive/interfaces/IReactive.sol";
import {RebalanceIntent} from "../libraries/Types.sol";

/// @title QorvexReactive
/// @notice Runs on Reactive Network and keeps one Qorvex vault live without a keeper (PRD §5, §7.4, §7.6, §9).
///
/// Subscriptions:
///   1. CRON ticks -> request `checkpoint` and `processQueue`, and submit any posted intent whose window opened.
///   2. IntentBoard.IntentPosted for the vault -> remember the intent until it is due.
///   3. PoolManager.Swap for the vault's pool -> price-move detector; a large move requests a sentinel derisk,
///      which the SentinelModule re-checks on-chain before acting.
contract QorvexReactive is AbstractReactive {
    uint256 public constant SWAP_TOPIC =
        uint256(keccak256("Swap(bytes32,address,int128,int128,uint160,uint128,int24,uint24)"));
    uint256 public constant INTENT_POSTED_TOPIC = uint256(
        keccak256(
            "IntentPosted(address,uint256,uint64,uint64,(address,bytes32,int24,int24,uint16,uint16,uint64,uint64,uint256),bytes)"
        )
    );
    uint64 public constant CALLBACK_GAS = 2_000_000;
    uint256 public constant MAX_PENDING = 16;

    uint256 public immutable originChainId;
    address public immutable poolManager;
    address public immutable intentBoard;
    address public immutable callback;
    address public immutable vault;
    bytes32 public immutable poolId;
    uint256 public immutable cronTopic;
    uint24 public immutable moveThresholdTicks;
    uint64 public immutable windowBlocks;
    uint64 public immutable cooldownBlocks;
    /// @notice Request a checkpoint every `checkpointEvery` CRON ticks (epoch-length aware cadence).
    uint32 public immutable checkpointEvery;

    struct Pending {
        RebalanceIntent intent;
        bytes signature;
    }

    // ReactVM state
    Pending[] internal _pending;
    uint256 public cronTicks;
    uint256 public window;
    int24 public curMin;
    int24 public curMax;
    int24 public prevMin;
    int24 public prevMax;
    int24 public lastTick;
    bool public seeded;
    uint256 public lastTriggerBlock;

    event CheckpointRequested(uint256 tick);
    event IntentQueued(uint256 nonce, uint64 validAfter);
    event IntentSubmitted(uint256 nonce);
    event IntentDropped(uint256 nonce);
    event DeriskRequested(int24 fromTick, int24 toTick, uint256 moveTicks);

    constructor(
        uint256 _originChainId,
        address _poolManager,
        address _intentBoard,
        address _callback,
        address _vault,
        bytes32 _poolId,
        uint256 _cronTopic,
        uint24 _moveThresholdTicks,
        uint64 _windowBlocks,
        uint64 _cooldownBlocks,
        uint32 _checkpointEvery
    ) payable {
        originChainId = _originChainId;
        poolManager = _poolManager;
        intentBoard = _intentBoard;
        callback = _callback;
        vault = _vault;
        poolId = _poolId;
        cronTopic = _cronTopic;
        moveThresholdTicks = _moveThresholdTicks;
        windowBlocks = _windowBlocks == 0 ? 1 : _windowBlocks;
        cooldownBlocks = _cooldownBlocks;
        checkpointEvery = _checkpointEvery == 0 ? 1 : _checkpointEvery;
        if (!vm) {
            service.subscribe(block.chainid, address(service), _cronTopic, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
            service.subscribe(
                _originChainId, _intentBoard, INTENT_POSTED_TOPIC, uint256(uint160(_vault)), REACTIVE_IGNORE, REACTIVE_IGNORE
            );
            service.subscribe(_originChainId, _poolManager, SWAP_TOPIC, uint256(_poolId), REACTIVE_IGNORE, REACTIVE_IGNORE);
        }
    }

    function pendingCount() external view returns (uint256) {
        return _pending.length;
    }

    /// @inheritdoc IReactive
    function react(LogRecord calldata log) external vmOnly {
        if (log._contract == address(service) && log.topic_0 == cronTopic) {
            _onCron(log.block_number);
        } else if (log.chain_id == originChainId && log._contract == intentBoard && log.topic_0 == INTENT_POSTED_TOPIC) {
            (,, RebalanceIntent memory intent, bytes memory sig) =
                abi.decode(log.data, (uint64, uint64, RebalanceIntent, bytes));
            if (intent.vault != vault) return;
            if (_pending.length >= MAX_PENDING) {
                emit IntentDropped(intent.nonce);
                return;
            }
            _pending.push(Pending(intent, sig));
            emit IntentQueued(intent.nonce, intent.validAfter);
        } else if (
            log.chain_id == originChainId && log._contract == poolManager && log.topic_0 == SWAP_TOPIC
                && bytes32(log.topic_1) == poolId
        ) {
            (,,,, int24 tick,) = abi.decode(log.data, (int128, int128, uint160, uint128, int24, uint24));
            _onSwap(tick, log.block_number);
        }
    }

    function _onCron(uint256) internal {
        cronTicks++;
        if (cronTicks % checkpointEvery == 0) {
            _emitCallback(abi.encodeWithSignature("checkpoint(address,address)", address(0), vault));
            emit CheckpointRequested(cronTicks);
        }
        _emitCallback(abi.encodeWithSignature("processQueue(address,address)", address(0), vault));
        // Submit intents whose window is open; drop expired ones. Reactive's clock tracks origin time closely.
        uint256 i;
        while (i < _pending.length) {
            Pending storage p = _pending[i];
            if (block.timestamp > p.intent.validUntil) {
                emit IntentDropped(p.intent.nonce);
                _removeAt(i);
            } else if (block.timestamp >= p.intent.validAfter) {
                _emitCallback(
                    abi.encodeWithSignature(
                        "executeIntent(address,(address,bytes32,int24,int24,uint16,uint16,uint64,uint64,uint256),bytes)",
                        address(0),
                        p.intent,
                        p.signature
                    )
                );
                emit IntentSubmitted(p.intent.nonce);
                _removeAt(i);
            } else {
                i++;
            }
        }
    }

    function _onSwap(int24 tick, uint256 blockNumber) internal {
        if (!seeded) {
            (curMin, curMax, prevMin, prevMax, lastTick) = (tick, tick, tick, tick, tick);
            seeded = true;
            window = blockNumber / windowBlocks;
            return;
        }
        uint256 w = blockNumber / windowBlocks;
        if (w > window) {
            (prevMin, prevMax) = w == window + 1 ? (curMin, curMax) : (lastTick, lastTick);
            (curMin, curMax) = (lastTick, lastTick);
            window = w;
        }
        int24 low = prevMin < curMin ? prevMin : curMin;
        int24 high = prevMax > curMax ? prevMax : curMax;
        int256 drop = int256(high) - int256(tick);
        int256 rise = int256(tick) - int256(low);
        (int24 from, int256 move) = drop >= rise ? (high, drop) : (low, rise);
        if (tick < curMin) curMin = tick;
        if (tick > curMax) curMax = tick;
        lastTick = tick;
        if (move < int256(uint256(moveThresholdTicks))) return;
        if (lastTriggerBlock != 0 && blockNumber < lastTriggerBlock + cooldownBlocks) return;
        lastTriggerBlock = blockNumber;
        _emitCallback(abi.encodeWithSignature("derisk(address,address)", address(0), vault));
        emit DeriskRequested(from, tick, uint256(move));
        (curMin, curMax, prevMin, prevMax) = (tick, tick, tick, tick);
    }

    /// @dev The first argument of every payload is a placeholder Reactive overwrites with the RVM id.
    function _emitCallback(bytes memory payload) internal {
        emit Callback(originChainId, callback, CALLBACK_GAS, payload);
    }

    function _removeAt(uint256 i) internal {
        uint256 last = _pending.length - 1;
        if (i != last) _pending[i] = _pending[last];
        _pending.pop();
    }
}
