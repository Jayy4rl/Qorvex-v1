// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Ownable2Step, Ownable} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {Mandate} from "../libraries/Types.sol";
import {IQorvexHook, IQorvexRegistry} from "../interfaces/IQorvex.sol";

interface ISentinelVault {
    function poolKey() external view returns (PoolKey memory);
    function derisk() external;
    function freezeCurator(uint64 duration) external;
    function widenToSafeRange() external;
    function slashBond(uint16 bps, bool confirmedViolation) external;
}

interface ISentinelRegistry {
    function vetoMandate(uint256 id) external;
    function proposeCuratorReplacement(address vault, address curator, address key) external returns (uint256);
    function proposeMandate(address vault, Mandate calldata m) external returns (uint256);
}

/// @title SentinelModule
/// @notice A vault's sentinel (PRD §3 "Sentinel", §7.6, §8.4): the risk owner (multisig, risk firm or the
/// protocol) acts through it, and automated triggers (Reactive Network callbacks) may request a derisk.
///
/// A trigger is a signal, not an order: before pulling liquidity the module re-checks on-chain that the
/// pool's spot price really is away from its TWAP by at least `minDeviationTicks`. Even an obeyed trigger can
/// only move funds to the vault's idle balance; the sentinel role cannot move funds out of a vault.
contract SentinelModule is Ownable2Step {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    IPoolManager public immutable poolManager;
    IQorvexHook public immutable hook;
    ISentinelRegistry public immutable registry;

    uint24 public minDeviationTicks;
    uint32 public deviationWindow; // TWAP window used for the trigger re-check
    mapping(address => bool) public isTrigger;

    event TriggerSet(address indexed trigger, bool allowed);
    event TriggerParamsSet(uint24 minDeviationTicks, uint32 window);
    event AutoDerisk(address indexed vault, address indexed trigger, uint256 deviationTicks);
    event AutoDeriskSkipped(address indexed vault, address indexed trigger, uint256 deviationTicks);

    error NotTrigger();

    constructor(address owner_, IPoolManager _poolManager, IQorvexHook _hook, ISentinelRegistry _registry) Ownable(owner_) {
        poolManager = _poolManager;
        hook = _hook;
        registry = _registry;
        minDeviationTicks = 150; // 1.5%
        deviationWindow = 30 minutes;
    }

    // ------------------------------------------------------------------ owner configuration

    function setTrigger(address trigger, bool allowed) external onlyOwner {
        isTrigger[trigger] = allowed;
        emit TriggerSet(trigger, allowed);
    }

    function setTriggerParams(uint24 minDeviation, uint32 window) external onlyOwner {
        minDeviationTicks = minDeviation;
        deviationWindow = window;
        emit TriggerParamsSet(minDeviation, window);
    }

    // ------------------------------------------------------------------ sentinel actions (owner)

    function derisk(address vault) external onlyOwner {
        ISentinelVault(vault).derisk();
    }

    function freezeCurator(address vault, uint64 duration) external onlyOwner {
        ISentinelVault(vault).freezeCurator(duration);
    }

    function widenToSafeRange(address vault) external onlyOwner {
        ISentinelVault(vault).widenToSafeRange();
    }

    function slashBond(address vault, uint16 bps, bool confirmedViolation) external onlyOwner {
        ISentinelVault(vault).slashBond(bps, confirmedViolation);
    }

    function vetoMandate(uint256 changeId) external onlyOwner {
        registry.vetoMandate(changeId);
    }

    function proposeCuratorReplacement(address vault, address curator, address key) external onlyOwner returns (uint256) {
        return registry.proposeCuratorReplacement(vault, curator, key);
    }

    /// @notice Risk-reducing mandate changes apply immediately (PRD §12).
    function tightenMandate(address vault, Mandate calldata m) external onlyOwner returns (uint256) {
        return registry.proposeMandate(vault, m);
    }

    // ------------------------------------------------------------------ automated trigger

    /// @notice Price-shock derisk requested by an authorised trigger (e.g. the Reactive callback contract).
    /// @return acted True if the on-chain re-check confirmed the move and liquidity was pulled to idle.
    function triggerDerisk(address vault) external returns (bool acted) {
        if (!isTrigger[msg.sender]) revert NotTrigger();
        uint256 deviation = currentDeviation(vault);
        if (deviation < minDeviationTicks) {
            emit AutoDeriskSkipped(vault, msg.sender, deviation);
            return false;
        }
        ISentinelVault(vault).derisk();
        emit AutoDerisk(vault, msg.sender, deviation);
        return true;
    }

    /// @notice |spot tick - TWAP tick| for the vault's pool; 0 while the TWAP is unavailable.
    function currentDeviation(address vault) public view returns (uint256) {
        PoolId id = ISentinelVault(vault).poolKey().toId();
        (, int24 spot,,) = poolManager.getSlot0(id);
        (bool ok, int24 twap) = hook.observe(id, deviationWindow);
        if (!ok) return 0;
        return spot > twap ? uint256(int256(spot) - int256(twap)) : uint256(int256(twap) - int256(spot));
    }
}
