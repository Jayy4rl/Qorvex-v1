// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Ownable2Step, Ownable} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {ProtocolBounds} from "../libraries/MandateLib.sol";

/// @title ProtocolConfig
/// @notice Protocol-wide bounds, treasury and allowed integrations (PRD §12 "Who can change what").
/// @dev Owned by governance through an OpenZeppelin TimelockController (the "protocol timelock"). Nothing
/// here can touch vault funds; vaults only read these values.
contract ProtocolConfig is Ownable2Step {
    using PoolIdLibrary for PoolKey;

    ProtocolBounds internal _bounds;
    address public treasury;

    /// @notice Governance-allowed swap venue per Qorvex pool: a plain v4 pool of the same pair that
    /// rebalances and zaps swap through inside the same PoolManager unlock. Unset = the Qorvex pool itself.
    mapping(PoolId => PoolKey) internal _swapVenue;
    mapping(PoolId => bool) public hasSwapVenue;

    /// @notice Governance-allowed netting fillers (release 3) and share-class modules.
    mapping(address => bool) public isFiller;
    mapping(address => bool) public isClassModule;
    /// @notice Factory whose deployments are class modules automatically (ShareClassFactory).
    address public classModuleFactory;

    event BoundsUpdated(ProtocolBounds bounds);
    event TreasuryUpdated(address treasury);
    event SwapVenueSet(PoolId indexed qorvexPool, PoolId indexed venue);
    event FillerSet(address indexed filler, bool allowed);
    event ClassModuleAllowed(address indexed module, bool allowed);
    event ClassModuleFactorySet(address factory);

    error InvalidBounds();
    error VenueMismatch();

    constructor(address governance, address _treasury, ProtocolBounds memory b) Ownable(governance) {
        _setBounds(b);
        treasury = _treasury;
        emit TreasuryUpdated(_treasury);
    }

    /// @notice PRD §12 default bounds.
    function defaultBounds() public pure returns (ProtocolBounds memory b) {
        b = ProtocolBounds({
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

    function bounds() external view returns (ProtocolBounds memory) {
        return _bounds;
    }

    function maxFreeze() external view returns (uint32) {
        return _bounds.maxFreeze;
    }

    function protocolFeeShareBps() external view returns (uint16) {
        return _bounds.protocolFeeShareBps;
    }

    function exitPriceToleranceBps() external view returns (uint16) {
        return _bounds.exitPriceToleranceBps;
    }

    function swapVenue(PoolKey calldata qorvexPool) external view returns (PoolKey memory) {
        PoolId id = qorvexPool.toId();
        if (hasSwapVenue[id]) return _swapVenue[id];
        return qorvexPool;
    }

    // ------------------------------------------------------------------ governance

    function setBounds(ProtocolBounds calldata b) external onlyOwner {
        _setBounds(b);
    }

    function setTreasury(address t) external onlyOwner {
        treasury = t;
        emit TreasuryUpdated(t);
    }

    function setSwapVenue(PoolKey calldata qorvexPool, PoolKey calldata venue) external onlyOwner {
        if (
            Currency.unwrap(qorvexPool.currency0) != Currency.unwrap(venue.currency0)
                || Currency.unwrap(qorvexPool.currency1) != Currency.unwrap(venue.currency1)
        ) revert VenueMismatch();
        PoolId id = qorvexPool.toId();
        _swapVenue[id] = venue;
        hasSwapVenue[id] = true;
        emit SwapVenueSet(id, venue.toId());
    }

    function setFiller(address filler, bool allowed) external onlyOwner {
        isFiller[filler] = allowed;
        emit FillerSet(filler, allowed);
    }

    function setClassModuleFactory(address f) external onlyOwner {
        classModuleFactory = f;
        emit ClassModuleFactorySet(f);
    }

    /// @notice Governance allowlists class modules directly or through the ShareClassFactory.
    function allowClassModule(address module, bool allowed) external {
        if (msg.sender != owner() && msg.sender != classModuleFactory) revert OwnableUnauthorizedAccount(msg.sender);
        isClassModule[module] = allowed;
        emit ClassModuleAllowed(module, allowed);
    }

    function _setBounds(ProtocolBounds memory b) internal {
        // Hard ceilings governance itself cannot cross (PRD §12 bounds column).
        if (
            b.maxPerformanceFeeBps > 2000 || b.protocolFeeShareBps > 5000 || b.minTimelock < 24 hours
                || b.maxFreeze > 7 days || b.maxPriceToleranceBps > 200 || b.minWidthTicks < 100
                || b.minRebalanceInterval < 10 minutes || b.minEpochLength < 1 days || b.maxEpochLength > 7 days
                || b.minEpochLength > b.maxEpochLength || b.minTwapWindow < 10 minutes || b.maxTwapWindow > 60 minutes
                || b.minTwapWindow > b.maxTwapWindow || b.minBondBps < 200 || b.exitPriceToleranceBps == 0
        ) revert InvalidBounds();
        _bounds = b;
        emit BoundsUpdated(b);
    }
}

