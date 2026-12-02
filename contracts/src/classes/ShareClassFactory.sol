// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPriceGuard, IQorvexRegistry} from "../interfaces/IQorvex.sol";
import {ProtocolConfig} from "../governance/ProtocolConfig.sol";
import {TrancheManager} from "./TrancheManager.sol";
import {HedgeModule, IPanopticPool, ISFPM} from "./HedgeModule.sol";
import {CoinbaseVerifiedGate} from "./CoinbaseVerifiedGate.sol";
import {TrancheDeployer, HedgeDeployer} from "./ClassModuleDeployers.sol";

interface IFactoryFlag {
    function isVault(address) external view returns (bool);
}

/// @title ShareClassFactory
/// @notice Deploys audited share-class module code for Qorvex vaults and allowlists each deployment in
/// ProtocolConfig, so registries only ever attach known module code. The curator then attaches the module to
/// class ids with `QorvexRegistry.setClassModule` (1 senior, 2 junior, 3 verified senior, 4 hedged).
contract ShareClassFactory {
    ProtocolConfig public immutable config;
    IFactoryFlag public immutable vaultFactory;
    IPriceGuard public immutable guard;
    IQorvexRegistry public immutable registry;
    CoinbaseVerifiedGate public immutable verifiedGate;
    IPanopticPool public immutable panoptic; // Panoptic pool of the launch pair (zero: hedged class unavailable)
    ISFPM public immutable sfpm;
    TrancheDeployer public immutable trancheDeployer;
    HedgeDeployer public immutable hedgeDeployer;

    event TrancheManagerCreated(address indexed vault, address manager, uint16 juniorAlphaShareBps, uint16 maxCoverBps);
    event HedgeModuleCreated(address indexed vault, address module);

    error NotVault();
    error HedgingUnavailable();
    error BadParams();

    constructor(
        ProtocolConfig _config,
        IFactoryFlag _vaultFactory,
        IPriceGuard _guard,
        IQorvexRegistry _registry,
        CoinbaseVerifiedGate _gate,
        IPanopticPool _panoptic,
        ISFPM _sfpm
    ) {
        config = _config;
        vaultFactory = _vaultFactory;
        guard = _guard;
        registry = _registry;
        verifiedGate = _gate;
        panoptic = _panoptic;
        sfpm = _sfpm;
        trancheDeployer = new TrancheDeployer();
        hedgeDeployer = new HedgeDeployer();
    }

    function createTrancheManager(address vault, uint16 juniorAlphaShareBps, uint16 maxCoverBps)
        external
        returns (TrancheManager m)
    {
        if (!vaultFactory.isVault(vault)) revert NotVault();
        if (juniorAlphaShareBps > 9000 || maxCoverBps > 5000) revert BadParams();
        m = trancheDeployer.deploy(vault, juniorAlphaShareBps, maxCoverBps, verifiedGate);
        config.allowClassModule(address(m), true);
        emit TrancheManagerCreated(vault, address(m), juniorAlphaShareBps, maxCoverBps);
    }

    function createHedgeModule(address vault, uint16 marginBps, uint16 rehedgeBps, int24 itmTicks)
        external
        returns (HedgeModule h)
    {
        if (!vaultFactory.isVault(vault)) revert NotVault();
        if (address(panoptic) == address(0)) revert HedgingUnavailable();
        if (marginBps == 0 || marginBps > 8000 || itmTicks <= 0) revert BadParams();
        h = hedgeDeployer.deploy(vault, guard, registry, config, panoptic, sfpm, marginBps, rehedgeBps, itmTicks);
        config.allowClassModule(address(h), true);
        emit HedgeModuleCreated(vault, address(h));
    }
}
