// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {IATBJournal} from "./interfaces/IATBJournal.sol";
import {IATBRegistry} from "./interfaces/IATBRegistry.sol";
import {IERC165} from "./interfaces/IERC165.sol";
import {ChartAccount, Posting, Seal, QuantityRow, Stream} from "./ATBTypes.sol";
import {JournalState, Movement, Holding} from "./libraries/ATBJournalState.sol";
import {ATBJournalPosting} from "./libraries/ATBJournalPosting.sol";
import {ATBJournalSealing} from "./libraries/ATBJournalSealing.sol";
import "./ATBErrors.sol";

/// @title Agent Trial Balance journal (Tier B reference implementation)
/// @notice Keeps the postings of streams of one ATB registry on chain. Every posting is checked against the
///         chart, the amount balance, the cash-activity rule, the quantity crossing rules and the single-use
///         rule for corrections. Sealing a period produces the roots and totals that the close commits to;
///         an off-chain reader replaying the same postings under Section 5 obtains the same roots. Posting and
///         sealing live in the linked libraries ATBJournalPosting and ATBJournalSealing.
contract ATBJournal is IATBJournal, IERC165 {
    address public immutable override registry;
    JournalState private _s;

    constructor(address registry_) {
        if (registry_ == address(0)) revert ZeroAddress();
        registry = registry_;
    }

    function supportsInterface(bytes4 interfaceId) external pure override returns (bool) {
        return interfaceId == type(IATBJournal).interfaceId || interfaceId == type(IERC165).interfaceId;
    }

    // ---------------------------------------------------------------------------------------------
    // State-changing functions
    // ---------------------------------------------------------------------------------------------

    function registerChart(ChartAccount[] calldata accounts) external override returns (bytes32 chartId) {
        return ATBJournalPosting.registerChart(_s, accounts);
    }

    function initStream(uint256 streamId, bytes32 chartId) external override {
        Stream memory st = IATBRegistry(registry).streamOf(streamId);
        if (st.issuer != msg.sender) revert NotIssuer(msg.sender);
        if (st.journal != address(this)) revert StreamNotOnThisJournal(streamId);
        if (_s.chartAccounts[chartId].length == 0) revert UnknownChart(chartId);
        if (_s.chartOf[streamId] != bytes32(0)) revert StreamAlreadyBound(streamId);
        _s.chartOf[streamId] = chartId;
        emit StreamInitialized(streamId, chartId);
    }

    function post(uint256 streamId, Posting calldata posting) external override returns (bytes32 postingHash) {
        return ATBJournalPosting.post(_s, registry, streamId, posting);
    }

    function openRevision(uint256 streamId, uint32 periodIndex) external override {
        Stream memory st = IATBRegistry(registry).streamOf(streamId);
        if (st.issuer != msg.sender) revert NotIssuer(msg.sender);
        if (_s.chartOf[streamId] == bytes32(0)) revert StreamNotBound(streamId);
        if (_s.revisionOf[streamId] != 0) revert RevisionAlreadyOpen(_s.revisionOf[streamId]);
        if (periodIndex == 0 || periodIndex > _s.sealedThrough[streamId]) revert RevisionNotSealedPeriod(periodIndex);
        _s.revisionOf[streamId] = periodIndex;
        emit RevisionOpened(streamId, periodIndex);
    }

    function sealPeriod(uint256 streamId, uint32 periodIndex) external override returns (Seal memory seal) {
        if (msg.sender != registry) revert NotRegistry(msg.sender);
        return ATBJournalSealing.sealPeriod(_s, registry, streamId, periodIndex);
    }

    // ---------------------------------------------------------------------------------------------
    // Views
    // ---------------------------------------------------------------------------------------------

    function chartAccountCount(bytes32 chartId) external view override returns (uint256) {
        return _s.chartAccounts[chartId].length;
    }

    function chartAccountAt(bytes32 chartId, uint256 index) external view override returns (ChartAccount memory) {
        return _s.chartAccounts[chartId][index];
    }

    function chartHas(bytes32 chartId, bytes32 accountId) external view override returns (bool) {
        return _s.chartIndex[chartId][accountId] != 0;
    }

    function chartOf(uint256 streamId) external view override returns (bytes32) {
        return _s.chartOf[streamId];
    }

    function revisionOf(uint256 streamId) external view override returns (uint32) {
        return _s.revisionOf[streamId];
    }

    function correctionUsed(uint256 streamId, bytes32 correctionRef) external view override returns (bool) {
        return _s.correctionUsed[streamId][correctionRef];
    }

    function postingCount(uint256 streamId, uint32 periodIndex) external view override returns (uint256) {
        return _s.postings[streamId][periodIndex].length;
    }

    function postingAt(uint256 streamId, uint32 periodIndex, uint256 index) external view override returns (bytes32) {
        return _s.postings[streamId][periodIndex][index];
    }

    function movementOf(uint256 streamId, uint32 periodIndex, bytes32 accountId)
        external
        view
        override
        returns (uint256 debit, uint256 credit)
    {
        Movement storage m = _s.mov[streamId][periodIndex][accountId];
        return (m.debit, m.credit);
    }

    /// @notice Closing balance at the end of a sealed period, or the current balance for a later period.
    function closingOf(uint256 streamId, uint32 periodIndex, bytes32 accountId) external view override returns (int256) {
        if (periodIndex > _s.sealedThrough[streamId]) return _s.balance[streamId][accountId];
        return _s.closingAt[streamId][periodIndex][accountId];
    }

    function holdingCount(uint256 streamId) external view override returns (uint256) {
        return _s.holdingKeys[streamId].length;
    }

    function holdingAt(uint256 streamId, uint256 index) external view override returns (bytes32, bytes32) {
        Holding storage h = _s.holdings[streamId][_s.holdingKeys[streamId][index]];
        return (h.accountId, h.seriesId);
    }

    function quantityOf(uint256 streamId, uint32 periodIndex, bytes32 accountId, bytes32 seriesId)
        external
        view
        override
        returns (QuantityRow memory)
    {
        return ATBJournalSealing.rowOf(_s, streamId, periodIndex, accountId, seriesId);
    }

    function sealOf(uint256 streamId, uint32 periodIndex) external view override returns (Seal memory) {
        return _s.seals[streamId][periodIndex];
    }
}
