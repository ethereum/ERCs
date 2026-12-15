// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC8527} from "../ERC8527.sol";
import {ERC8527Consolidations} from "../utils/ERC8527Consolidations.sol";

/// @title ERC8527Consolidation: the module that opens consolidation
/// @notice Consolidation belongs to the core interface ("Consolidation" in the draft), and the core contract ERC8527
///         keeps it closed by default: defragmentSlices always reverts.
///         A token that inherits this module opens consolidation: a holder moves its scattered units onto one slice
///         of newly issued consecutive serials, and the correspondence between old and new serials is recorded in
///         the contract and queried with consolidatedSpanAt. This module overrides these two functions of the core
///         and does not correspond to a separate interface, so it does not change supportsInterface.
///         When the freezing extension is inherited as well, freezes and unfreezes propagate along these records to
///         successors ("Freezing and consolidation" in the draft; the propagation is done in the freezing
///         extension, which reads the records through the core hook _successorPieces); when the classification
///         extension is inherited as well, the new serials keep the class of the old serials
///         ("Classes and consolidation" in the draft).
///
/// @dev Who can consolidate, and which consolidations are refused, is decided by the three virtual functions below
///      (clause 7 of "Consolidation" in the draft); a token overrides them to set its deployment parameters:
///      - _authorizeConsolidation(caller): by default any holder can consolidate its own units.
///      - _minConsolidationSlices(): how many groups a consolidation has to include at least, 1 by default. The
///        number of groups is the number of slices that are not adjacent to one another: a slice that starts
///        where the previous one ends belongs to the previous group. Groups are counted because adjacent slices
///        leave only one consolidation record, so splitting one slice into several adjacent slices and naming
///        them separately does not make up the number of groups.
///      - _consolidationThreshold(): only accounts whose number of slices (sliceCount) exceeds it can consolidate;
///        0 by default, that is, no limit.
///      This contract has no function for consolidating on behalf of another account.
///
///      The checks are made in this order: permission to call, the account's slice threshold, the form of the
///      arguments and whether the serials are issued (the same as transferSlices), whether the serials are held
///      by the caller, the number of groups, freezes and classes. So when the serials named include some that are
///      not held by the caller and some that are frozen, the call reverts with ERC8527NotHeld.
///
///      Storage (see ERC8527Consolidations): one storage slot per record, plus a 256-ary bitmap tree keyed by old
///      start; the tree is expanded only where it branches, so when old starts are sparse each record mostly
///      creates only one new slot in the tree. Slices of one consolidation that are adjacent to one another
///      become one record; records of different consolidations are not merged. consolidatedSpanAt joins, at query
///      time, the records that follow immediately in both the old serials and the successors, but at most 32
///      more records after the record that contains the serial (ERC8527Consolidations.MAX_SPAN_EXTENSION), so the
///      cost of one query is bounded; when more records follow one another, the span returned is shorter than the
///      longest one, which clause 10 of "Consolidation" in the draft allows.
///      Transfers by amount, transferSlices and forced operations do not read the consolidation records, and their
///      cost is not affected by this module.
///
///      ERC8527Consolidations is a library deployed separately and linked by the token, so its code does not count
///      toward the token's size (EIP-170 limits it to 24,576 bytes):
///      - _consolidate calls consolidation twice through _consolidationCall: first to check the form of the
///        arguments and whether the serials are issued, then, once all checks have passed and the new serials have
///        been issued, to write the records and emit SliceConsolidated. The two calls share one piece of calling
///        code;
///      - consolidatedSpanAt calls spanAt, and during freeze propagation _successorPieces calls successorsOf, one
///        DELEGATECALL each.
///      So a consolidation makes two DELEGATECALLs to this library; with the slice stack backend, removing the
///      named serials from each pile that has to be scanned takes one more each (the library ERC8527StackBatch; see
///      the end of ERC8527HoldingsStack).
abstract contract ERC8527Consolidation is ERC8527 {
    using ERC8527Consolidations for ERC8527Consolidations.Records;

    /// @notice The number of groups of a consolidation (the number of slices not adjacent to one another) is less
    ///         than the minimum number of groups that the implementation requires.
    error ERC8527ConsolidationTooFewSlices(uint256 slices, uint256 minSlices);
    /// @notice The account's number of slices does not exceed the threshold set by the implementation, so it cannot
    ///         consolidate.
    error ERC8527ConsolidationNotFragmented(address account, uint256 sliceCount, uint256 threshold);

    ERC8527Consolidations.Records private _consolidations;

    // ───────────────────────── The two consolidation functions of IERC8527 ─────────────────────────

    function defragmentSlices(uint256[] calldata starts, uint256[] calldata amounts)
        public
        virtual
        override
        returns (uint256 newStart)
    {
        _authorizeConsolidation(msg.sender);
        return _consolidate(msg.sender, starts, amounts);
    }

    function consolidatedSpanAt(uint256 serial)
        public
        view
        virtual
        override
        returns (bool consolidated, uint256 successor, uint256 length)
    {
        return _consolidations.spanAt(serial, serialsIssued());
    }

    // ───────────────────────── Hooks for deployment parameters ─────────────────────────

    /// @dev Whether caller can consolidate its own units. Reverts if not. By default any holder can.
    function _authorizeConsolidation(address caller) internal view virtual {
        caller;
    }

    /// @dev How many groups (slices not adjacent to one another) a consolidation has to include at least.
    function _minConsolidationSlices() internal view virtual returns (uint256) {
        return 1;
    }

    /// @dev Only accounts whose sliceCount exceeds it can consolidate; 0 means no limit.
    function _consolidationThreshold() internal view virtual returns (uint256) {
        return 0;
    }

    // ───────────────────────── Internal operations ─────────────────────────

    /// @dev Consolidates the slices (starts[i], amounts[i]) held by account and returns the first new serial. Does
    ///      not check permission to call.
    function _consolidate(address account, uint256[] calldata starts, uint256[] calldata amounts)
        internal
        virtual
        returns (uint256 newStart)
    {
        uint256 threshold = _consolidationThreshold();
        if (threshold != 0) {
            uint256 c = sliceCount(account);
            if (c <= threshold) revert ERC8527ConsolidationNotFragmented(account, c, threshold);
        }
        (uint256[] memory los, uint256[] memory his, uint256 value, uint256 groups) =
            _consolidationCall(account, starts, amounts, serialsIssued(), false);
        _detachSlices(account, starts, amounts, los, his, value);
        uint256 minSlices = _minConsolidationSlices();
        if (groups < minSlices) revert ERC8527ConsolidationTooFewSlices(groups, minSlices);
        bytes32 pile = _consolidationPile(account, starts, amounts);
        newStart = _issueConsolidated(account, value, pile);
        _consolidationCall(account, starts, amounts, newStart, true);
        _afterConsolidation(newStart, value, pile);
    }

    /// @dev The call to the linked library function ERC8527Consolidations.consolidation (one DELEGATECALL): with write
    ///      false it checks the arguments and returns the endpoints of the slices, the sum of the amounts and the
    ///      number of groups; with write true it writes the records and emits SliceConsolidated.
    ///      Both calls in _consolidate go through here, so the token has only one copy of the calling code.
    function _consolidationCall(
        address account,
        uint256[] calldata starts,
        uint256[] calldata amounts,
        uint256 issued,
        bool write
    ) private returns (uint256[] memory, uint256[] memory, uint256, uint256) {
        return _consolidations.consolidation(account, starts, amounts, issued, write);
    }

    /// @dev The pile where the named serials belong; it has to be the same for all of them and must not be the
    ///      frozen pile (clause 1 of "Freezing and consolidation" and clause 1 of "Classes and consolidation" in the
    ///      draft). In this implementation the pile where a serial that is not frozen belongs is its class, so
    ///      "the same pile" means "the same class".
    ///      Otherwise reverts with ERC8527NotConsolidatable(account, starts[i], amounts[i]), where slice i is the
    ///      first slice that contains a frozen serial or a serial whose class differs from that of the serial
    ///      starts[0]. When there are no restrictions attached to serials, no check is needed.
    function _consolidationPile(address account, uint256[] calldata starts, uint256[] calldata amounts)
        private
        view
        returns (bytes32 pile)
    {
        if (!_hasRestrictions()) return _DEFAULT_PILE;
        (,, pile) = _segmentAt(starts[0]);
        for (uint256 k; k < starts.length; ++k) {
            uint256 x = starts[k];
            uint256 b = x + amounts[k];
            while (x < b) {
                (, uint256 hi, bytes32 q) = _segmentAt(x);
                if (q != pile || q == _FROZEN_PILE) revert ERC8527NotConsolidatable(account, starts[k], amounts[k]);
                x = hi;
            }
        }
    }

    // ───────────────────────── Hooks of the core ─────────────────────────

    function _successorPieces(uint256 start, uint256 end)
        internal
        view
        virtual
        override
        returns (uint256[] memory, uint256[] memory)
    {
        return _consolidations.successorsOf(start, end);
    }
}
