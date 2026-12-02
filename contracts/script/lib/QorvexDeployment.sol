// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {UpgradeableBeacon} from "@openzeppelin/contracts/proxy/beacon/UpgradeableBeacon.sol";
import {ISignatureTransfer} from "permit2/src/interfaces/ISignatureTransfer.sol";
import {IEAS} from "@eas/IEAS.sol";
import {ISchemaRegistry} from "@eas/ISchemaRegistry.sol";

import {ProtocolConfig} from "../../src/governance/ProtocolConfig.sol";
import {ProtocolBounds} from "../../src/libraries/MandateLib.sol";
import {QorvexRegistry, IMandateVoting} from "../../src/QorvexRegistry.sol";
import {PassportAttester} from "../../src/PassportAttester.sol";
import {VaultFactory} from "../../src/VaultFactory.sol";
import {QorvexHook} from "../../src/QorvexHook.sol";
import {PriceGuard, IDataStreamsVerifierProxy} from "../../src/PriceGuard.sol";
import {IntentVerifier} from "../../src/IntentVerifier.sol";
import {QorvexVault} from "../../src/vault/QorvexVault.sol";
import {QorvexVaultExtension} from "../../src/vault/QorvexVaultExtension.sol";
import {QorvexVaultAdmin} from "../../src/vault/QorvexVaultAdmin.sol";
import {QorvexVaultFlows} from "../../src/vault/QorvexVaultFlows.sol";
import {IntentBoard} from "../../src/reactive/IntentBoard.sol";
import {SentinelModule, ISentinelRegistry} from "../../src/sentinel/SentinelModule.sol";
import {IQorvexHook, IQorvexRegistry, IPriceGuard, IPassportAttester} from "../../src/interfaces/IQorvex.sol";
import {HookMiner} from "../../test/utils/HookMiner.sol";
import {MandateVoting, IVotingRegistry} from "../../src/governance/MandateVoting.sol";
import {ShareClassFactory, IFactoryFlag} from "../../src/classes/ShareClassFactory.sol";
import {CoinbaseVerifiedGate, IAttestationIndexer} from "../../src/classes/CoinbaseVerifiedGate.sol";
import {IPanopticPool, ISFPM} from "../../src/classes/HedgeModule.sol";
import {QorvexFiller, IFillerFactory} from "../../src/netting/QorvexFiller.sol";
import {IReactor} from "UniswapX/src/interfaces/IReactor.sol";
import {TrackRecordImporter, IPassportImport} from "../../src/brevis/TrackRecordImporter.sol";
import {BacktestVerifier} from "../../src/brevis/BacktestVerifier.sol";

