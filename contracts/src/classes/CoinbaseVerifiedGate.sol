// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IEAS, Attestation} from "@eas/IEAS.sol";

/// @notice Coinbase Verifications attestation indexer (github.com/coinbase/verifications).
interface IAttestationIndexer {
    function getAttestationUid(address recipient, bytes32 schemaUid) external view returns (bytes32);
}

/// @title CoinbaseVerifiedGate
/// @notice Eligibility check for the verified senior class (PRD §4, release 3): the wallet must hold a live
/// Coinbase "Verified Account" attestation on EAS, looked up through Coinbase's attestation indexer.
/// If the indexer or attestation is unavailable the class is closed to new holders; existing holders are
/// unaffected (PRD §9 fallback), since redemptions never consult the gate.
contract CoinbaseVerifiedGate {
    /// @dev Coinbase's indexer is bound to the OP-stack EAS predeploy (Predeploys.EAS), so the gate reads the same one.
    IEAS public constant eas = IEAS(0x4200000000000000000000000000000000000021);
    IAttestationIndexer public immutable indexer;
    bytes32 public immutable schema;
    address public immutable attester; // Coinbase attester; zero accepts any attester of the schema

    constructor(IAttestationIndexer _indexer, bytes32 _schema, address _attester) {
        indexer = _indexer;
        schema = _schema;
        attester = _attester;
    }

    function isVerified(address account) public view returns (bool) {
        bytes32 uid;
        try indexer.getAttestationUid(account, schema) returns (bytes32 u) {
            uid = u;
        } catch {
            return false;
        }
        if (uid == bytes32(0)) return false;
        Attestation memory a = eas.getAttestation(uid);
        return a.recipient == account && a.schema == schema && a.revocationTime == 0
            && (a.expirationTime == 0 || a.expirationTime > block.timestamp) && (attester == address(0) || a.attester == attester);
    }
}
