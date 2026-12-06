// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {IVerifierRegistry} from "./IVerifierRegistry.sol";
import {ProofStatus} from "./ProofCheck.sol";

/// @title IProofCheckRecord
/// @notice The optional two-step record: anyone checks a one-lane proof once, and a later
/// transaction acts on the recorded result without carrying the proof.
interface IProofCheckRecord {
    /// @notice A check produced a definite answer. The output travels here. `proofHash` is
    /// `keccak256(abi.encode(output, proof))`, so the log alone rebuilds the key:
    /// `keccak256(abi.encode(verifierId, inputCommitment, proofHash))`.
    event CheckRecorded(
        bytes32 indexed key,
        bytes32 indexed verifierId,
        bytes32 indexed inputCommitment,
        bytes32 proofHash,
        bool valid,
        bytes output
    );

    /// @notice Check a one-lane proof and record Valid or Invalid. Anyone may call this.
    /// @param adapter   A live copy of the adapter.
    /// @param target    A live copy of the verifier contract, or `address(0)` if the entry has none.
    /// @param verifyGas Gas handed to the adapter; at least the entry's `minVerifyGas`.
    function recordCheck(
        bytes32 verifierId,
        address adapter,
        address target,
        uint256 verifyGas,
        bytes32 inputCommitment,
        bytes calldata output,
        bytes calldata proof
    ) external returns (ProofStatus);

    /// @notice The recorded outcome under `key`; Unverifiable (0) if none.
    function recorded(bytes32 key) external view returns (ProofStatus);

    /// @notice keccak256(abi.encode(verifierId, inputCommitment, proofHash)).
    function recordKey(bytes32 verifierId, bytes32 inputCommitment, bytes32 proofHash) external pure returns (bytes32);

    function registry() external view returns (IVerifierRegistry);
}
