// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {AbstractCallback} from "@reactive/abstract-base/AbstractCallback.sol";
import {RebalanceIntent} from "../libraries/Types.sol";

interface ICallbackVault {
    function checkpoint() external returns (bool);
    function processQueue() external returns (bool);
    function executeIntent(RebalanceIntent calldata intent, bytes calldata signature) external;
}

interface ICallbackSentinel {
    function triggerDerisk(address vault) external returns (bool);
}

/// @title QorvexCallback
/// @notice Receives Reactive Network callbacks on Base and relays them to Qorvex vaults (PRD §9: keeper-free
/// CRON checkpoints, due-intent submission and price-move sentinel triggers).
///
/// Every function it calls is public on the vault, so a delayed or failed Reactive callback never blocks
/// anything: anyone can call the same functions directly. Each relay is wrapped in try/catch because Reactive
/// bills failed callbacks too; a minimum-gas floor stops a starved callback from "succeeding" by failing inside.
contract QorvexCallback is AbstractCallback {
    uint256 public constant MIN_GAS = 350_000;

    ICallbackSentinel public immutable sentinel;

    event Relayed(bytes4 indexed action, address indexed vault, bool ok, bytes result);

    error InsufficientGas();

    /// @param callbackProxy Reactive's callback proxy on this chain.
    /// @param _sentinel SentinelModule this contract is an authorised trigger of.
    constructor(address callbackProxy, ICallbackSentinel _sentinel) payable AbstractCallback(callbackProxy) {
        sentinel = _sentinel;
    }

    function checkpoint(address rvmId, address vault) external authorizedSenderOnly rvmIdOnly(rvmId) {
        _gas();
        try ICallbackVault(vault).checkpoint() returns (bool ok) {
            emit Relayed(this.checkpoint.selector, vault, ok, "");
        } catch (bytes memory err) {
            emit Relayed(this.checkpoint.selector, vault, false, err);
        }
    }

    function processQueue(address rvmId, address vault) external authorizedSenderOnly rvmIdOnly(rvmId) {
        _gas();
        try ICallbackVault(vault).processQueue() returns (bool ok) {
            emit Relayed(this.processQueue.selector, vault, ok, "");
        } catch (bytes memory err) {
            emit Relayed(this.processQueue.selector, vault, false, err);
        }
    }

    function executeIntent(address rvmId, RebalanceIntent calldata intent, bytes calldata signature)
        external
        authorizedSenderOnly
        rvmIdOnly(rvmId)
    {
        _gas();
        try ICallbackVault(intent.vault).executeIntent(intent, signature) {
            emit Relayed(this.executeIntent.selector, intent.vault, true, "");
        } catch (bytes memory err) {
            emit Relayed(this.executeIntent.selector, intent.vault, false, err);
        }
    }

    function derisk(address rvmId, address vault) external authorizedSenderOnly rvmIdOnly(rvmId) {
        _gas();
        try sentinel.triggerDerisk(vault) returns (bool acted) {
            emit Relayed(this.derisk.selector, vault, acted, "");
        } catch (bytes memory err) {
            emit Relayed(this.derisk.selector, vault, false, err);
        }
    }

    function _gas() internal view {
        if (gasleft() < MIN_GAS) revert InsufficientGas();
    }
}
