// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC8527HoldingsArray} from "./ERC8527HoldingsArray.sol";

/// @title ERC8527HoldingsStack
/// @notice Slice stack: a newly received slice is pushed on top of the stack, and is merged with the top slice when
///         adjacent to it; a transfer by amount takes from the top of the stack, that is, last-in-first-out.
/// @dev Cost profile:
///      - Receiving a slice and transferring out a slice both have constant cost.
///      - Locating by serial (transferSlices, forced operations) scans the whole pile, at a cost that grows linearly
///        with the number of slices of the account.
///      - Slices are merged only with the top of the stack, so receiving units adjacent to an older slice still
///        increases the number of slices.
///
///      The selection rule for selection by amount is set by the deployment parameter selectionWindow, stored as an
///      immutable: it cannot be changed after deployment, and transfers read no extra storage for it:
///      - 0: the default rule, take from the top of the stack, that is, last-in-first-out.
///      - W >= 1: the second rule, "best fit in a bounded window", which looks only at the at most W slices on top
///        of the stack (defined in the notes at the top of ERC8527).
///        With W = 1 the result is the same as under the default rule, but the code of the second rule runs, which
///        costs slightly more; when W is not less than the number of slices in the pile, it is a best fit over the
///        whole pile, and each pick reads the whole pile.
///      When a slice in the middle of the window is taken whole, _removeAt moves the top slice into its position and
///      then pops the top of the stack; when only part of it is taken, the lower remainder stays in place.
///      So taking units shuffles the order only inside the window, and the slices below the window stay in the
///      order in which they were received.
///
///      For consolidation, the scan that removes several slices by serial in one go (_removeSerialsBatch) is in
///      the library ERC8527StackBatch at the end of this file, which is deployed separately and linked by the
///      token, so its code does not count toward the token's size; transfers by amount, transferSlices and forced
///      operations do not call it.
abstract contract ERC8527HoldingsStack is ERC8527HoldingsArray {
    /// @dev The window size W of the second rule; 0 means the default rule.
    uint256 private immutable _window;

    constructor(uint256 selectionWindow) {
        _window = selectionWindow;
    }

    function _selectionWindow() internal view virtual override returns (uint256) {
        return _window;
    }

    function _addRange(address account, bytes32 pile, uint256 n, uint256 start, uint256 len)
        internal
        virtual
        override
        returns (uint256)
    {
        if (n != 0) {
            (uint256 ts, uint256 tl) = _rangeAt(account, pile, n - 1);
            if (ts + tl == start) {
                _writeRange(account, pile, n - 1, ts, tl + len);
                return n;
            }
            if (start + len == ts) {
                _writeRange(account, pile, n - 1, start, tl + len);
                return n;
            }
        }
        _writeRange(account, pile, n, start, len);
        return n + 1;
    }

    /// @dev Pushes the slices onto the stack one by one in the given order.
    function _addRanges(
        address account,
        bytes32 pile,
        uint256 n,
        uint256[] memory starts,
        uint256[] memory lens,
        uint256 m
    ) internal virtual override returns (uint256) {
        for (uint256 i; i < m; ++i) {
            n = _addRange(account, pile, n, starts[i], lens[i]);
        }
        return n;
    }

    /// @dev The lower remainder stays in place and the upper remainder is appended at the end; when nothing remains
    ///      on either side, the last slice is moved into this position.
    function _removeAt(address account, bytes32 pile, uint256 n, uint256 i, uint256 lo, uint256 hi)
        internal
        virtual
        override
        returns (uint256)
    {
        (uint256 s, uint256 len) = _rangeAt(account, pile, i);
        uint256 e = s + len;
        if (s < lo) {
            _writeRange(account, pile, i, s, lo - s);
            if (hi < e) {
                _writeRange(account, pile, n, hi, e - hi);
                return n + 1;
            }
            return n;
        }
        if (hi < e) {
            _writeRange(account, pile, i, hi, e - hi);
            return n;
        }
        if (i != n - 1) _copyRange(account, pile, n - 1, i);
        _clearRange(account, pile, n - 1);
        return n - 1;
    }

    /// @dev Scans the whole pile from the top of the stack downward.
    function _removeSerials(address account, bytes32 pile, uint256 n, uint256 lo, uint256 hi)
        internal
        virtual
        override
        returns (uint256 newN, uint256 removed)
    {
        uint256 want = hi - lo;
        newN = n;
        for (uint256 idx = n; idx != 0 && removed < want; --idx) {
            uint256 i = idx - 1;
            (uint256 s, uint256 len) = _rangeAt(account, pile, i);
            uint256 e = s + len;
            if (s >= hi || e <= lo) continue;
            uint256 ps = s > lo ? s : lo;
            uint256 pe = e < hi ? e : hi;
            newN = _removeAt(account, pile, newN, i, ps, pe);
            removed += pe - ps;
        }
    }

    /// @dev Scans once from the top of the stack downward; for each slice, finds by binary search the given slices
    ///      that intersect it; stops once want serials have been removed.
    ///      The scan is in the linked library ERC8527StackBatch (at the end of this file), one DELEGATECALL; the
    ///      library reads and writes the storage of this pile directly.
    ///      Memory in the library does not come back to the caller, so the library returns got, and it is copied
    ///      back into the caller's array.
    function _removeSerialsBatch(
        address account,
        bytes32 pile,
        uint256 n,
        uint256[] memory los,
        uint256[] memory his,
        uint256[] memory got,
        uint256 want
    ) internal virtual override returns (uint256 newN, uint256 total) {
        uint256[] memory g;
        (newN, total, g) = ERC8527StackBatch.removeBatch(_pileSlots(account, pile), n, los, his, got, want);
        for (uint256 k; k < g.length; ++k) {
            got[k] = g[k];
        }
    }
}

