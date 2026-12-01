// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Ownable2Step, Ownable} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {BrevisAppZkOnly} from "@brevis/sdk/apps/framework/BrevisAppZkOnly.sol";

/// @title BacktestVerifier
/// @notice Private ZK backtests (release 4): a curator proves, with a Brevis ZK-only circuit
/// (circuits/backtest), that a strategy whose parameters stay private (only a commitment is revealed) produced
/// the stated result over a public price series identified by its hash, under a given mandate. Allocators read
/// verified results here without learning the strategy.
///
/// Circuit output (abi.encodePacked): bytes32 strategyCommitment | bytes32 seriesHash | bytes32 mandateHash
///   | uint32 rebalances | int64 alphaBps | uint16 maxDrawdownBps | uint32 points
contract BacktestVerifier is BrevisAppZkOnly, Ownable2Step {
    struct Result {
        bytes32 strategyCommitment;
        bytes32 seriesHash;
        bytes32 mandateHash;
        uint32 rebalances;
        int64 alphaBps;
        uint16 maxDrawdownBps;
        uint32 points;
        uint64 verifiedAt;
    }

    mapping(bytes32 => bool) public allowedVk;
    mapping(bytes32 strategyCommitment => Result[]) internal _results;

    event VkSet(bytes32 indexed vkHash, bool allowed);
    event BacktestVerified(
        bytes32 indexed strategyCommitment, bytes32 indexed seriesHash, bytes32 mandateHash, int64 alphaBps, uint32 rebalances
    );

    error VkNotAllowed(bytes32 vkHash);

    constructor(address owner_, address brevisRequest_) BrevisAppZkOnly(brevisRequest_) Ownable(owner_) {}

    function setVk(bytes32 vkHash, bool allowed) external onlyOwner {
        allowedVk[vkHash] = allowed;
        emit VkSet(vkHash, allowed);
    }

    function results(bytes32 commitment) external view returns (Result[] memory) {
        return _results[commitment];
    }

    function handleProofResult(bytes32 vkHash, bytes calldata o) internal override {
        if (!allowedVk[vkHash]) revert VkNotAllowed(vkHash);
        Result memory r = Result({
            strategyCommitment: bytes32(o[0:32]),
            seriesHash: bytes32(o[32:64]),
            mandateHash: bytes32(o[64:96]),
            rebalances: uint32(bytes4(o[96:100])),
            alphaBps: int64(uint64(bytes8(o[100:108]))),
            maxDrawdownBps: uint16(bytes2(o[108:110])),
            points: uint32(bytes4(o[110:114])),
            verifiedAt: uint64(block.timestamp)
        });
        _results[r.strategyCommitment].push(r);
        emit BacktestVerified(r.strategyCommitment, r.seriesHash, r.mandateHash, r.alphaBps, r.rebalances);
    }
}
