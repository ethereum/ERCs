// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.0;

/// @title CapabilityCommitment, Canonical Domain-Separated Hashing
/// @notice Computes nullifier and capability commitment exactly as specified
///         in ERC-8380 §3.3. These functions MUST be used by both the circuit
///         and any Solidity-side parity checks.
/// @dev Every hash output that becomes a public input is truncated to 248 bits
///      by right-shifting the 256-bit keccak256 digest by 8 bits. A BN254 scalar
///      field element is roughly 254 bits, so an untruncated 256-bit value can
///      exceed the field modulus and cannot be represented as a single public
///      input. Truncation keeps every such value below 2^248, which is always
///      inside the field, so the on-chain and in-circuit values agree.
library CapabilityCommitment {
    bytes32 internal constant NULLIFIER_TAG = keccak256("ERC-8380/nullifier/v1");
    bytes32 internal constant CAPABILITY_TAG = keccak256("ERC-8380/capability/v1");

    /// @notice Truncate a 256-bit hash to 248 bits (keccak256 digest >> 8).
    /// @dev Result is always below 2^248 and therefore fits the BN254 scalar field.
    function truncate(bytes32 h) internal pure returns (bytes32) {
        return bytes32(uint256(h) >> 8);
    }

    /// @notice Compute actionCommitment = truncate(H(target, callData))
    /// @dev Used as the action component of the capability commitment.
    function computeActionCommitment(address target, bytes memory callData)
        internal
        pure
        returns (bytes32)
    {
        return truncate(keccak256(abi.encode(target, callData)));
    }

    /// @notice Compute nullifier = truncate(H(NULLIFIER_TAG, salt))
    function computeNullifier(bytes32 salt) internal pure returns (bytes32) {
        return truncate(keccak256(abi.encodePacked(NULLIFIER_TAG, salt)));
    }

    /// @notice Compute capabilityCommitment = truncate(H(CAPABILITY_TAG, salt, agentId,
    ///         homeChainId, homeDomainId, capabilityIndex, actionCommitment, executor, expiry))
    /// @dev executor and expiry MUST be in the preimage. Neither is otherwise constrained by
    ///      the circuit, so a salt holder could pair a valid proof with an arbitrary executor
    ///      or an unbounded expiry if either were left out.
    function computeCapabilityCommitment(
        bytes32 salt,
        uint256 agentId,
        uint256 homeChainId,
        uint256 homeDomainId,
        uint256 capabilityIndex,
        bytes32 actionCommitment,
        address executor,
        uint256 expiry
    ) internal pure returns (bytes32) {
        return truncate(
            keccak256(
                abi.encodePacked(
                    CAPABILITY_TAG,
                    salt,
                    bytes32(agentId),
                    bytes32(homeChainId),
                    bytes32(homeDomainId),
                    bytes32(capabilityIndex),
                    actionCommitment,
                    bytes32(uint256(uint160(executor))),
                    bytes32(expiry)
                )
            )
        );
    }
}
