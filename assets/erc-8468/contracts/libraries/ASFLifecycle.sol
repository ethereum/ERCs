// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.21;

import {ASFTypes as T} from "../ASFTypes.sol";
import {ASFErrors} from "../ASFErrors.sol";
import {IASFBindingRegistry} from "../interfaces/IASFBindingRegistry.sol";
import {IASFSpecificationRegistry} from "../interfaces/IASFSpecificationRegistry.sol";
import {ASFEvaluation} from "./ASFEvaluation.sol";

/// @title  ASFLifecycle — the writes of the Safety Binding registry
/// @notice Holds `adopt` (Section 7, registry rules 1 to 6), the transitions `suspend`, `resume` and `terminate`
///         (Section 8) and the standing stops of Section 8.5 (`liftStop`, `setStopLifter`). The registry links this
///         library externally and delegates its writes to it with its own storage, for the same reason as
///         `ASFEvaluation`: the registry's deployed code must stay below the per-transaction gas cap of networks
///         that meter code deposit heavily. `msg.sender` is the registry's caller (DELEGATECALL), events are
///         emitted by the registry, and the behaviour is the one the ERC states.
library ASFLifecycle {
    /// @dev Section 3.3: keccak256(abi.encode(chainId, bindingRegistry, adopter, subjectKey, scopeKey, specRegistry,
    ///      specId, version, salt)); `address(this)` is the registry, since the library runs through DELEGATECALL.
    function computeBindingId(address adopter, T.BindingInput calldata input) internal view returns (bytes32) {
        return keccak256(
            abi.encode(
                block.chainid,
                address(this),
                adopter,
                input.subjectKey,
                input.scopeKey,
                input.specRegistry,
                input.specId,
                input.version,
                input.salt
            )
        );
    }

    function adopt(T.Store storage s, T.BindingInput calldata input) external returns (bytes32 bindingId) {
        bindingId = computeBindingId(msg.sender, input);
        T.Binding storage b = s.bindings[bindingId];
        if (b.state != T.BindingState.None) revert ASFErrors.BindingExists();
        checkWindowAndPin(input);
        uint8 depth = derivedDepth(s, input);
        storeInterveners(s, bindingId, input.interveners);
        write(b, input, depth);
        s.bySubject[input.subjectKey][msg.sender].push(bindingId);
        s.byScope[input.scopeKey][msg.sender].push(bindingId);
        emit IASFBindingRegistry.BindingCreated(
            bindingId,
            msg.sender,
            input.subjectKey,
            input.scopeKey,
            input.specRegistry,
            input.specId,
            input.version,
            input.contentHash,
            input.parentBindingId
        );
        emit IASFBindingRegistry.BindingStateChanged(
            bindingId, T.BindingState.None, T.BindingState.Active, 0, bytes32(0), msg.sender, bytes32(0)
        );
    }

    /// @dev Validity window (validUntil exclusive, 0 = open-ended) and the pinned specification version: the
    ///      registry must be queryable and the content hash must match.
    function checkWindowAndPin(T.BindingInput calldata input) internal view {
        if (input.validUntil != 0) {
            if (input.validUntil <= block.timestamp) revert ASFErrors.InvalidValidity();
            if (input.validFrom != 0 && input.validUntil <= input.validFrom) revert ASFErrors.InvalidValidity();
        }
        if (!ASFEvaluation.supportsSpecRegistry(input.specRegistry)) revert ASFErrors.SpecRegistryNotSupported();
        bytes32 pinned;
        try IASFSpecificationRegistry(input.specRegistry).versionOf(input.specId, input.version) returns (
            T.SpecificationVersion memory got
        ) {
            pinned = got.contentHash;
        } catch {
            revert ASFErrors.UnknownVersion();
        }
        if (pinned == bytes32(0) || pinned != input.contentHash) revert ASFErrors.ContentHashMismatch();
    }

    /// @dev Derived binding (Section 9.1): same pinned version, window inside the parent's, bounded depth.
    function derivedDepth(T.Store storage s, T.BindingInput calldata input) internal view returns (uint8) {
        if (input.parentBindingId == bytes32(0)) return 0;
        T.Binding storage p = s.bindings[input.parentBindingId];
        if (p.state != T.BindingState.Active) revert ASFErrors.ParentNotActive();
        if (p.specRegistry != input.specRegistry || p.specId != input.specId || p.version != input.version) {
            revert ASFErrors.ParentMismatch();
        }
        if (p.validUntil != 0 && (input.validUntil == 0 || input.validUntil > p.validUntil)) {
            revert ASFErrors.ParentWindowExceeded();
        }
        if (p.depth >= T.MAX_DEPTH) revert ASFErrors.DepthExceeded();
        return p.depth + 1;
    }

    /// @dev Interveners (registry rule 5): non-zero, not the adopter, no duplicates, rights in range, at most sixteen.
    function storeInterveners(T.Store storage s, bytes32 bindingId, T.Intervener[] calldata list) internal {
        uint256 n = list.length;
        if (n > T.MAX_INTERVENERS) revert ASFErrors.TooManyInterveners();
        for (uint256 i = 0; i < n; i++) {
            T.Intervener calldata iv = list[i];
            if (iv.account == address(0)) revert ASFErrors.ZeroIntervener();
            if (iv.account == msg.sender) revert ASFErrors.DuplicateIntervener();
            if (iv.rights == 0 || iv.rights > T.RIGHT_ALL) revert ASFErrors.InvalidRights();
            if (s.rights[bindingId][iv.account] != 0) revert ASFErrors.DuplicateIntervener();
            s.rights[bindingId][iv.account] = iv.rights;
            s.interveners[bindingId].push(iv);
        }
    }

    function write(T.Binding storage b, T.BindingInput calldata input, uint8 depth) internal {
        b.adopter = msg.sender;
        b.subjectKey = input.subjectKey;
        b.scopeKey = input.scopeKey;
        b.specRegistry = input.specRegistry;
        b.specId = input.specId;
        b.version = input.version;
        b.contentHash = input.contentHash;
        b.paramsHash = input.paramsHash;
        b.paramsLocator = input.paramsLocator;
        b.authorityRef = input.authorityRef;
        b.enforcement = input.enforcement;
        b.validFrom = input.validFrom;
        b.validUntil = input.validUntil;
        b.parentBindingId = input.parentBindingId;
        b.depth = depth;
        b.createdAt = uint64(block.timestamp);
        b.stateChangedAt = uint64(block.timestamp);
        b.state = T.BindingState.Active;
    }

    /// @dev The rights of `account` on a binding: the adopter holds all three; others what the binding granted.
    function rightsOf(T.Store storage s, bytes32 bindingId, address account) internal view returns (uint8) {
        T.Binding storage b = s.bindings[bindingId];
        if (b.state == T.BindingState.None) return 0;
        if (account == b.adopter) return T.RIGHT_ALL;
        return s.rights[bindingId][account];
    }

    function suspend(T.Store storage s, bytes32 bindingId, uint8 restrictions, bytes32 responseRef, bytes32 reasonRef)
        external
    {
        T.Binding storage b = existing(s, bindingId);
        if (restrictions == 0 || restrictions > T.RESTRICT_ALL) revert ASFErrors.InvalidRestriction();
        if (rightsOf(s, bindingId, msg.sender) & T.RIGHT_SUSPEND == 0) revert ASFErrors.NotAuthorized();
        if (b.state == T.BindingState.Active) {
            b.state = T.BindingState.Suspended;
            b.restrictions = restrictions;
            b.responseRef = responseRef;
            b.suspendedBy = msg.sender;
            b.stateChangedAt = uint64(block.timestamp);
            uint64 start = ++s.recordStarts[bindingId];
            // the adopter's own suspension is its share of the record (Section 8.1); an intervener's suspension is
            // also recorded into its standing stop against the adopter for the subject and the specification: it is
            // not escaped by holding or creating another binding (Section 8.5); the intervener holds the record until
            // that stop is next lifted (Section 8.1)
            if (msg.sender == b.adopter) {
                s.adopterShares[bindingId] = restrictions;
            } else {
                writeHold(s, bindingId, b, start, restrictions);
                recordStop(s, b, bindingId, restrictions, responseRef);
            }
            emit IASFBindingRegistry.BindingStateChanged(
                bindingId, T.BindingState.Active, T.BindingState.Suspended, restrictions, responseRef, msg.sender, reasonRef
            );
            return;
        }
        // An intervener's suspension is never blocked, neither by an existing suspension nor by termination
        // (Section 8.1). The adopter's own suspension of a Terminated record stays an invalid transition.
        if (b.state == T.BindingState.Terminated) {
            if (msg.sender == b.adopter) revert ASFErrors.InvalidState();
            // Terminated is terminal and the record does not change; the intervener's stop is recorded through it,
            // so that terminating a binding before an intervener's suspension lands does not escape the stop
            recordStop(s, b, bindingId, restrictions, responseRef);
            emit IASFBindingRegistry.BindingStateChanged(
                bindingId, T.BindingState.Terminated, T.BindingState.Terminated, b.restrictions, b.responseRef, msg.sender, reasonRef
            );
            return;
        }
        // Suspended -> Suspended. A suspension never narrows what the adopter or an intervener holds the record with.
        // The adopter's adds to its share, which only a resumption clears. On a record that interveners hold, an
        // intervener's makes it one of the holders (its earlier suspensions of the record since its last start, if
        // it still holds it, and this one), and the record's set is the adopter's share and its holders' sets.
        // Either way the record keeps its holders and the document of the account whose suspension started it
        // (`suspendedBy`), which replaces it when it supplies a non-zero one. A record that no intervener holds (one
        // carrying the adopter's own suspension, or one whose holders have all withdrawn) starts afresh from an
        // intervener's suspension, with the intervener's set and document and the adopter's share; the set its last
        // holder left, which no account holds it with any more, is not kept.
        (uint8 live, bool held) = ASFEvaluation.recordSet(s, bindingId, b);
        if (msg.sender == b.adopter || held) {
            if (msg.sender == b.adopter) {
                s.adopterShares[bindingId] |= restrictions;
            } else {
                (bool holding, uint8 own) = ASFEvaluation.holdOf(s, bindingId, b, msg.sender);
                writeHold(s, bindingId, b, s.recordStarts[bindingId], holding ? own | restrictions : restrictions);
            }
            b.restrictions = live | restrictions;
            if (b.suspendedBy == msg.sender && responseRef != bytes32(0)) b.responseRef = responseRef;
        } else {
            writeHold(s, bindingId, b, ++s.recordStarts[bindingId], restrictions);
            b.restrictions = s.adopterShares[bindingId] | restrictions;
            b.suspendedBy = msg.sender;
            b.responseRef = responseRef;
        }
        b.stateChangedAt = uint64(block.timestamp);
        if (msg.sender != b.adopter) recordStop(s, b, bindingId, restrictions, responseRef);
        emit IASFBindingRegistry.BindingStateChanged(
            bindingId, T.BindingState.Suspended, T.BindingState.Suspended, b.restrictions, b.responseRef, msg.sender, reasonRef
        );
    }

    /// @dev A new stop when none stands; otherwise the union of the response sets, the latest binding and the
    ///      latest response document supplied. A later suspension never narrows or replaces a standing stop.
    function recordStop(T.Store storage s, T.Binding storage b, bytes32 bindingId, uint8 restrictions, bytes32 responseRef)
        internal
    {
        T.Stop storage stop = s.stops[stopKeyOf(b, msg.sender)];
        if (stop.bindingId == bytes32(0)) {
            stop.restrictions = restrictions;
            stop.since = uint64(block.timestamp);
        } else {
            stop.restrictions |= restrictions;
        }
        stop.bindingId = bindingId;
        if (responseRef != bytes32(0)) stop.responseRef = responseRef;
        emit IASFBindingRegistry.StopRecorded(
            b.adopter, b.subjectKey, b.specRegistry, b.specId, msg.sender, bindingId, stop.restrictions, stop.responseRef
        );
    }

    function resume(T.Store storage s, bytes32 bindingId, bytes32 reasonRef) external {
        T.Binding storage b = existing(s, bindingId);
        if (b.state != T.BindingState.Suspended) revert ASFErrors.InvalidState();
        if (rightsOf(s, bindingId, msg.sender) & T.RIGHT_RESUME == 0) revert ASFErrors.NotAuthorized();
        // an intervener's suspension is not the adopter's to lift while that intervener holds the record: the
        // adopter's resumption then withdraws its own share and leaves the record suspended at its holders' sets,
        // and there is nothing for it to withdraw when its share is empty (Section 8.1)
        (, bool held) = ASFEvaluation.recordSet(s, bindingId, b);
        if (msg.sender == b.adopter && held) {
            if (s.adopterShares[bindingId] == 0) revert ASFErrors.NotAuthorized();
            delete s.adopterShares[bindingId];
            (uint8 rest,) = ASFEvaluation.recordSet(s, bindingId, b);
            b.restrictions = rest;
            b.stateChangedAt = uint64(block.timestamp);
            emit IASFBindingRegistry.BindingStateChanged(
                bindingId, T.BindingState.Suspended, T.BindingState.Suspended, rest, b.responseRef, msg.sender, reasonRef
            );
            return;
        }
        // the stop is the intervener's: a resumption lifts the stop of the intervener whose suspension started the
        // record only while that intervener holds it and when that intervener, or the lifter it named, is the one
        // resuming; another holder of the resume right reopens the record and nothing more
        address by = b.suspendedBy;
        if (by != b.adopter && (msg.sender == by || msg.sender == s.stopLifters[by])) {
            (bool holding,) = ASFEvaluation.holdOf(s, bindingId, b, by);
            if (holding) lift(s, stopKeyOf(b, by), b, by, reasonRef);
        }
        delete s.adopterShares[bindingId];
        b.state = T.BindingState.Active;
        b.restrictions = 0;
        b.responseRef = bytes32(0);
        b.suspendedBy = address(0);
        b.stateChangedAt = uint64(block.timestamp);
        emit IASFBindingRegistry.BindingStateChanged(
            bindingId, T.BindingState.Suspended, T.BindingState.Active, 0, bytes32(0), msg.sender, reasonRef
        );
    }

    function liftStop(
        T.Store storage s,
        address adopter,
        bytes32 subjectKey,
        address specRegistry,
        bytes32 specId,
        address intervener,
        bytes32 reasonRef
    ) external {
        if (msg.sender != intervener && msg.sender != s.stopLifters[intervener]) revert ASFErrors.NotAuthorized();
        bytes32 key = T.stopKey(adopter, subjectKey, specRegistry, specId, intervener);
        if (s.stops[key].bindingId == bytes32(0)) revert ASFErrors.InvalidState();
        clearStop(s, key);
        emit IASFBindingRegistry.StopLifted(adopter, subjectKey, specRegistry, specId, intervener, msg.sender, reasonRef);
    }

    function lift(T.Store storage s, bytes32 key, T.Binding storage b, address intervener, bytes32 reasonRef) internal {
        clearStop(s, key);
        emit IASFBindingRegistry.StopLifted(
            b.adopter, b.subjectKey, b.specRegistry, b.specId, intervener, msg.sender, reasonRef
        );
    }

    /// @dev Lifting ends the stop and the intervener's holds on every record its suspensions were recorded into: a
    ///      stop recorded later under the same key holds only the records it is recorded into after that (Section
    ///      8.1). The lift's sequence number tells, for a record whose holders have all withdrawn, which was last.
    function clearStop(T.Store storage s, bytes32 key) internal {
        delete s.stops[key];
        uint64 seq = ++s.liftCount;
        s.liftSeqs[key][s.stopEpochs[key]] = seq;
        unchecked {
            s.stopEpochs[key] += 1;
        }
    }

    /// @dev Records the caller's hold on a suspended record: the record's start, the epoch of the caller's stop for
    ///      the record's adopter, subject and specification, and the set of its suspensions of the record.
    function writeHold(T.Store storage s, bytes32 bindingId, T.Binding storage b, uint64 start, uint8 set) internal {
        uint64 epoch = s.stopEpochs[stopKeyOf(b, msg.sender)];
        s.holds[bindingId][msg.sender] = (uint256(start) << 72) | (uint256(epoch) << 8) | uint256(set);
    }

    function setStopLifter(T.Store storage s, address lifter) external {
        s.stopLifters[msg.sender] = lifter;
        emit IASFBindingRegistry.StopLifterSet(msg.sender, lifter);
    }

    function terminate(T.Store storage s, bytes32 bindingId, bytes32 reasonRef) external {
        T.Binding storage b = existing(s, bindingId);
        if (b.state == T.BindingState.Terminated) revert ASFErrors.InvalidState();
        if (rightsOf(s, bindingId, msg.sender) & T.RIGHT_TERMINATE == 0) revert ASFErrors.NotAuthorized();
        T.BindingState previous = b.state;
        // the suspension fields are kept: a terminated record shows the stop it carried, and a standing stop
        // recorded through it stands until lifted (Section 8.5)
        b.state = T.BindingState.Terminated;
        b.stateChangedAt = uint64(block.timestamp);
        emit IASFBindingRegistry.BindingStateChanged(
            bindingId, previous, T.BindingState.Terminated, 0, bytes32(0), msg.sender, reasonRef
        );
    }

    function existing(T.Store storage s, bytes32 bindingId) internal view returns (T.Binding storage b) {
        b = s.bindings[bindingId];
        if (b.state == T.BindingState.None) revert ASFErrors.UnknownBinding();
    }

    function stopKeyOf(T.Binding storage b, address intervener) internal view returns (bytes32) {
        return T.stopKey(b.adopter, b.subjectKey, b.specRegistry, b.specId, intervener);
    }
}
