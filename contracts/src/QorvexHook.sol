// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary} from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {TwapOracle} from "./libraries/TwapOracle.sol";
import {RemovalPurpose} from "./libraries/Types.sol";
import {IQorvexVaultExitState} from "./interfaces/IQorvex.sol";

/// @title QorvexHook
/// @notice The Uniswap v4 hook behind every Qorvex pool (PRD §6 "Hook permissions").
///
/// It is deliberately small: five callbacks, no return deltas, no dynamic fee, no pricing logic.
///  - beforeInitialize: only the VaultFactory may create a pool with this hook.
///  - afterInitialize:  first TWAP observation.
///  - beforeAddLiquidity / beforeRemoveLiquidity: only registered Qorvex vaults may change liquidity;
///    removals tagged as curator capital are refused while depositor exits are pending (exit parity).
///  - beforeSwap: records the block-open price into a spaced TWAP before any trade can move it.
///  - beforeDonate: rejects donations so nobody can inflate fee growth or curator scores.
/// The hook is immutable; all evolving logic lives in the vault behind timelocks.
contract QorvexHook is IHooks {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;
    using TwapOracle for TwapOracle.State;

    /// @notice Minimum seconds between TWAP observations. With 64 slots this covers > 60 minutes, the
    /// protocol's maximum TWAP window, and one block can move a 30-minute mean by at most ~1/30.
    uint32 public constant OBSERVATION_SPACING = 60;

    IPoolManager public immutable poolManager;
    address public immutable factory;

    mapping(PoolId => bool) public isQorvexPool;
    mapping(PoolId => uint32) public poolCreatedAt;
    mapping(PoolId => mapping(address => bool)) public isPoolVault;
    mapping(PoolId => TwapOracle.State) internal _oracles;

    event VaultRegistered(PoolId indexed poolId, address indexed vault);
    event PoolBound(PoolId indexed poolId, uint160 sqrtPriceX96);

    error NotPoolManager();
    error NotFactory();
    error NotQorvexVault();
    error UnknownPool();
    error DynamicFeeNotAllowed();
    error DonationsDisabled();
    error ExitParity();
    error HookNotImplemented();

    constructor(IPoolManager _poolManager, address _factory) {
        poolManager = _poolManager;
        factory = _factory;
        Hooks.validateHookPermissions(IHooks(address(this)), getHookPermissions());
    }

    function getHookPermissions() public pure returns (Hooks.Permissions memory) {
        return Hooks.Permissions({
            beforeInitialize: true,
            afterInitialize: true,
            beforeAddLiquidity: true,
            afterAddLiquidity: false,
            beforeRemoveLiquidity: true,
            afterRemoveLiquidity: false,
            beforeSwap: true,
            afterSwap: false,
            beforeDonate: true,
            afterDonate: false,
            beforeSwapReturnDelta: false,
            afterSwapReturnDelta: false,
            afterAddLiquidityReturnDelta: false,
            afterRemoveLiquidityReturnDelta: false
        });
    }

    modifier onlyPoolManager() {
        if (msg.sender != address(poolManager)) revert NotPoolManager();
        _;
    }

    // ------------------------------------------------------------------ factory

    /// @notice Authorise `vault` to manage liquidity in `key`'s pool. Factory only.
    function registerVault(PoolKey calldata key, address vault) external {
        if (msg.sender != factory) revert NotFactory();
        PoolId id = key.toId();
        if (!isQorvexPool[id]) revert UnknownPool();
        isPoolVault[id][vault] = true;
        emit VaultRegistered(id, vault);
    }

    // ------------------------------------------------------------------ views

    /// @notice Time-weighted mean tick over `window` seconds, or ok=false while history is short.
    function observe(PoolId poolId, uint32 window) external view returns (bool ok, int24 tick) {
        if (!isQorvexPool[poolId]) return (false, 0);
        (, int24 current,,) = poolManager.getSlot0(poolId);
        return _oracles[poolId].twap(uint32(block.timestamp), current, window);
    }

    // ------------------------------------------------------------------ callbacks

    function beforeInitialize(address sender, PoolKey calldata key, uint160 sqrtPriceX96)
        external
        onlyPoolManager
        returns (bytes4)
    {
        if (sender != factory) revert NotFactory();
        if (LPFeeLibrary.isDynamicFee(key.fee)) revert DynamicFeeNotAllowed();
        PoolId id = key.toId();
        isQorvexPool[id] = true;
        poolCreatedAt[id] = uint32(block.timestamp);
        emit PoolBound(id, sqrtPriceX96);
        return IHooks.beforeInitialize.selector;
    }

    function afterInitialize(address, PoolKey calldata key, uint160, int24) external onlyPoolManager returns (bytes4) {
        _oracles[key.toId()].initialize(uint32(block.timestamp));
        return IHooks.afterInitialize.selector;
    }

    function beforeAddLiquidity(address sender, PoolKey calldata key, ModifyLiquidityParams calldata, bytes calldata)
        external
        view
        onlyPoolManager
        returns (bytes4)
    {
        _checkVault(key, sender);
        return IHooks.beforeAddLiquidity.selector;
    }

    function beforeRemoveLiquidity(
        address sender,
        PoolKey calldata key,
        ModifyLiquidityParams calldata,
        bytes calldata hookData
    ) external view onlyPoolManager returns (bytes4) {
        _checkVault(key, sender);
        // Exit parity: curator capital may not leave while depositor exits are still waiting for
        // liquidity. Enforced here so no router, keeper or vault code path can skip it.
        if (hookData.length >= 32 && abi.decode(hookData, (uint8)) == RemovalPurpose.JUNIOR_EXIT) {
            if (IQorvexVaultExitState(sender).pendingSeniorShares() != 0) revert ExitParity();
        }
        return IHooks.beforeRemoveLiquidity.selector;
    }

    function beforeSwap(address, PoolKey calldata key, SwapParams calldata, bytes calldata)
        external
        onlyPoolManager
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        PoolId id = key.toId();
        if (!isQorvexPool[id]) revert UnknownPool();
        // Pin the price that held since the last observation, before this swap can move it.
        (, int24 tick,,) = poolManager.getSlot0(id);
        _oracles[id].write(uint32(block.timestamp), tick, OBSERVATION_SPACING);
        return (IHooks.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);
    }

    function beforeDonate(address, PoolKey calldata, uint256, uint256, bytes calldata)
        external
        view
        onlyPoolManager
        returns (bytes4)
    {
        revert DonationsDisabled();
    }

    function _checkVault(PoolKey calldata key, address sender) internal view {
        PoolId id = key.toId();
        if (!isQorvexPool[id]) revert UnknownPool();
        if (!isPoolVault[id][sender]) revert NotQorvexVault();
    }

    // ------------------------------------------------------------------ unused callbacks

    function afterAddLiquidity(address, PoolKey calldata, ModifyLiquidityParams calldata, BalanceDelta, BalanceDelta, bytes calldata)
        external
        pure
        returns (bytes4, BalanceDelta)
    {
        revert HookNotImplemented();
    }

    function afterRemoveLiquidity(address, PoolKey calldata, ModifyLiquidityParams calldata, BalanceDelta, BalanceDelta, bytes calldata)
        external
        pure
        returns (bytes4, BalanceDelta)
    {
        revert HookNotImplemented();
    }

    function afterSwap(address, PoolKey calldata, SwapParams calldata, BalanceDelta, bytes calldata)
        external
        pure
        returns (bytes4, int128)
    {
        revert HookNotImplemented();
    }

    function afterDonate(address, PoolKey calldata, uint256, uint256, bytes calldata) external pure returns (bytes4) {
        revert HookNotImplemented();
    }
}
