// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {IProofAdapter} from "./IProofAdapter.sol";
import {IVerifierRegistry, VerifierEntry} from "./IVerifierRegistry.sol";

/// @notice Result of running one proof against one statement. Never stored.
/// @dev The zero value is `Unverifiable` on purpose: a status nobody set reads as "nothing was
/// decided", never as acceptance and never as a rejection. `Valid` is 1, the adapter's success word.
enum ProofStatus {
    Unverifiable, // 0: the check could not be run, or ran without a definite answer; nothing was decided
    Valid, // 1: the verifier ran on the registered code and accepted
    Invalid // 2: the verifier ran on the registered code and rejected with gas to spare, or the arguments do not fit the entry
}

/// @title ProofCheck
/// @notice The one place a proof is checked. Consumers call this and never see a proof system's
/// own interface.
/// @dev The caller names three things that are not part of the entry: `adapter` and `target`, live
/// copies of the code the entry names, and `verifyGas`, the gas handed to the adapter. They normally
/// come from whoever presents the proof.
///
/// Rules a consumer can rely on:
/// - `Valid` is returned only if an adapter with the registered code, running against a target with
///   the registered code, returned exactly one 32-byte word equal to 1.
/// - `Invalid` is returned only for arguments that do not fit the entry, or if that adapter returned
///   exactly one 32-byte word equal to 0 and left more than `verifyGas / 16` of its gas unspent.
/// - Everything else gives `Unverifiable`: a copy that does not have the registered code, an adapter
///   that reverts, that runs out of gas, that returns anything else, or that returns 0 with
///   `verifyGas / 16` or less unspent. A verifier
///   may reject by reverting with no data, which looks the same as running out of gas. Exhaustion
///   below `d` nested calls that each forward all their gas leaves about
///   `verifyGas * (1 - (63/64)^d)` unspent (EIP-150): 1.1% at d = 1, 3.0% at 2, 4.5% at 3, 6.0% at
///   4, all under 1/16 (6.25%). A precompile given bad input also consumes all the gas it is given.
///   An entry whose verifier nests calls deeper than 4 below the adapter must therefore not be
///   registered. None of these can make this function revert. A gas repricing can therefore never
///   turn a valid proof into `Invalid`: an amount that has become too small gives `Unverifiable`, and
///   the same proof can be checked with more.
/// - The adapter is always given `verifyGas` in full. If that is below the entry's `minVerifyGas`, the
///   call reverts with `GasBelowMinimum`; if the transaction cannot spare it, with
///   `InsufficientGasForVerifier`. The check never runs short of the gas it was told to use, so
///   whoever submits the transaction cannot turn a valid proof into `Invalid` by under-funding it.
library ProofCheck {
    /// @notice The transaction did not carry enough gas to give the adapter `verifyGas` in full.
    error InsufficientGasForVerifier(uint256 verifyGas, uint256 available);

    /// @notice The caller named less gas than the entry's floor.
    error GasBelowMinimum(uint256 minVerifyGas, uint256 verifyGas);

    /// @dev Gas kept back on top of the 64/63 forwarding rule: the call itself and the few
    /// operations between the check and the call.
    uint256 internal constant CALL_MARGIN = 5_000;

    /// @notice Check a proof against a registered verifier, with the entry supplied by the caller.
    /// @dev The cheap path: one storage read in the registry authenticates `e`. An entry that does
    /// not hash to the registered one is treated like an unknown verifier.
    /// @param adapter   A live copy of the adapter.
    /// @param target    A live copy of the verifier contract, or `address(0)` if the entry has none.
    /// @param verifyGas Gas handed to the adapter; at least `e.minVerifyGas`.
    /// @return `Unverifiable` if `verifierId` is unknown, `e` is not its entry, or `adapter` or
    /// `target` does not have the registered code; otherwise as `_call` classifies the answer.
    function check(
        IVerifierRegistry registry,
        bytes32 verifierId,
        VerifierEntry calldata e,
        address adapter,
        address target,
        uint256 verifyGas,
        bytes32[] calldata commitments,
        bytes calldata outputs,
        bytes calldata proof
    ) internal view returns (ProofStatus) {
        bytes32 registered = registry.entryHash(verifierId);
        if (registered == bytes32(0) || registered != keccak256(abi.encode(e))) return ProofStatus.Unverifiable;
        return _run(e, adapter, target, verifyGas, commitments, outputs, proof);
    }

    /// @notice Check a proof against a registered verifier, loading the entry from the registry.
    /// @dev Same result as the other overload; costs four more storage reads.
    function check(
        IVerifierRegistry registry,
        bytes32 verifierId,
        address adapter,
        address target,
        uint256 verifyGas,
        bytes32[] calldata commitments,
        bytes calldata outputs,
        bytes calldata proof
    ) internal view returns (ProofStatus) {
        VerifierEntry memory e = registry.entry(verifierId);
        if (e.adapterCodeHash == bytes32(0)) return ProofStatus.Unverifiable;
        return _run(e, adapter, target, verifyGas, commitments, outputs, proof);
    }

    /// @notice One-lane form of the cheap path, for a caller that holds its single commitment as a
    /// value rather than an array.
    /// @dev Same rules and result as `check` with a one-element `commitments`; an entry with more
    /// than one lane gives `Invalid`.
    function checkOne(
        IVerifierRegistry registry,
        bytes32 verifierId,
        VerifierEntry calldata e,
        address adapter,
        address target,
        uint256 verifyGas,
        bytes32 commitment,
        bytes calldata output,
        bytes calldata proof
    ) internal view returns (ProofStatus) {
        bytes32 registered = registry.entryHash(verifierId);
        if (registered == bytes32(0) || registered != keccak256(abi.encode(e))) return ProofStatus.Unverifiable;
        if (!_codeMatches(e, adapter, target)) return ProofStatus.Unverifiable;
        if (e.lanes != 1 || output.length != e.outputSize) return ProofStatus.Invalid;
        bytes32[] memory commitments = new bytes32[](1);
        commitments[0] = commitment;
        return _call(
            e,
            adapter,
            verifyGas,
            abi.encodeCall(IProofAdapter.verify, (target, e.vkHash, e.outputSize, commitments, output, proof))
        );
    }

    /// @notice `checkOne` for arguments held in memory, for example an entry loaded from the
    /// registry or arguments decoded from one `bytes` argument.
    /// @dev Same rules and result as `checkOne`.
    function checkOneInMemory(
        IVerifierRegistry registry,
        bytes32 verifierId,
        VerifierEntry memory e,
        address adapter,
        address target,
        uint256 verifyGas,
        bytes32 commitment,
        bytes memory output,
        bytes memory proof
    ) internal view returns (ProofStatus) {
        bytes32 registered = registry.entryHash(verifierId);
        if (registered == bytes32(0) || registered != keccak256(abi.encode(e))) return ProofStatus.Unverifiable;
        if (!_codeMatches(e, adapter, target)) return ProofStatus.Unverifiable;
        if (e.lanes != 1 || output.length != e.outputSize) return ProofStatus.Invalid;
        bytes32[] memory commitments = new bytes32[](1);
        commitments[0] = commitment;
        return _call(
            e,
            adapter,
            verifyGas,
            abi.encodeCall(IProofAdapter.verify, (target, e.vkHash, e.outputSize, commitments, output, proof))
        );
    }

    function _run(
        VerifierEntry memory e,
        address adapter,
        address target,
        uint256 verifyGas,
        bytes32[] calldata commitments,
        bytes calldata outputs,
        bytes calldata proof
    ) private view returns (ProofStatus) {
        if (!_codeMatches(e, adapter, target)) return ProofStatus.Unverifiable;

        if (commitments.length != e.lanes || outputs.length != uint256(e.lanes) * e.outputSize) {
            return ProofStatus.Invalid;
        }

        return _call(
            e,
            adapter,
            verifyGas,
            abi.encodeCall(IProofAdapter.verify, (target, e.vkHash, e.outputSize, commitments, outputs, proof))
        );
    }

    /// @dev The code that will run must be the registered code, at whatever addresses the caller
    /// named. Reading the hashes also warms both accounts for the calls that follow.
    function _codeMatches(VerifierEntry memory e, address adapter, address target) private view returns (bool) {
        if (adapter.codehash != e.adapterCodeHash) return false;
        // An entry without a target asks for address(0) itself: an account that does not exist also
        // has code hash 0.
        if (e.targetCodeHash == bytes32(0)) return target == address(0);
        return target.codehash == e.targetCodeHash;
    }

    /// @dev Call the adapter with exactly `verifyGas` and classify its answer against that amount.
    function _call(VerifierEntry memory e, address adapter, uint256 verifyGas, bytes memory callData)
        private
        view
        returns (ProofStatus)
    {
        if (verifyGas < e.minVerifyGas) revert GasBelowMinimum(e.minVerifyGas, verifyGas);
        // A call can pass on at most 63/64 of the gas that is left. Require enough that the adapter
        // receives `verifyGas` in full. Written so that no `verifyGas` can overflow.
        uint256 available = gasleft();
        if (verifyGas > available || available - verifyGas < verifyGas / 63 + CALL_MARGIN) {
            revert InsufficientGasForVerifier(verifyGas, available);
        }

        bool answered;
        uint256 word;
        uint256 used;
        assembly ("memory-safe") {
            // Defensive: a result is read only if exactly 32 bytes came back, which overwrites
            // this word in full.
            mstore(0x00, 0)
            let before := gas()
            let success := staticcall(verifyGas, adapter, add(callData, 0x20), mload(callData), 0x00, 0x20)
            used := sub(before, gas())
            answered := and(success, eq(returndatasize(), 0x20))
            word := mload(0x00)
        }
        if (!answered) return ProofStatus.Unverifiable;
        if (word == 1) return ProofStatus.Valid;
        // `used` also counts the few gas units of the call instruction itself, which errs towards
        // Unverifiable, never towards Invalid.
        if (word == 0 && used < verifyGas - verifyGas / 16) return ProofStatus.Invalid;
        return ProofStatus.Unverifiable;
    }
}
