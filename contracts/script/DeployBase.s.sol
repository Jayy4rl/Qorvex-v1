// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IEAS} from "@eas/IEAS.sol";
import {ISchemaRegistry} from "@eas/ISchemaRegistry.sol";
import {QorvexDeployment} from "./lib/QorvexDeployment.sol";
import {PriceGuard, IDataStreamsVerifierProxy} from "../src/PriceGuard.sol";

/// @notice Deploys Qorvex to Base (or Base Sepolia) against the live integrations.
///
/// Required env (no defaults are assumed for external addresses; verify each against official docs):
///   POOL_MANAGER            Uniswap v4 PoolManager on the target chain
///   PERMIT2                 Permit2 (canonical 0x000000000022D473030F116dDEE9F6B43aC78BA3)
///   EAS / SCHEMA_REGISTRY   EAS predeploys on OP-stack chains (0x4200…0021 / 0x4200…0020)
///   DATA_STREAMS_VERIFIER_PROXY  Chainlink Data Streams VerifierProxy on the target chain
///   FEED_ID                 Data Streams feed id (v3 schema) for the pair, e.g. ETH/USD
///   TOKEN0 / TOKEN1         pair tokens, sorted (e.g. WETH / USDC); DECIMALS0 / DECIMALS1; FEED_INVERT
///   POOL_FEE / TICK_SPACING Qorvex pool parameters; VENUE_FEE / VENUE_TICK_SPACING / VENUE_HOOKS for the swap venue
///   GOVERNANCE, TREASURY, SENTINEL_OWNER
/// Run: forge script script/DeployBase.s.sol --rpc-url base --broadcast --verify
contract DeployBase is Script, QorvexDeployment {

    function run() external {
        address deployer = msg.sender;
        vm.startBroadcast();
        Deployed memory d = _deployQorvex(
            External({
                poolManager: IPoolManager(vm.envAddress("POOL_MANAGER")),
                permit2: vm.envAddress("PERMIT2"),
                eas: IEAS(vm.envAddress("EAS")),
                schemaRegistry: ISchemaRegistry(vm.envAddress("SCHEMA_REGISTRY")),
                verifierProxy: IDataStreamsVerifierProxy(vm.envAddress("DATA_STREAMS_VERIFIER_PROXY")),
                // Configure first as the deployer, then hand governance to the protocol timelock below.
                governance: deployer,
                treasury: vm.envAddress("TREASURY"),
                sentinelOwner: vm.envAddress("SENTINEL_OWNER"),
                hookDeployer: CREATE2_FACTORY,
                uniswapXReactor: vm.envOr("UNISWAPX_REACTOR", address(0)),
                brevisRequest: vm.envOr("BREVIS_REQUEST", address(0)),
                coinbaseIndexer: vm.envOr("COINBASE_INDEXER", address(0)),
                coinbaseSchema: vm.envOr("COINBASE_VERIFIED_SCHEMA", bytes32(0)),
                coinbaseAttester: vm.envOr("COINBASE_ATTESTER", address(0)),
                panopticPool: vm.envOr("PANOPTIC_POOL", address(0)),
                panopticSfpm: vm.envOr("PANOPTIC_SFPM", address(0))
            })
        );

        address t0 = vm.envAddress("TOKEN0");
        address t1 = vm.envAddress("TOKEN1");
        PoolKey memory key = PoolKey(
            Currency.wrap(t0),
            Currency.wrap(t1),
            uint24(vm.envUint("POOL_FEE")),
            int24(vm.envInt("TICK_SPACING")),
            IHooks(address(d.hook))
        );
        d.guard.setFeed(
            key,
            PriceGuard.FeedConfig({
                feedId: vm.envBytes32("FEED_ID"),
                decimals0: uint8(vm.envUint("DECIMALS0")),
                decimals1: uint8(vm.envUint("DECIMALS1")),
                invert: vm.envBool("FEED_INVERT"),
                maxStaleness: uint32(vm.envOr("MAX_STALENESS", uint256(3600))),
                enabled: true
            })
        );
        if (vm.envOr("VENUE_FEE", uint256(0)) != 0) {
            PoolKey memory venue = PoolKey(
                Currency.wrap(t0),
                Currency.wrap(t1),
                uint24(vm.envUint("VENUE_FEE")),
                int24(vm.envInt("VENUE_TICK_SPACING")),
                IHooks(vm.envOr("VENUE_HOOKS", address(0)))
            );
            d.config.setSwapVenue(key, venue);
        }

        // Hand protocol-level ownership to governance (OZ TimelockController). Ownable2Step: governance must
        // call acceptOwnership() on config, guard and passport through its own timelock.
        address governance = vm.envAddress("GOVERNANCE");
        d.config.transferOwnership(governance);
        d.guard.transferOwnership(governance);
        d.passport.transferOwnership(governance);
        d.beacon.transferOwnership(governance);
        vm.stopBroadcast();

        console2.log("factory", address(d.factory));
        console2.log("hook", address(d.hook));
        console2.log("registry", address(d.registry));
        console2.log("priceGuard", address(d.guard));
        console2.log("intentVerifier", address(d.verifier));
        console2.log("passport", address(d.passport));
        console2.log("sentinelModule", address(d.sentinel));
        console2.log("intentBoard", address(d.board));
    }
}
