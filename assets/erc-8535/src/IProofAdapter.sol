// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

/// @title IProofAdapter
/// @notice A proof-system adapter. One deployment serves every verifying key of its proof system:
/// the key is either embedded in `target`'s code or passed in as `vkHash`.
/// @dev An adapter holds no state and reads none: what it answers must depend on its code, its
/// arguments, the code of `target`, precompiles and pinned helpers only. A pinned helper is a contract
/// whose address and code hash the adapter holds as constants; the adapter compares the hash before
/// every call to `target` and reverts if it differs. Consumers identify an adapter by its code hash,
/// and whoever runs a check chooses which deployed copy of it is called.
///
/// The statement checked is the same for every proof system. For each lane `i`:
/// "the circuit behind `target` maps the input committed to by `commitments[i]` to
/// `outputs[i * outputSize .. (i + 1) * outputSize]`". Nothing else is part of the statement.
interface IProofAdapter {
    /// @param target      System-specific verifier contract (for EZKL: the generated Halo2 verifier).
    ///                    `address(0)` if the adapter needs none.
    /// @param vkHash      The entry's `vkHash`, as the check passes it. What it holds is defined per
    ///                    proof system: an adapter whose verifier serves many keys passes it to the
    ///                    verifier as the key, so that the entry's identifier binds the key; an adapter
    ///                    whose verifier embeds its key may ignore it.
    /// @param outputSize  Bytes of output per lane.
    /// @param commitments One input commitment per lane, in lane order.
    /// @param outputs     `commitments.length * outputSize` bytes, lane after lane.
    /// @param proof       Opaque proof bytes.
    /// @return ok         True if and only if the proof establishes every lane's statement.
    /// @dev MUST return false, not revert, for a definite rejection: a bad proof, a malformed
    /// argument, a public input outside the proof system's field. SHOULD revert, not return false,
    /// when it cannot tell a rejection from a failure of `target`, for example because `target`
    /// ran out of gas. `ProofCheck` reads a single 32-byte `1` as Valid, a `0` returned with gas to
    /// spare as Invalid, and anything else (a revert, running out of gas, any other answer, a `0`
    /// after nearly all of the gas it was given was used) as Unverifiable.
    function verify(
        address target,
        bytes32 vkHash,
        uint32 outputSize,
        bytes32[] calldata commitments,
        bytes calldata outputs,
        bytes calldata proof
    ) external view returns (bool ok);

    /// @notice Tag of the proof system, for example `keccak256("halo2-kzg-bn254/ezkl")`.
    function proofSystem() external view returns (bytes32);
}
