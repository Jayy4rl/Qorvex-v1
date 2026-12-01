// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {QorvexReactive} from "../src/reactive/QorvexReactive.sol";
import {QorvexCallback, ICallbackSentinel} from "../src/reactive/QorvexCallback.sol";

/// @notice Two-step Reactive Network wiring for one vault.
///   1. On Base:      forge script script/DeployReactive.s.sol:DeployCallback --rpc-url base --broadcast
///      (CALLBACK_PROXY = Reactive's callback proxy on Base, SENTINEL_MODULE); then, as the sentinel owner,
///      SentinelModule.setTrigger(callback, true).
///   2. On Reactive:  forge script script/DeployReactive.s.sol:DeployReactiveContract --rpc-url reactive --broadcast
///      (ORIGIN_CHAIN_ID, POOL_MANAGER, INTENT_BOARD, CALLBACK, VAULT, POOL_ID, CRON_TOPIC, ...). Fund it with REACT.
contract DeployCallback is Script {
    function run() external {
        vm.startBroadcast();
        QorvexCallback cb = new QorvexCallback{value: vm.envOr("CALLBACK_FUNDING", uint256(0))}(
            vm.envAddress("CALLBACK_PROXY"), ICallbackSentinel(vm.envAddress("SENTINEL_MODULE"))
        );
        vm.stopBroadcast();
        console2.log("QorvexCallback", address(cb));
    }
}

contract DeployReactiveContract is Script {
    function run() external {
        vm.startBroadcast();
        QorvexReactive rc = new QorvexReactive{value: vm.envOr("REACTIVE_FUNDING", uint256(0))}(
            vm.envUint("ORIGIN_CHAIN_ID"),
            vm.envAddress("POOL_MANAGER"),
            vm.envAddress("INTENT_BOARD"),
            vm.envAddress("CALLBACK"),
            vm.envAddress("VAULT"),
            vm.envBytes32("POOL_ID"),
            vm.envUint("CRON_TOPIC"),
            uint24(vm.envOr("MOVE_THRESHOLD_TICKS", uint256(300))),
            uint64(vm.envOr("WINDOW_BLOCKS", uint256(150))),
            uint64(vm.envOr("COOLDOWN_BLOCKS", uint256(300))),
            uint32(vm.envOr("CHECKPOINT_EVERY", uint256(1)))
        );
        vm.stopBroadcast();
        console2.log("QorvexReactive", address(rc));
    }
}
