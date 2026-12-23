// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {IProofAdapter} from "./IProofAdapter.sol";
import {IVerifierRegistry, VerifierEntry} from "./IVerifierRegistry.sol";

/// @title VerifierRegistry
/// @notice Append-only list of verifiers. No owner, no update, no removal.
/// @dev Trust does not come from who registered an entry. It comes from a payer choosing an
/// identifier, and the identifier commits to the code that will run: the hashes of the adapter
/// and of the verifier it drives, the declared verifying-key hash, the shape of the statement
/// and the least gas a check may be given.
///
/// What an identifier does and does not pin:
/// - It pins code, not addresses. An entry names no deployed copy, so destroying a copy, even in
///   the transaction that registers it, does nothing to the entry. Whoever runs a check chooses
///   the copies. For code that reads no state, as an adapter must not and a generated verifier
///   does not, every copy behaves the same, so this choice is harmless. An identifier for code
///   whose answer depends on storage is not safe to rely on: anyone can deploy a copy of it with
///   storage of their choosing.
/// - It does not prove that the verifier code embeds the declared verifying key. That is
///   established off-chain, by regenerating the verifier from the key and comparing bytecode.
contract VerifierRegistry is IVerifierRegistry {
    mapping(bytes32 verifierId => VerifierEntry) private _entries;
    mapping(bytes32 verifierId => bytes32) private _entryHash;

    /// @inheritdoc IVerifierRegistry
    function register(VerifierEntry calldata e, address adapter, address target) external returns (bytes32 verifierId) {
        if (e.lanes == 0) revert ZeroLanes();
        if (e.minVerifyGas == 0) revert ZeroVerifyGas();
        _requireCode(adapter, e.adapterCodeHash);
        if (target == address(0)) {
            if (e.targetCodeHash != bytes32(0)) revert TargetHashWithoutTarget();
        } else {
            _requireCode(target, e.targetCodeHash);
        }

        bytes32 system = IProofAdapter(adapter).proofSystem();
        verifierId = computeId(system, e);
        // The id is a hash of the content, so an entry that exists is this entry. Registering it again
        // changes nothing and logs the copies that were just examined.
        if (_entryHash[verifierId] == bytes32(0)) {
            _entries[verifierId] = e;
            _entryHash[verifierId] = keccak256(abi.encode(e));
        }

        emit VerifierRegistered(
            verifierId,
            e.vkHash,
            target,
            adapter,
            e.adapterCodeHash,
            e.targetCodeHash,
            system,
            e.lanes,
            e.outputSize,
            e.minVerifyGas,
            e.emptyLane
        );
    }

    /// @inheritdoc IVerifierRegistry
    function computeId(bytes32 proofSystem, VerifierEntry calldata e) public pure returns (bytes32) {
        return keccak256(
            abi.encode(
                proofSystem,
                e.vkHash,
                e.targetCodeHash,
                e.adapterCodeHash,
                e.lanes,
                e.outputSize,
                e.minVerifyGas,
                e.emptyLane
            )
        );
    }

    /// @inheritdoc IVerifierRegistry
    function entry(bytes32 verifierId) external view returns (VerifierEntry memory) {
        return _entries[verifierId];
    }

    /// @inheritdoc IVerifierRegistry
    function entryHash(bytes32 verifierId) external view returns (bytes32) {
        return _entryHash[verifierId];
    }

    /// @inheritdoc IVerifierRegistry
    function exists(bytes32 verifierId) external view returns (bool) {
        return _entryHash[verifierId] != bytes32(0);
    }

    /// @dev `account` must hold exactly the declared code, and that code must be its own: an
    /// account that delegates its code (EIP-7702 designator, `0xef0100 ‖ address`) has a stable
    /// code hash while the code that actually runs lives elsewhere. The refusal is needed here only:
    /// a check accepts an account only if its code has the same hash as the code examined here.
    function _requireCode(address account, bytes32 expected) private view {
        if (account.code.length == 0) revert NoCode(account);
        bytes32 actual = account.codehash;
        if (actual != expected) revert CodeHashMismatch(account, expected, actual);
        bool delegated;
        assembly ("memory-safe") {
            mstore(0x00, 0)
            extcodecopy(account, 0x00, 0, 3)
            delegated := eq(shr(232, mload(0x00)), 0xef0100)
        }
        if (delegated) revert DelegatedAccount(account);
    }
}
