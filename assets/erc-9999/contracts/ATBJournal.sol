// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {IATBJournal} from "./interfaces/IATBJournal.sol";
import {IATBRegistry} from "./interfaces/IATBRegistry.sol";
import {
    ChartAccount,
    Posting,
    AmountLeg,
    QuantityLeg,
    Seal,
    QuantityRow,
    Stream,
    Measurement,
    AccountClass,
    AccountFlags,
    PostingKind,
    CashActivity,
    SupportKind,
    Crossing
} from "./ATBTypes.sol";
import {ATBMerkle} from "./libraries/ATBMerkle.sol";
import {IERC165} from "./interfaces/IERC165.sol";
import "./ATBErrors.sol";

/// @title Agent Trial Balance journal (Tier B reference implementation)
/// @notice Keeps the postings of streams of one ATB registry on chain. Every posting is checked against the
///         chart, the amount balance, the cash-activity rule, the quantity crossing rules and the single-use
///         rule for corrections. Sealing a period produces the roots and totals that the close commits to;
///         an off-chain reader replaying the same postings under Section 5 obtains the same roots.
contract ATBJournal is IATBJournal, IERC165 {
    address public immutable override registry;

    struct Movement {
        uint256 debit;
        uint256 credit;
    }

    struct QuantityMovement {
        uint256 inQty;
        uint256 outQty;
        uint256 mintQty;
        uint256 burnQty;
        int256 adjustQty;
        int256 internalNet;
    }

    struct Holding {
        bytes32 accountId;
        bytes32 seriesId;
        bool exists;
    }

    // charts
    mapping(bytes32 => ChartAccount[]) private _chartAccounts;
    mapping(bytes32 => mapping(bytes32 => uint256)) private _chartIndex; // chartId => accountId => index + 1

    // streams
    mapping(uint256 => bytes32) private _chartOf;
    mapping(uint256 => uint32) private _revisionOf;
    mapping(uint256 => uint32) private _sealedThrough; // highest period sealed as a first version
    mapping(uint256 => mapping(bytes32 => bool)) private _postingRefUsed;
    mapping(uint256 => mapping(bytes32 => bool)) private _correctionUsed;
    mapping(uint256 => mapping(uint32 => bytes32[])) private _postings;
    mapping(uint256 => mapping(uint32 => Seal)) private _seals;

    // amounts: current balance and per-period movements / closing snapshots
    mapping(uint256 => mapping(bytes32 => int256)) private _balance;
    mapping(uint256 => mapping(uint32 => mapping(bytes32 => Movement))) private _mov;
    mapping(uint256 => mapping(uint32 => mapping(bytes32 => int256))) private _closingAt;

    // quantities: holdings sorted by (accountId, seriesId), current balance, per-period movements / snapshots
    mapping(uint256 => bytes32[]) private _holdingKeys;
    mapping(uint256 => mapping(bytes32 => Holding)) private _holdings;
    mapping(uint256 => mapping(bytes32 => int256)) private _qbalance;
    mapping(uint256 => mapping(uint32 => mapping(bytes32 => QuantityMovement))) private _qmov;
    mapping(uint256 => mapping(uint32 => mapping(bytes32 => int256))) private _qclosingAt;

    constructor(address registry_) {
        if (registry_ == address(0)) revert ZeroAddress();
        registry = registry_;
    }

    function supportsInterface(bytes4 interfaceId) external pure override returns (bool) {
        return interfaceId == type(IATBJournal).interfaceId || interfaceId == type(IERC165).interfaceId;
    }

    // ---------------------------------------------------------------------------------------------
    // Charts
    // ---------------------------------------------------------------------------------------------

    function registerChart(ChartAccount[] calldata accounts) external override returns (bytes32 chartId) {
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
        if (_chartAccounts[chartId].length == 0) {
            for (uint256 i = 0; i < n; i++) {
                _chartAccounts[chartId].push(accounts[i]);
                _chartIndex[chartId][accounts[i].accountId] = i + 1;
            }
            emit ChartRegistered(chartId, n);
        }
    }

    function chartAccountCount(bytes32 chartId) external view override returns (uint256) {
        return _chartAccounts[chartId].length;
    }

    function chartAccountAt(bytes32 chartId, uint256 index) external view override returns (ChartAccount memory) {
        return _chartAccounts[chartId][index];
    }

    function chartHas(bytes32 chartId, bytes32 accountId) public view override returns (bool) {
        return _chartIndex[chartId][accountId] != 0;
    }

    // ---------------------------------------------------------------------------------------------
    // Streams and postings
    // ---------------------------------------------------------------------------------------------

    function initStream(uint256 streamId, bytes32 chartId) external override {
        Stream memory s = IATBRegistry(registry).streamOf(streamId);
        if (s.issuer != msg.sender) revert NotIssuer(msg.sender);
        if (s.journal != address(this)) revert StreamNotOnThisJournal(streamId);
        if (_chartAccounts[chartId].length == 0) revert UnknownChart(chartId);
        if (_chartOf[streamId] != bytes32(0)) revert StreamAlreadyBound(streamId);
        _chartOf[streamId] = chartId;
        emit StreamInitialized(streamId, chartId);
    }

    function openRevision(uint256 streamId, uint32 periodIndex) external override {
        Stream memory s = IATBRegistry(registry).streamOf(streamId);
        if (s.issuer != msg.sender) revert NotIssuer(msg.sender);
        if (_chartOf[streamId] == bytes32(0)) revert StreamNotBound(streamId);
        if (_revisionOf[streamId] != 0) revert RevisionAlreadyOpen(_revisionOf[streamId]);
        if (periodIndex == 0 || periodIndex > _sealedThrough[streamId]) revert RevisionNotSealedPeriod(periodIndex);
        _revisionOf[streamId] = periodIndex;
        emit RevisionOpened(streamId, periodIndex);
    }

    function post(uint256 streamId, Posting calldata p) external override returns (bytes32 postingHash) {
        Stream memory s = IATBRegistry(registry).streamOf(streamId);
        if (s.issuer != msg.sender) revert NotIssuer(msg.sender);
        bytes32 chartId = _chartOf[streamId];
        if (chartId == bytes32(0)) revert StreamNotBound(streamId);

        _checkHeader(streamId, s.periodCount + 1, p);
        if (p.amounts.length == 0 && p.quantities.length == 0) revert EmptyPosting();

        if (s.measurement == uint8(Measurement.QuantityOnly)) {
            if (p.amounts.length != 0) revert AmountsNotPermitted();
        } else {
            _applyAmounts(streamId, chartId, p);
        }
        _applyQuantities(streamId, chartId, p);

        _postingRefUsed[streamId][p.postingRef] = true;
        if (p.kind == PostingKind.PRIOR_PERIOD_ADJUSTMENT || p.kind == PostingKind.RESTATEMENT) {
            _correctionUsed[streamId][p.correctionRef] = true;
        }
        postingHash = keccak256(abi.encode(streamId, p));
        _postings[streamId][p.periodIndex].push(postingHash);
        emit Posted(streamId, p.periodIndex, postingHash, p.postingRef, p.kind);
    }

    /// @dev Header rules of Section 5.3 and the period-open rule of Section 6.3.
    function _checkHeader(uint256 streamId, uint32 current, Posting calldata p) internal view {
        if (p.postingRef == bytes32(0)) revert PostingRefRequired();
        if (_postingRefUsed[streamId][p.postingRef]) revert DuplicatePostingRef(p.postingRef);
        if (p.kind == 0 || p.kind > PostingKind.MAX) revert InvalidPostingKind(p.kind);
        if (p.cashActivity > CashActivity.MAX) revert InvalidCashActivity(p.cashActivity);
        if (p.support > SupportKind.MAX) revert InvalidSupport(p.support);
        uint32 rev = _revisionOf[streamId];
        if (p.periodIndex == rev && rev != 0) {
            if (p.kind != PostingKind.RESTATEMENT) revert InvalidPostingKind(p.kind);
        } else if (p.periodIndex == current) {
            if (p.kind == PostingKind.RESTATEMENT) revert InvalidPostingKind(p.kind);
        } else {
            revert PeriodNotOpen(p.periodIndex);
        }
        if (p.kind == PostingKind.PRIOR_PERIOD_ADJUSTMENT || p.kind == PostingKind.RESTATEMENT) {
            if (p.correctionRef == bytes32(0)) revert CorrectionRefRequired();
            if (_correctionUsed[streamId][p.correctionRef]) revert CorrectionAlreadyUsed(p.correctionRef);
        } else if (p.correctionRef != bytes32(0)) {
            revert CorrectionRefNotAllowed();
        }
    }

    /// @dev Amount legs: known accounts, nonzero, balanced; cash movements classified; balances updated.
    function _applyAmounts(uint256 streamId, bytes32 chartId, Posting calldata p) internal {
        int256 sum;
        bool cashMoved;
        uint32 period = p.periodIndex;
        uint32 through = _sealedThrough[streamId];
        for (uint256 i = 0; i < p.amounts.length; i++) {
            AmountLeg calldata leg = p.amounts[i];
            uint256 idx = _chartIndex[chartId][leg.accountId];
            if (idx == 0) revert UnknownAccount(leg.accountId);
            if (leg.amount == 0) revert ZeroLeg(i);
            if (_chartAccounts[chartId][idx - 1].flags & AccountFlags.CASH_SCOPE != 0) cashMoved = true;
            sum += leg.amount;
            Movement storage m = _mov[streamId][period][leg.accountId];
            if (leg.amount > 0) m.debit += uint256(leg.amount);
            else m.credit += uint256(-leg.amount);
            _balance[streamId][leg.accountId] += leg.amount;
            // a posting into a sealed period (revision) moves every later snapshot as well
            for (uint32 q = period; q <= through; q++) {
                _closingAt[streamId][q][leg.accountId] += leg.amount;
            }
        }
        if (sum != 0) revert AmountsUnbalanced(sum);
        if (cashMoved && p.kind != PostingKind.CARRY_OVER && p.cashActivity == CashActivity.NONE) {
            revert CashActivityRequired();
        }
    }

    /// @dev Quantity legs: known accounts, nonzero, crossing signs, internal legs net to zero per series.
    function _applyQuantities(uint256 streamId, bytes32 chartId, Posting calldata p) internal {
        uint256 n = p.quantities.length;
        uint32 period = p.periodIndex;
        uint32 through = _sealedThrough[streamId];
        for (uint256 i = 0; i < n; i++) {
            QuantityLeg calldata leg = p.quantities[i];
            if (_chartIndex[chartId][leg.accountId] == 0) revert UnknownAccount(leg.accountId);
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
            bytes32 key = _holdingKey(streamId, leg.accountId, leg.seriesId);
            QuantityMovement storage qm = _qmov[streamId][period][key];
            if (leg.crossing == Crossing.IN) qm.inQty += uint256(leg.quantity);
            else if (leg.crossing == Crossing.OUT) qm.outQty += uint256(-leg.quantity);
            else if (leg.crossing == Crossing.MINT) qm.mintQty += uint256(leg.quantity);
            else if (leg.crossing == Crossing.BURN) qm.burnQty += uint256(-leg.quantity);
            else if (leg.crossing == Crossing.ADJUST) qm.adjustQty += leg.quantity;
            else qm.internalNet += leg.quantity;
            _qbalance[streamId][key] += leg.quantity;
            for (uint32 q = period; q <= through; q++) {
                _qclosingAt[streamId][q][key] += leg.quantity;
            }
        }
    }

    /// @dev Registers a holding on first use, keeping the stream's holding list sorted by (accountId, seriesId).
    function _holdingKey(uint256 streamId, bytes32 accountId, bytes32 seriesId) internal returns (bytes32 key) {
        key = keccak256(abi.encode(accountId, seriesId));
        Holding storage h = _holdings[streamId][key];
        if (!h.exists) {
            h.accountId = accountId;
            h.seriesId = seriesId;
            h.exists = true;
            bytes32[] storage keys = _holdingKeys[streamId];
            keys.push(key);
            uint256 i = keys.length - 1;
            while (i > 0) {
                Holding storage prev = _holdings[streamId][keys[i - 1]];
                if (prev.accountId < accountId || (prev.accountId == accountId && prev.seriesId < seriesId)) break;
                keys[i] = keys[i - 1];
                i--;
            }
            keys[i] = key;
        }
    }

    // ---------------------------------------------------------------------------------------------
    // Sealing
    // ---------------------------------------------------------------------------------------------

    function sealPeriod(uint256 streamId, uint32 periodIndex) external override returns (Seal memory seal) {
        if (msg.sender != registry) revert NotRegistry(msg.sender);
        bytes32 chartId = _chartOf[streamId];
        if (chartId == bytes32(0)) revert StreamNotBound(streamId);
        Stream memory s = IATBRegistry(registry).streamOf(streamId);
        uint32 current = s.periodCount + 1;
        uint32 rev = _revisionOf[streamId];
        bool isCurrent = periodIndex == current;
        if (isCurrent) {
            if (rev != 0) revert RevisionPending(rev);
        } else if (periodIndex != rev || rev == 0) {
            revert PeriodNotSealable(periodIndex);
        }

        bytes32[] storage hashes = _postings[streamId][periodIndex];
        bytes32[] memory leaves = new bytes32[](hashes.length);
        for (uint256 i = 0; i < hashes.length; i++) leaves[i] = hashes[i];
        seal.journalRoot = ATBMerkle.root(leaves);
        seal.postingCount = uint32(hashes.length);

        if (s.measurement == uint8(Measurement.Financial)) {
            (seal.trialBalanceRoot, seal.debitTotal, seal.creditTotal) = _sealAmounts(streamId, chartId, periodIndex, isCurrent);
        }
        seal.quantityRoot = _sealQuantities(streamId, periodIndex, isCurrent);
        seal.sealedAt = uint64(block.timestamp);

        if (isCurrent) _sealedThrough[streamId] = periodIndex;
        else _revisionOf[streamId] = 0;
        _seals[streamId][periodIndex] = seal;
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

    function _sealAmounts(uint256 streamId, bytes32 chartId, uint32 periodIndex, bool isCurrent)
        internal
        returns (bytes32 root, uint256 debitTotal, uint256 creditTotal)
    {
        ChartAccount[] storage accounts = _chartAccounts[chartId];
        bytes32[] memory leaves = new bytes32[](accounts.length);
        for (uint256 i = 0; i < accounts.length; i++) {
            (bytes32 leaf, uint256 debit, uint256 credit) =
                _amountRow(streamId, periodIndex, accounts[i].accountId, isCurrent);
            leaves[i] = leaf;
            debitTotal += debit;
            creditTotal += credit;
        }
        root = ATBMerkle.root(leaves);
    }

    /// @dev One trial balance row: (accountId, opening, debit, credit, closing). Snapshots the closing of a
    ///      first-version seal so that later periods and revisions start from it.
    function _amountRow(uint256 streamId, uint32 periodIndex, bytes32 acc, bool isCurrent)
        internal
        returns (bytes32 leaf, uint256 debit, uint256 credit)
    {
        int256 opening = periodIndex == 1 ? int256(0) : _closingAt[streamId][periodIndex - 1][acc];
        Movement storage m = _mov[streamId][periodIndex][acc];
        int256 closing;
        if (isCurrent) {
            closing = _balance[streamId][acc];
            _closingAt[streamId][periodIndex][acc] = closing;
        } else {
            closing = _closingAt[streamId][periodIndex][acc];
        }
        debit = m.debit;
        credit = m.credit;
        leaf = keccak256(abi.encode(acc, opening, debit, credit, closing));
    }

    function _sealQuantities(uint256 streamId, uint32 periodIndex, bool isCurrent) internal returns (bytes32 root) {
        bytes32[] storage keys = _holdingKeys[streamId];
        bytes32[] memory leaves = new bytes32[](keys.length);
        for (uint256 i = 0; i < keys.length; i++) {
            bytes32 key = keys[i];
            QuantityRow memory row = _rowOf(streamId, periodIndex, key, isCurrent);
            if (isCurrent) _qclosingAt[streamId][periodIndex][key] = row.closing;
            leaves[i] = _quantityLeaf(row);
        }
        root = ATBMerkle.root(leaves);
    }

    function _rowOf(uint256 streamId, uint32 periodIndex, bytes32 key, bool isCurrent)
        internal
        view
        returns (QuantityRow memory row)
    {
        Holding storage h = _holdings[streamId][key];
        QuantityMovement storage qm = _qmov[streamId][periodIndex][key];
        row.accountId = h.accountId;
        row.seriesId = h.seriesId;
        row.opening = periodIndex == 1 ? int256(0) : _qclosingAt[streamId][periodIndex - 1][key];
        row.inQty = qm.inQty;
        row.outQty = qm.outQty;
        row.mintQty = qm.mintQty;
        row.burnQty = qm.burnQty;
        row.adjustQty = qm.adjustQty;
        row.internalNet = qm.internalNet;
        row.closing = isCurrent ? _qbalance[streamId][key] : _qclosingAt[streamId][periodIndex][key];
    }

    function _quantityLeaf(QuantityRow memory r) internal pure returns (bytes32) {
        return keccak256(
            abi.encode(
                r.accountId, r.seriesId, r.opening, r.inQty, r.outQty, r.mintQty, r.burnQty, r.adjustQty, r.internalNet, r.closing
            )
        );
    }

    // ---------------------------------------------------------------------------------------------
    // Views
    // ---------------------------------------------------------------------------------------------

    function chartOf(uint256 streamId) external view override returns (bytes32) {
        return _chartOf[streamId];
    }

    function revisionOf(uint256 streamId) external view override returns (uint32) {
        return _revisionOf[streamId];
    }

    function correctionUsed(uint256 streamId, bytes32 correctionRef) external view override returns (bool) {
        return _correctionUsed[streamId][correctionRef];
    }

    function postingCount(uint256 streamId, uint32 periodIndex) external view override returns (uint256) {
        return _postings[streamId][periodIndex].length;
    }

    function postingAt(uint256 streamId, uint32 periodIndex, uint256 index) external view override returns (bytes32) {
        return _postings[streamId][periodIndex][index];
    }

    function movementOf(uint256 streamId, uint32 periodIndex, bytes32 accountId)
        external
        view
        override
        returns (uint256 debit, uint256 credit)
    {
        Movement storage m = _mov[streamId][periodIndex][accountId];
        return (m.debit, m.credit);
    }

    /// @notice Closing balance at the end of a sealed period, or the current balance for a later period.
    function closingOf(uint256 streamId, uint32 periodIndex, bytes32 accountId) external view override returns (int256) {
        if (periodIndex > _sealedThrough[streamId]) return _balance[streamId][accountId];
        return _closingAt[streamId][periodIndex][accountId];
    }

    function holdingCount(uint256 streamId) external view override returns (uint256) {
        return _holdingKeys[streamId].length;
    }

    function holdingAt(uint256 streamId, uint256 index) external view override returns (bytes32, bytes32) {
        Holding storage h = _holdings[streamId][_holdingKeys[streamId][index]];
        return (h.accountId, h.seriesId);
    }

    function quantityOf(uint256 streamId, uint32 periodIndex, bytes32 accountId, bytes32 seriesId)
        external
        view
        override
        returns (QuantityRow memory)
    {
        bytes32 key = keccak256(abi.encode(accountId, seriesId));
        return _rowOf(streamId, periodIndex, key, periodIndex > _sealedThrough[streamId]);
    }

    function sealOf(uint256 streamId, uint32 periodIndex) external view override returns (Seal memory) {
        return _seals[streamId][periodIndex];
    }
}
