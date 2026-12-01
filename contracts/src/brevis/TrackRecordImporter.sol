// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Ownable2Step, Ownable} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {BrevisApp} from "@brevis/sdk/apps/framework/BrevisApp.sol";

interface IPassportImport {
    function importRecord(address curator, uint32 epochs, int256 avgAlphaBps, uint16 maxDrawdownBps, uint256 tvl, bytes32 proofRef)
        external
        returns (bytes32);
}

/// @title TrackRecordImporter
/// @notice Brevis app (release 4) that imports a curator's historical concentrated-liquidity record into the
/// Qorvex passport. The Brevis circuit (circuits/trackrecord) reads the curator's past Uniswap position
/// receipts (IncreaseLiquidity / DecreaseLiquidity / Collect) and pool prices from chain history, computes
/// per-period alpha against holding, and outputs it; Brevis' BrevisRequest verifies the ZK proof and calls back.
///
/// Circuit output (abi.encodePacked, Brevis output order):
///   address curator | uint64 fromBlock | uint64 toBlock | uint32 epochs | int64 avgAlphaBps | uint16 maxDrawdownBps
///   | uint128 avgTvl
contract TrackRecordImporter is BrevisApp, Ownable2Step {
    IPassportImport public immutable passport;
    mapping(bytes32 => bool) public allowedVk;
    mapping(address curator => uint64) public importedUpTo; // last block already imported, per curator

    event VkSet(bytes32 indexed vkHash, bool allowed);
    event Imported(address indexed curator, uint64 fromBlock, uint64 toBlock, uint32 epochs, int64 avgAlphaBps, bytes32 uid);

    error VkNotAllowed(bytes32 vkHash);
    error OverlappingImport(uint64 fromBlock, uint64 importedUpTo);

    constructor(address owner_, address brevisRequest_, IPassportImport passport_)
        BrevisApp(brevisRequest_)
        Ownable(owner_)
    {
        passport = passport_;
    }

    function setVk(bytes32 vkHash, bool allowed) external onlyOwner {
        allowedVk[vkHash] = allowed;
        emit VkSet(vkHash, allowed);
    }

    function handleProofResult(bytes32 vkHash, bytes calldata out) internal override {
        if (!allowedVk[vkHash]) revert VkNotAllowed(vkHash);
        (address curator, uint64 fromBlock, uint64 toBlock, uint32 epochs, int64 avgAlphaBps, uint16 maxDd, uint128 tvl) =
            decodeOutput(out);
        if (fromBlock <= importedUpTo[curator]) revert OverlappingImport(fromBlock, importedUpTo[curator]);
        importedUpTo[curator] = toBlock;
        bytes32 proofRef = keccak256(abi.encodePacked(vkHash, out));
        bytes32 uid = passport.importRecord(curator, epochs, avgAlphaBps, maxDd, tvl, proofRef);
        emit Imported(curator, fromBlock, toBlock, epochs, avgAlphaBps, uid);
    }

    function decodeOutput(bytes calldata o)
        public
        pure
        returns (address curator, uint64 fromBlock, uint64 toBlock, uint32 epochs, int64 avgAlphaBps, uint16 maxDd, uint128 tvl)
    {
        curator = address(bytes20(o[0:20]));
        fromBlock = uint64(bytes8(o[20:28]));
        toBlock = uint64(bytes8(o[28:36]));
        epochs = uint32(bytes4(o[36:40]));
        avgAlphaBps = int64(uint64(bytes8(o[40:48])));
        maxDd = uint16(bytes2(o[48:50]));
        tvl = uint128(bytes16(o[50:66]));
    }
}
