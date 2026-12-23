// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

/// @notice One verifier: the code of an adapter, the code of the system-specific contract it
/// drives, and the shape of the statements it checks. Immutable once registered. An entry holds no
/// addresses: whoever runs a check names deployed copies, and the check compares their code hashes
/// with these.
struct VerifierEntry {
    uint32 lanes; // statements per proof; 1 for a solo circuit
    uint32 outputSize; // bytes of output per lane
    uint32 minVerifyGas; // floor for the gas a check hands to the adapter; the caller names the amount
    bytes32 adapterCodeHash; // EXTCODEHASH of every copy of the adapter; checked at registration and on every use
    bytes32 targetCodeHash; // EXTCODEHASH of every copy of the verifier it drives; 0 if the adapter needs none
    bytes32 vkHash; // keccak256 of the canonical verifying-key bytes. Declared, not enforced.
    bytes32 emptyLane; // commitment that marks a padding lane; 0 if the circuit has none
}

/// @title IVerifierRegistry
/// @notice Append-only, permissionless list of verifiers, each identified by its content.
interface IVerifierRegistry {
    /// @notice Emitted by every successful `register`. The log carries the whole entry, and the two
    /// copies that were shown. The first log of an id creates the entry; later ones only name further
    /// live copies of the same code.
    /// @dev `target` and `adapter` are hints for finding deployed copies. They are not part of the
    /// entry, a check never uses them, and either account may have been destroyed since, even in the
    /// transaction that emitted this event. Any live copy of the same code serves as well.
    event VerifierRegistered(
        bytes32 indexed verifierId,
        bytes32 indexed vkHash,
        address indexed target,
        address adapter,
        bytes32 adapterCodeHash,
        bytes32 targetCodeHash,
        bytes32 proofSystem,
        uint32 lanes,
        uint32 outputSize,
        uint32 minVerifyGas,
        bytes32 emptyLane
    );

    error NoCode(address account);
    error CodeHashMismatch(address account, bytes32 expected, bytes32 actual);
    error DelegatedAccount(address account);
    error TargetHashWithoutTarget();
    error ZeroLanes();
    error ZeroVerifyGas();

    /// @notice Register a verifier, or log another live copy of one that is registered already.
    /// Anyone may call this; nobody can change or remove an entry.
    /// @dev An existing entry is left as it is. Reverts with `NoCode`, `CodeHashMismatch` or
    /// `DelegatedAccount` if `adapter` or `target` is not the code the entry declares,
    /// `TargetHashWithoutTarget`, `ZeroLanes` or `ZeroVerifyGas` if the entry is malformed, and
    /// with whatever `adapter.proofSystem()` reverts with.
    /// @param adapter A live copy of the adapter. Examined, emitted as a hint, not stored.
    /// @param target  A live copy of the verifier contract, or `address(0)` if the adapter needs
    ///                none. Examined, emitted as a hint, not stored.
    /// @return verifierId `computeId(adapter.proofSystem(), e)`.
    function register(VerifierEntry calldata e, address adapter, address target) external returns (bytes32 verifierId);

    /// @notice The identifier of an entry. It commits to the proof system and to every field:
    /// `keccak256(abi.encode(proofSystem, vkHash, targetCodeHash, adapterCodeHash, lanes,
    /// outputSize, minVerifyGas, emptyLane))`.
    function computeId(bytes32 proofSystem, VerifierEntry calldata e) external pure returns (bytes32);

    /// @notice The stored entry, or an all-zero entry if `verifierId` is unknown.
    function entry(bytes32 verifierId) external view returns (VerifierEntry memory);

    /// @notice `keccak256(abi.encode(entry))`, or zero if `verifierId` is unknown. One storage
    /// read: a caller that already holds the entry can authenticate it with this.
    function entryHash(bytes32 verifierId) external view returns (bytes32);

    function exists(bytes32 verifierId) external view returns (bool);
}
