// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {SignatureChecker} from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";
import {RebalanceIntent} from "./libraries/Types.sol";
import {IQorvexRegistry} from "./interfaces/IQorvex.sol";

/// @title IntentVerifier
/// @notice EIP-712 domain and nonce store for curator rebalance intents (PRD §5, §7.3).
/// @dev Verifies EOA and ERC-1271 signatures (Safe, smart accounts, HSM-backed signers). Only the vault
/// named in an intent can consume its nonce, so a copied intent can do exactly what was signed, once.
contract IntentVerifier is EIP712 {
    bytes32 public constant INTENT_TYPEHASH = keccak256(
        "RebalanceIntent(address vault,bytes32 poolId,int24 tickLower,int24 tickUpper,uint16 maxSlippageBps,uint16 minFeeOutBps,uint64 validAfter,uint64 validUntil,uint256 nonce)"
    );

    /// @notice Optional submitter tip (PRD §10), bound to one intent and paid from the curator's tip escrow.
    bytes32 public constant TIP_TYPEHASH = keccak256("TipAuthorization(bytes32 intentDigest,uint256 tipShares)");

    enum Status {
        VALID,
        BAD_SIGNATURE,
        NONCE_USED,
        NOT_YET_VALID,
        EXPIRED
    }

    IQorvexRegistry public immutable registry;

    mapping(address vault => mapping(uint256 nonce => bool)) public nonceUsed;

    event NonceConsumed(address indexed vault, uint256 indexed nonce, bytes32 digest);

    error IntentInvalid(Status status);
    error OnlyVault();

    constructor(IQorvexRegistry _registry) EIP712("Qorvex", "1") {
        registry = _registry;
    }

    function domainSeparator() external view returns (bytes32) {
        return _domainSeparatorV4();
    }

    function structHash(RebalanceIntent calldata i) public pure returns (bytes32) {
        return keccak256(
            abi.encode(
                INTENT_TYPEHASH,
                i.vault,
                i.poolId,
                i.tickLower,
                i.tickUpper,
                i.maxSlippageBps,
                i.minFeeOutBps,
                i.validAfter,
                i.validUntil,
                i.nonce
            )
        );
    }

    function digest(RebalanceIntent calldata i) public view returns (bytes32) {
        return _hashTypedDataV4(structHash(i));
    }

    function tipDigest(RebalanceIntent calldata i, uint256 tipShares) public view returns (bytes32) {
        return _hashTypedDataV4(keccak256(abi.encode(TIP_TYPEHASH, digest(i), tipShares)));
    }

    /// @notice True when the vault's curator key signed `tipShares` for this exact intent.
    function checkTip(RebalanceIntent calldata i, uint256 tipShares, bytes calldata tipSignature)
        external
        view
        returns (bool)
    {
        return SignatureChecker.isValidSignatureNow(registry.curatorKeyOf(i.vault), tipDigest(i, tipShares), tipSignature);
    }

    /// @notice Signature, nonce and validity window, without consuming anything.
    function check(RebalanceIntent calldata i, bytes calldata signature) public view returns (Status) {
        if (!SignatureChecker.isValidSignatureNow(registry.curatorKeyOf(i.vault), digest(i), signature)) {
            return Status.BAD_SIGNATURE;
        }
        if (nonceUsed[i.vault][i.nonce]) return Status.NONCE_USED;
        if (block.timestamp < i.validAfter) return Status.NOT_YET_VALID;
        if (block.timestamp > i.validUntil) return Status.EXPIRED;
        return Status.VALID;
    }

    /// @notice Verify and burn the nonce. Callable only by the vault the intent names.
    function consume(RebalanceIntent calldata i, bytes calldata signature) external {
        if (msg.sender != i.vault) revert OnlyVault();
        Status s = check(i, signature);
        if (s != Status.VALID) revert IntentInvalid(s);
        nonceUsed[i.vault][i.nonce] = true;
        emit NonceConsumed(i.vault, i.nonce, digest(i));
    }
}
