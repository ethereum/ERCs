// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {IProofCheckRecord} from "./IProofCheckRecord.sol";
import {IVerifierRegistry, VerifierEntry} from "./IVerifierRegistry.sol";
import {ProofCheck, ProofStatus} from "./ProofCheck.sol";

/// @title ProofCheckRecord
/// @notice Records the outcome of one-lane proof checks, so that a later transaction can act on a
/// result by key instead of carrying the proof. No owner, no delete.
/// @dev
/// - `recordCheck` runs the check with the entry loaded from the registry and stores `Valid` or
///   `Invalid` under `recordKey(verifierId, inputCommitment, keccak256(abi.encode(output, proof)))`.
///   An `Unverifiable` check stores nothing and emits nothing, so the same bytes can be presented
///   again once they can be checked.
/// - The caller names the copies of the adapter and the verifier and the gas. None of them is in the
///   key: no choice of copies or gas turns one definite answer into the other, and a poor choice
///   reverts or gives `Unverifiable`, which is not stored.
/// - A stored result never changes: a key that already holds a result is answered from storage
///   without running the check.
/// - A key with no record reads `Unverifiable`, the zero value of `ProofStatus`.
/// - The input commitment is in the key in the clear, beside the verifier id. A consumer can tie a
///   record to a payment only through terms the payer signed; a key that hid the commitment inside
///   the proof's hash would let a presenter pair a payment with another commitment's valid record.
contract ProofCheckRecord is IProofCheckRecord {
    IVerifierRegistry public immutable registry;

    mapping(bytes32 key => ProofStatus) private _recorded;

    constructor(IVerifierRegistry registry_) {
        registry = registry_;
    }

    /// @inheritdoc IProofCheckRecord
    function recordCheck(
        bytes32 verifierId,
        address adapter,
        address target,
        uint256 verifyGas,
        bytes32 inputCommitment,
        bytes calldata output,
        bytes calldata proof
    ) external returns (ProofStatus) {
        bytes32 proofHash = keccak256(abi.encode(output, proof));
        bytes32 key = recordKey(verifierId, inputCommitment, proofHash);
        ProofStatus r = _recorded[key];
        if (r != ProofStatus.Unverifiable) return r;

        VerifierEntry memory e = registry.entry(verifierId);
        if (e.adapterCodeHash == bytes32(0)) return ProofStatus.Unverifiable;
        ProofStatus s = ProofCheck.checkOneInMemory(
            registry, verifierId, e, adapter, target, verifyGas, inputCommitment, output, proof
        );
        if (s == ProofStatus.Unverifiable) return s;

        _recorded[key] = s;
        emit CheckRecorded(key, verifierId, inputCommitment, proofHash, s == ProofStatus.Valid, output);
        return s;
    }

    /// @inheritdoc IProofCheckRecord
    function recorded(bytes32 key) external view returns (ProofStatus) {
        return _recorded[key];
    }

    /// @inheritdoc IProofCheckRecord
    function recordKey(bytes32 verifierId, bytes32 inputCommitment, bytes32 proofHash) public pure returns (bytes32) {
        return keccak256(abi.encode(verifierId, inputCommitment, proofHash));
    }
}