/// @notice Deploys and wires the whole Qorvex on-chain layer. Shared by tests and deployment scripts.
abstract contract QorvexDeployment {
    struct External {
        IPoolManager poolManager;
        address permit2;
        IEAS eas;
        ISchemaRegistry schemaRegistry;
        IDataStreamsVerifierProxy verifierProxy;
        address governance; // owner of config, guard, passport tiers and the vault beacon
        address treasury;
        address sentinelOwner; // owner of the protocol SentinelModule
        address hookDeployer; // address that executes `new QorvexHook{salt}` (CREATE2 factory in scripts)
        // release 2-4 integrations (zero address = feature disabled on this chain)
        address uniswapXReactor; // UniswapX ExclusiveDutchOrderReactor
        address brevisRequest; // Brevis BrevisRequest
        address coinbaseIndexer; // Coinbase Verifications attestation indexer
        bytes32 coinbaseSchema; // "Verified Account" schema
        address coinbaseAttester;
        address panopticPool; // Panoptic pool of the launch pair
        address panopticSfpm;
    }

    struct Deployed {
        ProtocolConfig config;
        QorvexRegistry registry;
        PassportAttester passport;
        VaultFactory factory;
        QorvexHook hook;
        PriceGuard guard;
        IntentVerifier verifier;
        QorvexVaultExtension extension;
        QorvexVaultAdmin admin;
        QorvexVaultFlows flows;
        QorvexVault implementation;
        UpgradeableBeacon beacon;
        IntentBoard board;
        SentinelModule sentinel;
        QorvexVaultFlows flowsModule;
        MandateVoting voting;
        CoinbaseVerifiedGate verifiedGate;
        ShareClassFactory classFactory;
        QorvexFiller filler;
        TrackRecordImporter importer;
        BacktestVerifier backtests;
    }

    uint160 internal constant HOOK_FLAGS = uint160(
        Hooks.BEFORE_INITIALIZE_FLAG | Hooks.AFTER_INITIALIZE_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG
            | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG | Hooks.BEFORE_SWAP_FLAG | Hooks.BEFORE_DONATE_FLAG
    );

    function _deployQorvex(External memory e) internal returns (Deployed memory d) {
        d.config = new ProtocolConfig(e.governance, e.treasury, _bounds());
        d.registry = new QorvexRegistry(d.config);
        d.passport = new PassportAttester(
            e.governance, e.eas, e.schemaRegistry, IQorvexRegistry(address(d.registry)), _tiers()
        );
        d.factory = new VaultFactory(e.poolManager, IQorvexRegistry(address(d.registry)), IPassportAttester(address(d.passport)));

        bytes memory args = abi.encode(e.poolManager, address(d.factory));
        (address predicted, bytes32 salt) = HookMiner.find(e.hookDeployer, HOOK_FLAGS, type(QorvexHook).creationCode, args);
        d.hook = new QorvexHook{salt: salt}(e.poolManager, address(d.factory));
        require(address(d.hook) == predicted, "hook address mismatch");

        d.guard = new PriceGuard(e.governance, e.poolManager, IQorvexHook(address(d.hook)), e.verifierProxy);
        d.verifier = new IntentVerifier(IQorvexRegistry(address(d.registry)));

        d.extension = new QorvexVaultExtension(
            e.poolManager,
            IQorvexRegistry(address(d.registry)),
            d.verifier,
            IPriceGuard(address(d.guard)),
            IPassportAttester(address(d.passport)),
            d.config,
            ISignatureTransfer(e.permit2),
            address(d.factory)
        );
        d.admin = new QorvexVaultAdmin(
            e.poolManager,
            IQorvexRegistry(address(d.registry)),
            d.verifier,
            IPriceGuard(address(d.guard)),
            IPassportAttester(address(d.passport)),
            d.config,
            ISignatureTransfer(e.permit2),
            address(d.factory)
        );
        d.flows = new QorvexVaultFlows(
            e.poolManager,
            IQorvexRegistry(address(d.registry)),
            d.verifier,
            IPriceGuard(address(d.guard)),
            IPassportAttester(address(d.passport)),
            d.config,
            ISignatureTransfer(e.permit2),
            address(d.factory)
        );
        d.implementation = new QorvexVault(
            e.poolManager,
            IQorvexRegistry(address(d.registry)),
            d.verifier,
            IPriceGuard(address(d.guard)),
            IPassportAttester(address(d.passport)),
            d.config,
            ISignatureTransfer(e.permit2),
            address(d.factory),
            address(d.extension),
            address(d.admin),
            address(d.flows)
        );
        d.beacon = new UpgradeableBeacon(address(d.implementation), e.governance);

        d.factory.initialize(IQorvexHook(address(d.hook)), address(d.beacon), IPriceGuard(address(d.guard)));
        d.registry.setFactory(address(d.factory));
        d.passport.setFactory(address(d.factory));

        d.flowsModule = d.flows;

        // Depositor voting on mandate changes (20% of depositor-owned supply blocks a change).
        d.voting = new MandateVoting(e.governance, IVotingRegistry(address(d.registry)), 2000);
        d.registry.setVoting(IMandateVoting(address(d.voting)));

        // Release 3 share classes.
        if (e.coinbaseIndexer != address(0)) {
            d.verifiedGate = new CoinbaseVerifiedGate(
                IAttestationIndexer(e.coinbaseIndexer), e.coinbaseSchema, e.coinbaseAttester
            );
        }
        d.classFactory = new ShareClassFactory(
            d.config,
            IFactoryFlag(address(d.factory)),
            IPriceGuard(address(d.guard)),
            IQorvexRegistry(address(d.registry)),
            d.verifiedGate,
            IPanopticPool(e.panopticPool),
            ISFPM(e.panopticSfpm)
        );
        d.config.setClassModuleFactory(address(d.classFactory));

        // Release 2/3 netting filler on UniswapX.
        if (e.uniswapXReactor != address(0)) {
            d.filler = new QorvexFiller(
                e.governance, IReactor(e.uniswapXReactor), e.poolManager, IFillerFactory(address(d.factory))
            );
            d.config.setFiller(address(d.filler), true);
        }

        // Release 4 Brevis apps: historical record import (capped at 90 epochs) and private ZK backtests.
        d.importer = new TrackRecordImporter(e.governance, e.brevisRequest, IPassportImport(address(d.passport)));
        d.passport.setImporter(address(d.importer), 90);
        d.backtests = new BacktestVerifier(e.governance, e.brevisRequest);

        d.board = new IntentBoard();
        d.sentinel = new SentinelModule(
            e.sentinelOwner, e.poolManager, IQorvexHook(address(d.hook)), ISentinelRegistry(address(d.registry))
        );
    }

    /// @dev PRD §12 protocol bounds.
    function _bounds() internal pure virtual returns (ProtocolBounds memory) {
        return ProtocolBounds({
            maxPerformanceFeeBps: 2000,
            protocolFeeShareBps: 1000,
            minTimelock: 24 hours,
            maxFreeze: 7 days,
            maxPriceToleranceBps: 200,
            minWidthTicks: 100,
            minRebalanceInterval: 10 minutes,
            minEpochLength: 1 days,
            maxEpochLength: 7 days,
            minTwapWindow: 10 minutes,
            maxTwapWindow: 60 minutes,
            minBondBps: 200,
            exitPriceToleranceBps: 200
        });
    }

    function _tiers() internal pure virtual returns (PassportAttester.Tier[] memory t) {
        t = new PassportAttester.Tier[](3);
        t[0] = PassportAttester.Tier("New", 0, type(int32).min, 10_000, 250_000e18);
        t[1] = PassportAttester.Tier("Proven", 30, 0, 1_000, 2_500_000e18);
        t[2] = PassportAttester.Tier("Established", 90, 0, 1_500, 25_000_000e18);
    }
}
