// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {IATBRegistry} from "../interfaces/IATBRegistry.sol";
import {
    ChartAccount,
    Posting,
    AmountLeg,
    QuantityLeg,
    Stream,
    Measurement,
    AccountClass,
    AccountFlags,
    PostingKind,
    CashActivity,
    SupportKind,
    Crossing
} from "../ATBTypes.sol";
import {JournalState, Movement, QuantityMovement, Holding} from "./ATBJournalState.sol";
import "../ATBErrors.sol";

/// @title ATB journal posting (external library of the Tier B reference implementation)
/// @notice Chart registration and the posting checks of Sections 5.3, 6.1 and 6.3. Called by delegatecall from
///         ATBJournal, so the events below are emitted by the journal's address; they repeat the declarations of
///         IATBJournal.
library ATBJournalPosting {
    event ChartRegistered(bytes32 indexed chartId, uint256 accountCount);
    event Posted(uint256 indexed streamId, uint32 indexed periodIndex, bytes32 indexed postingHash, bytes32 postingRef, uint8 kind);

    function registerChart(JournalState storage s, ChartAccount[] calldata accounts) external returns (bytes32 chartId) {
        uint256 n = accounts.length;
        if (n == 0) revert ChartEmpty();
        for (uint256 i = 0; i < n; i++) {
            ChartAccount calldata a = accounts[i];
            if (
                a.accountId == bytes32(0) || a.nature == 0 || a.nature > 2 || a.class == 0 || a.class > AccountClass.MAX
                    || a.flags > 15
            ) revert ChartInvalidAccount(i);
            if (i > 0 && accounts[i - 1].accountId >= a.accountId) revert ChartNotSorted(i);
        }
        chartId = keccak256(abi.encode(accounts));
        if (s.chartAccounts[chartId].length == 0) {
            for (uint256 i = 0; i < n; i++) {
                s.chartAccounts[chartId].push(accounts[i]);
                s.chartIndex[chartId][accounts[i].accountId] = i + 1;
            }
            emit ChartRegistered(chartId, n);
        }
    }

    function post(JournalState storage s, address registry, uint256 streamId, Posting calldata p)
        external
        returns (bytes32 postingHash) {
        Stream memory st = IATBRegistry(registry).streamOf(streamId);
        if (st.issuer != msg.sender) revert NotIssuer(msg.sender);
        bytes32 chartId = s.chartOf[streamId];
        if (chartId == bytes32(0)) revert StreamNotBound(streamId);

        _checkHeader(s, streamId, st.periodCount + 1, p);
        if (p.amounts.length == 0 && p.quantities.length == 0) revert EmptyPosting();

        if (st.measurement == uint8(Measurement.QuantityOnly)) {
            if (p.amounts.length != 0) revert AmountsNotPermitted();
        } else {
            _applyAmounts(s, streamId, chartId, p);
        }
        _applyQuantities(s, streamId, chartId, p);

        s.postingRefUsed[streamId][p.postingRef] = true;
        if (p.kind == PostingKind.PRIOR_PERIOD_ADJUSTMENT || p.kind == PostingKind.RESTATEMENT) {
            s.correctionUsed[streamId][p.correctionRef] = true;
        }
        postingHash = keccak256(abi.encode(streamId, p));
        s.postings[streamId][p.periodIndex].push(postingHash);
        emit Posted(streamId, p.periodIndex, postingHash, p.postingRef, p.kind);
    }

    /// @dev Header rules of Section 5.3 and the period-open rule of Section 6.3.
    function _checkHeader(JournalState storage s, uint256 streamId, uint32 current, Posting calldata p) internal view {
        if (p.postingRef == bytes32(0)) revert PostingRefRequired();
        if (s.postingRefUsed[streamId][p.postingRef]) revert DuplicatePostingRef(p.postingRef);
        if (p.kind == 0 || p.kind > PostingKind.MAX) revert InvalidPostingKind(p.kind);
        if (p.cashActivity > CashActivity.MAX) revert InvalidCashActivity(p.cashActivity);
        if (p.support > SupportKind.MAX) revert InvalidSupport(p.support);
        uint32 rev = s.revisionOf[streamId];
        if (p.periodIndex == rev && rev != 0) {
            if (p.kind != PostingKind.RESTATEMENT) revert InvalidPostingKind(p.kind);
        } else if (p.periodIndex == current) {
            if (p.kind == PostingKind.RESTATEMENT) revert InvalidPostingKind(p.kind);
        } else {
            revert PeriodNotOpen(p.periodIndex);
        }
        if (p.kind == PostingKind.PRIOR_PERIOD_ADJUSTMENT || p.kind == PostingKind.RESTATEMENT) {
            if (p.correctionRef == bytes32(0)) revert CorrectionRefRequired();
            if (s.correctionUsed[streamId][p.correctionRef]) revert CorrectionAlreadyUsed(p.correctionRef);
        } else if (p.correctionRef != bytes32(0)) {
            revert CorrectionRefNotAllowed();
        }
    }

    /// @dev Amount legs: known accounts, nonzero, balanced; cash movements classified; balances updated.
    function _applyAmounts(JournalState storage s, uint256 streamId, bytes32 chartId, Posting calldata p) internal {
        int256 sum;
        bool cashMoved;
        uint32 period = p.periodIndex;
        uint32 through = s.sealedThrough[streamId];
        for (uint256 i = 0; i < p.amounts.length; i++) {
            AmountLeg calldata leg = p.amounts[i];
            uint256 idx = s.chartIndex[chartId][leg.accountId];
            if (idx == 0) revert UnknownAccount(leg.accountId);
            if (leg.amount == 0) revert ZeroLeg(i);
            if (s.chartAccounts[chartId][idx - 1].flags & AccountFlags.CASH_SCOPE != 0) cashMoved = true;
            sum += leg.amount;
            Movement storage m = s.mov[streamId][period][leg.accountId];
            if (leg.amount > 0) m.debit += uint256(leg.amount);
            else m.credit += uint256(-leg.amount);
            s.balance[streamId][leg.accountId] += leg.amount;
            // a posting into a sealed period (revision) moves every later snapshot as well
            for (uint32 q = period; q <= through; q++) {
                s.closingAt[streamId][q][leg.accountId] += leg.amount;
            }
        }
        if (sum != 0) revert AmountsUnbalanced(sum);
        if (cashMoved && p.kind != PostingKind.CARRY_OVER && p.cashActivity == CashActivity.NONE) {
            revert CashActivityRequired();
        }
    }

    /// @dev Quantity legs: known accounts, nonzero, crossing signs, internal legs net to zero per series.
    function _applyQuantities(JournalState storage s, uint256 streamId, bytes32 chartId, Posting calldata p) internal {
        uint256 n = p.quantities.length;
        uint32 period = p.periodIndex;
        uint32 through = s.sealedThrough[streamId];
        for (uint256 i = 0; i < n; i++) {
            QuantityLeg calldata leg = p.quantities[i];
            if (s.chartIndex[chartId][leg.accountId] == 0) revert UnknownAccount(leg.accountId);
            if (leg.quantity == 0) revert ZeroLeg(i);
            if (leg.crossing > Crossing.MAX) revert InvalidCrossing(leg.crossing);
            if ((leg.crossing == Crossing.IN || leg.crossing == Crossing.MINT) && leg.quantity < 0) revert CrossingSign(i);
            if ((leg.crossing == Crossing.OUT || leg.crossing == Crossing.BURN) && leg.quantity > 0) revert CrossingSign(i);
            if (leg.crossing == Crossing.INTERNAL) {
                int256 net;
                for (uint256 j = 0; j < n; j++) {
                    QuantityLeg calldata o = p.quantities[j];
                    if (o.crossing == Crossing.INTERNAL && o.seriesId == leg.seriesId) net += o.quantity;
                }
                if (net != 0) revert InternalLegsUnbalanced(leg.seriesId, net);
            }
            bytes32 key = _holdingKey(s, streamId, leg.accountId, leg.seriesId);
            QuantityMovement storage qm = s.qmov[streamId][period][key];
            if (leg.crossing == Crossing.IN) qm.inQty += uint256(leg.quantity);
            else if (leg.crossing == Crossing.OUT) qm.outQty += uint256(-leg.quantity);
            else if (leg.crossing == Crossing.MINT) qm.mintQty += uint256(leg.quantity);
            else if (leg.crossing == Crossing.BURN) qm.burnQty += uint256(-leg.quantity);
            else if (leg.crossing == Crossing.ADJUST) qm.adjustQty += leg.quantity;
            else qm.internalNet += leg.quantity;
            s.qbalance[streamId][key] += leg.quantity;
            for (uint32 q = period; q <= through; q++) {
                s.qclosingAt[streamId][q][key] += leg.quantity;
            }
        }
    }

    /// @dev Registers a holding on first use, keeping the stream's holding list sorted by (accountId, seriesId).
    function _holdingKey(JournalState storage s, uint256 streamId, bytes32 accountId, bytes32 seriesId) internal returns (bytes32 key) {
        key = keccak256(abi.encode(accountId, seriesId));
        Holding storage h = s.holdings[streamId][key];
        if (!h.exists) {
            h.accountId = accountId;
            h.seriesId = seriesId;
            h.exists = true;
            bytes32[] storage keys = s.holdingKeys[streamId];
            keys.push(key);
            uint256 i = keys.length - 1;
            while (i > 0) {
                Holding storage prev = s.holdings[streamId][keys[i - 1]];
                if (prev.accountId < accountId || (prev.accountId == accountId && prev.seriesId < seriesId)) break;
                keys[i] = keys[i - 1];
                i--;
            }
            keys[i] = key;
        }
    }
}
