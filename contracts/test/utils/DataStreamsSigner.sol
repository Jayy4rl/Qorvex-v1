// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Vm} from "forge-std/Vm.sol";

interface ILLOVerifier {
    struct AddressAndWeight {
        address addr;
        uint64 weight;
    }

    function setConfig(
        bytes32 feedId,
        address[] memory signers,
        bytes32[] memory offchainTransmitters,
        uint8 f,
        bytes memory onchainConfig,
        uint64 offchainConfigVersion,
        bytes memory offchainConfig,
        AddressAndWeight[] memory recipientAddressesAndWeights
    ) external;
    function latestConfigDigestAndEpoch(bytes32 feedId) external view returns (bool, bytes32, uint32);
}

interface ILLOVerifierProxy {
    function initializeVerifier(address verifierAddress) external;
}

/// @notice Produces Chainlink Data Streams v3 reports signed in the exact on-chain format checked by Chainlink's
/// Verifier (llo-feeds v0.3.0): payload = abi.encode(bytes32[3] reportContext, bytes reportData, bytes32[] rs,
/// bytes32[] ss, bytes32 rawVs), signatures over keccak256(abi.encodePacked(keccak256(reportData), reportContext)).
/// A local signer set (f = 1, four oracles) stands in for the DON.
library DataStreamsSigner {
    Vm internal constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    /// @dev v3 schema feed id: first two bytes 0x0003.
    bytes32 internal constant ETH_USD_FEED = 0x000359843a543ee2fe414dc14c7e7920ef10f4372990b79d6361cdc0dd1ba782;

    function signerKeys() internal pure returns (uint256[4] memory k) {
        k = [uint256(0xD0A1), uint256(0xD0A2), uint256(0xD0A3), uint256(0xD0A4)];
    }

    function configure(address verifier, bytes32 feedId) internal {
        uint256[4] memory k = signerKeys();
        address[] memory signers = new address[](4);
        bytes32[] memory transmitters = new bytes32[](4);
        for (uint256 i; i < 4; i++) {
            signers[i] = vm.addr(k[i]);
            transmitters[i] = bytes32(uint256(i + 1));
        }
        ILLOVerifier(verifier).setConfig(feedId, signers, transmitters, 1, "", 1, "", new ILLOVerifier.AddressAndWeight[](0));
    }

    /// @notice Configure a Verifier with an operator-held signer set (f = 1, four signers) — testnets.
    function configureWith(address verifier, bytes32 feedId, address[4] memory signerAddrs) internal {
        address[] memory signers = new address[](4);
        bytes32[] memory transmitters = new bytes32[](4);
        for (uint256 i; i < 4; i++) {
            signers[i] = signerAddrs[i];
            transmitters[i] = bytes32(uint256(i + 1));
        }
        ILLOVerifier(verifier).setConfig(feedId, signers, transmitters, 1, "", 1, "", new ILLOVerifier.AddressAndWeight[](0));
    }

    function reportData(bytes32 feedId, int192 price, uint32 observedAt) internal pure returns (bytes memory) {
        return abi.encode(
            feedId,
            observedAt, // validFromTimestamp
            observedAt, // observationsTimestamp
            uint192(0), // nativeFee
            uint192(0), // linkFee
            observedAt + 1 days, // expiresAt
            price, // benchmarkPrice
            price, // bid
            price // ask
        );
    }

    function sign(address verifier, bytes32 feedId, int192 price, uint32 observedAt, uint32 epochRound)
        internal
        view
        returns (bytes memory)
    {
        (, bytes32 digest,) = ILLOVerifier(verifier).latestConfigDigestAndEpoch(feedId);
        bytes memory data = reportData(feedId, price, observedAt);
        bytes32[3] memory ctx = [digest, bytes32(uint256(epochRound)), bytes32(0)];
        bytes32 h = keccak256(abi.encodePacked(keccak256(data), ctx));
        uint256[4] memory all = signerKeys();
        return _signed(ctx, data, h, [all[0], all[1]]);
    }

    /// @notice Sign with two of an operator-held signer set (f = 1 needs f + 1 = 2 signatures).
    function signWith(address verifier, bytes32 feedId, int192 price, uint32 observedAt, uint32 epochRound, uint256[2] memory keys)
        internal
        view
        returns (bytes memory)
    {
        (, bytes32 digest,) = ILLOVerifier(verifier).latestConfigDigestAndEpoch(feedId);
        bytes memory data = reportData(feedId, price, observedAt);
        bytes32[3] memory ctx = [digest, bytes32(uint256(epochRound)), bytes32(0)];
        bytes32 h = keccak256(abi.encodePacked(keccak256(data), ctx));
        return _signed(ctx, data, h, keys);
    }

    function _signed(bytes32[3] memory ctx, bytes memory data, bytes32 h, uint256[2] memory k)
        private
        pure
        returns (bytes memory)
    {
        bytes32[] memory rs = new bytes32[](2);
        bytes32[] memory ss = new bytes32[](2);
        uint256 rawVs;
        for (uint256 i; i < 2; i++) {
            (uint8 v, bytes32 r, bytes32 s) = vm.sign(k[i], h);
            rs[i] = r;
            ss[i] = s;
            rawVs |= uint256(v - 27) << (248 - 8 * i);
        }
        return abi.encode(ctx, data, rs, ss, bytes32(rawVs));
    }
}
