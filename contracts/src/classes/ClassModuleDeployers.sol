// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPriceGuard, IQorvexRegistry} from "../interfaces/IQorvex.sol";
import {ProtocolConfig} from "../governance/ProtocolConfig.sol";
import {TrancheManager} from "./TrancheManager.sol";
import {HedgeModule, IPanopticPool, ISFPM} from "./HedgeModule.sol";
import {CoinbaseVerifiedGate} from "./CoinbaseVerifiedGate.sol";

/// @notice Holds TrancheManager's creation code for ShareClassFactory (keeps the factory under EIP-170). Only the
/// factory it is bound to may deploy, so every module it creates is one the factory allowlisted.
contract TrancheDeployer {
    address public immutable factory = msg.sender;

    function deploy(address vault, uint16 juniorAlphaShareBps, uint16 maxCoverBps, CoinbaseVerifiedGate gate)
        external
        returns (TrancheManager)
    {
        require(msg.sender == factory, "only factory");
        return new TrancheManager(vault, juniorAlphaShareBps, maxCoverBps, gate);
    }
}

/// @notice Holds HedgeModule's creation code for ShareClassFactory.
contract HedgeDeployer {
    address public immutable factory = msg.sender;

    function deploy(
        address vault,
        IPriceGuard guard,
        IQorvexRegistry registry,
        ProtocolConfig config,
        IPanopticPool panoptic,
        ISFPM sfpm,
        uint16 marginBps,
        uint16 rehedgeBps,
        int24 itmTicks
    ) external returns (HedgeModule) {
        require(msg.sender == factory, "only factory");
        return new HedgeModule(vault, guard, registry, config, panoptic, sfpm, marginBps, rehedgeBps, itmTicks);
    }
}
