// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {IATBRegistry} from "../interfaces/IATBRegistry.sol";
import {ChartAccount, Seal, QuantityRow, Stream, Measurement} from "../ATBTypes.sol";
import {JournalState, Movement, QuantityMovement, Holding} from "./ATBJournalState.sol";
import {ATBMerkle} from "./ATBMerkle.sol";
import "../ATBErrors.sol";

/// @title ATB journal sealing (external library of the Tier B reference implementation)
/// @notice The sealing of Section 6.4 and the quantity register rows. Called by delegatecall from ATBJournal, so
///         the event below is emitted by the journal's address; it repeats the declaration of IATBJournal.
library ATBJournalSealing {
    event PeriodSealed(
        uint256 indexed streamId,
        uint32 indexed periodIndex,
        bytes32 journalRoot,
        uint32 postingCount,
        bytes32 trialBalanceRoot,
        bytes32 quantityRoot,
        uint256 debitTotal,
        uint256 creditTotal
    );

    function sealPeriod(JournalState storage s, address registry, uint256 streamId, uint32 periodIndex)
        external
        returns (Seal memory seal)
    {
        bytes32 chartId = s.chartOf[streamId];
        if (chartId == bytes32(0)) revert StreamNotBound(streamId);
        Stream memory st = IATBRegistry(registry).streamOf(streamId);
        uint32 current = st.periodCount + 1;
        uint32 rev = s.revisionOf[streamId];
        bool isCurrent = periodIndex == current;
        if (isCurrent) {
            if (rev != 0) revert RevisionPending(rev);
        } else if (periodIndex != rev || rev == 0) {
            revert PeriodNotSealable(periodIndex);
        }

        bytes32[] storage hashes = s.postings[streamId][periodIndex];
        bytes32[] memory leaves = new bytes32[](hashes.length);
        for (uint256 i = 0; i < hashes.length; i++) leaves[i] = hashes[i];
        seal.journalRoot = ATBMerkle.root(leaves);
        seal.postingCount = uint32(hashes.length);

        if (st.measurement == uint8(Measurement.Financial)) {
            (seal.trialBalanceRoot, seal.debitTotal, seal.creditTotal) = _sealAmounts(s, streamId, chartId, periodIndex, isCurrent);
        }
        seal.quantityRoot = _sealQuantities(s, streamId, periodIndex, isCurrent);
        seal.sealedAt = uint64(block.timestamp);

        if (isCurrent) s.sealedThrough[streamId] = periodIndex;
        else s.revisionOf[streamId] = 0;
        s.seals[streamId][periodIndex] = seal;
        emit PeriodSealed(
            streamId,
            periodIndex,
            seal.journalRoot,
            seal.postingCount,
            seal.trialBalanceRoot,
            seal.quantityRoot,
            seal.debitTotal,
            seal.creditTotal
        );
    }

    function _sealAmounts(JournalState storage s, uint256 streamId, bytes32 chartId, uint32 periodIndex, bool isCurrent)
        internal
        returns (bytes32 root, uint256 debitTotal, uint256 creditTotal)
    {
        ChartAccount[] storage accounts = s.chartAccounts[chartId];
        bytes32[] memory leaves = new bytes32[](accounts.length);
        for (uint256 i = 0; i < accounts.length; i++) {
            (bytes32 leaf, uint256 debit, uint256 credit) =
                _amountRow(s, streamId, periodIndex, accounts[i].accountId, isCurrent);
            leaves[i] = leaf;
            debitTotal += debit;
            creditTotal += credit;
        }
        root = ATBMerkle.root(leaves);
    }

    /// @dev One trial balance row: (accountId, opening, debit, credit, closing). Snapshots the closing of a
    ///      first-version seal so that later periods and revisions start from it.
    function _amountRow(JournalState storage s, uint256 streamId, uint32 periodIndex, bytes32 acc, bool isCurrent)
        internal
        returns (bytes32 leaf, uint256 debit, uint256 credit)
    {
        int256 opening = periodIndex == 1 ? int256(0) : s.closingAt[streamId][periodIndex - 1][acc];
        Movement storage m = s.mov[streamId][periodIndex][acc];
        int256 closing;
        if (isCurrent) {
            closing = s.balance[streamId][acc];
            s.closingAt[streamId][periodIndex][acc] = closing;
        } else {
            closing = s.closingAt[streamId][periodIndex][acc];
        }
        debit = m.debit;
        credit = m.credit;
        leaf = keccak256(abi.encode(acc, opening, debit, credit, closing));
    }

    function _sealQuantities(JournalState storage s, uint256 streamId, uint32 periodIndex, bool isCurrent) internal returns (bytes32 root) {
        bytes32[] storage keys = s.holdingKeys[streamId];
        bytes32[] memory leaves = new bytes32[](keys.length);
        for (uint256 i = 0; i < keys.length; i++) {
            bytes32 key = keys[i];
            QuantityRow memory row = _rowOf(s, streamId, periodIndex, key, isCurrent);
            if (isCurrent) s.qclosingAt[streamId][periodIndex][key] = row.closing;
            leaves[i] = _quantityLeaf(row);
        }
        root = ATBMerkle.root(leaves);
    }

    function _rowOf(JournalState storage s, uint256 streamId, uint32 periodIndex, bytes32 key, bool isCurrent)
        internal
        view
        returns (QuantityRow memory row)
    {
        Holding storage h = s.holdings[streamId][key];
        QuantityMovement storage qm = s.qmov[streamId][periodIndex][key];
        row.accountId = h.accountId;
        row.seriesId = h.seriesId;
        row.opening = periodIndex == 1 ? int256(0) : s.qclosingAt[streamId][periodIndex - 1][key];
        row.inQty = qm.inQty;
        row.outQty = qm.outQty;
        row.mintQty = qm.mintQty;
        row.burnQty = qm.burnQty;
        row.adjustQty = qm.adjustQty;
        row.internalNet = qm.internalNet;
        row.closing = isCurrent ? s.qbalance[streamId][key] : s.qclosingAt[streamId][periodIndex][key];
    }

    function _quantityLeaf(QuantityRow memory r) internal pure returns (bytes32) {
        return keccak256(
            abi.encode(
                r.accountId, r.seriesId, r.opening, r.inQty, r.outQty, r.mintQty, r.burnQty, r.adjustQty, r.internalNet, r.closing
            )
        );
    }

    /// @notice One quantity register row of a holding for a period; current balances for an unsealed period.
    function rowOf(JournalState storage s, uint256 streamId, uint32 periodIndex, bytes32 accountId, bytes32 seriesId)
        external
        view
        returns (QuantityRow memory)
    {
        bytes32 key = keccak256(abi.encode(accountId, seriesId));
        return _rowOf(s, streamId, periodIndex, key, periodIndex > s.sealedThrough[streamId]);
    }
}