/// @title ERC8527StackBatch: removing several slices by serial in one go for the slice stack backend (a library
///        deployed separately and linked by the token)
/// @notice Only consolidation uses it: ERC8527._detachSlices -> _removeBatchFromAll -> _removeFromPileBatch
///         -> ERC8527HoldingsStack._removeSerialsBatch -> removeBatch, one DELEGATECALL for each pile that is not
///         empty.
///         The function is external, so its code does not count toward the token's size (EIP-170 limits it to
///         24,576 bytes); it reads and writes the token's own storage (the storage reference among the parameters,
///         that is, the "index -> slice" mapping of this pile in ERC8527HoldingsArray).
/// @dev The rule for removing from a slice is the same as in ERC8527HoldingsStack._removeAt, of which this is a
///      copy: transfers use the copy in the contract and do not call the library.
///      The storage format is the same as in ERC8527HoldingsArray: one slot per slice, with the start in the high
///      128 bits and the length in the low 128 bits.
library ERC8527StackBatch {
    /// @notice Removes from the pile slots, which has n slices, the serials that fall within the slices
    ///         [los[j], his[j]); the number removed for slice j is added to got[j], and it stops once want serials
    ///         have been removed. Returns the new number of slices, the total removed by this call and the updated
    ///         got. For the requirements on the slices, see ERC8527Holdings._removeSerialsBatch.
    function removeBatch(
        mapping(uint256 => uint256) storage slots,
        uint256 n,
        uint256[] memory los,
        uint256[] memory his,
        uint256[] memory got,
        uint256 want
    ) external returns (uint256 newN, uint256 total, uint256[] memory) {
        newN = n;
        for (uint256 idx = n; idx != 0 && total < want; --idx) {
            uint256 removed;
            (newN, removed) = _cutRange(slots, newN, idx - 1, los, his, got);
            total += removed;
        }
        return (newN, total, got);
    }

    /// @dev Removes from the slice at index i the parts that intersect the given slices. Takes from high to low:
    ///      _removeAt leaves the lower remainder at index i and appends the upper remainder at the end (a position
    ///      already visited).
    function _cutRange(
        mapping(uint256 => uint256) storage slots,
        uint256 n,
        uint256 i,
        uint256[] memory los,
        uint256[] memory his,
        uint256[] memory got
    ) private returns (uint256 newN, uint256 removed) {
        newN = n;
        uint256 v = slots[i];
        uint256 s = v >> 128;
        uint256 e = s + (v & type(uint128).max);
        for (uint256 j = _countStartsBelow(los, e); j != 0; --j) {
            if (his[j - 1] <= s) break;
            uint256 ps = los[j - 1] > s ? los[j - 1] : s;
            uint256 pe = his[j - 1] < e ? his[j - 1] : e;
            newN = _removeAt(slots, newN, i, ps, pe);
            got[j - 1] += pe - ps;
            removed += pe - ps;
            // The start of this slice has been reached: lower given slices cannot intersect it (when the whole
            // slice was taken, index i now holds a different slice).
            if (ps == s) break;
        }
    }

    /// @dev A copy of ERC8527HoldingsStack._removeAt: the lower remainder stays in place and the upper remainder is
    ///      appended at the end; when nothing remains on either side, the last slice is moved into this position.
    function _removeAt(mapping(uint256 => uint256) storage slots, uint256 n, uint256 i, uint256 lo, uint256 hi)
        private
        returns (uint256)
    {
        uint256 v = slots[i];
        uint256 s = v >> 128;
        uint256 e = s + (v & type(uint128).max);
        if (s < lo) {
            slots[i] = (s << 128) | (lo - s);
            if (hi < e) {
                slots[n] = (hi << 128) | (e - hi);
                return n + 1;
            }
            return n;
        }
        if (hi < e) {
            slots[i] = (hi << 128) | (e - hi);
            return n;
        }
        if (i != n - 1) slots[i] = slots[n - 1];
        delete slots[n - 1];
        return n - 1;
    }

    /// @dev The number of given slices whose start is less than x (los is in ascending order).
    function _countStartsBelow(uint256[] memory los, uint256 x) private pure returns (uint256 lo) {
        uint256 hi = los.length;
        while (lo < hi) {
            uint256 mid = (lo + hi) >> 1;
            if (los[mid] < x) lo = mid + 1;
            else hi = mid;
        }
    }
}
