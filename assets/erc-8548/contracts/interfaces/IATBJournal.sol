// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {ChartAccount, Posting, Seal, QuantityRow} from "../ATBTypes.sol";

/// @title Agent Trial Balance journal interface (Tier B, Section 6)
/// @notice Keeps postings on chain for streams of one registry, checks every posting against the chart,
///         the amount balance and the quantity rules, and seals periods into the roots a close commits to.
interface IATBJournal {
    event ChartRegistered(bytes32 indexed chartId, uint256 accountCount);
    event StreamInitialized(uint256 indexed streamId, bytes32 indexed chartId);
    event Posted(uint256 indexed streamId, uint32 indexed periodIndex, bytes32 indexed postingHash, bytes32 postingRef, uint8 kind);
    event RevisionOpened(uint256 indexed streamId, uint32 indexed periodIndex);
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

    function registry() external view returns (address);

    /// @notice Registers a chart: accounts sorted by accountId, unique. Idempotent for the same list.
    function registerChart(ChartAccount[] calldata accounts) external returns (bytes32 chartId);

    /// @notice Binds a stream of the registry to a chart. Only the stream's issuer; the stream must name this journal.
    function initStream(uint256 streamId, bytes32 chartId) external;

    /// @notice Records a posting into the current period of the stream, or into the period under revision.
    function post(uint256 streamId, Posting calldata posting) external returns (bytes32 postingHash);

    /// @notice Opens a revision of a sealed period. Only the issuer; one revision per stream at a time.
    function openRevision(uint256 streamId, uint32 periodIndex) external;

    /// @notice Seals a period and returns its roots and totals. Only the registry, during `closePeriod`.
    function sealPeriod(uint256 streamId, uint32 periodIndex) external returns (Seal memory seal);

    function chartAccountCount(bytes32 chartId) external view returns (uint256);
    function chartAccountAt(bytes32 chartId, uint256 index) external view returns (ChartAccount memory);
    function chartHas(bytes32 chartId, bytes32 accountId) external view returns (bool);
    function chartOf(uint256 streamId) external view returns (bytes32);
    function revisionOf(uint256 streamId) external view returns (uint32);
    function correctionUsed(uint256 streamId, bytes32 correctionRef) external view returns (bool);
    function postingCount(uint256 streamId, uint32 periodIndex) external view returns (uint256);
    function postingAt(uint256 streamId, uint32 periodIndex, uint256 index) external view returns (bytes32);
    /// @notice Debit and credit movements of an account in a period.
    function movementOf(uint256 streamId, uint32 periodIndex, bytes32 accountId)
        external
        view
        returns (uint256 debit, uint256 credit);
    /// @notice Closing balance of an account at the end of a period (signed, debit positive).
    function closingOf(uint256 streamId, uint32 periodIndex, bytes32 accountId) external view returns (int256);
    function holdingCount(uint256 streamId) external view returns (uint256);
    function holdingAt(uint256 streamId, uint256 index) external view returns (bytes32 accountId, bytes32 seriesId);
    function quantityOf(uint256 streamId, uint32 periodIndex, bytes32 accountId, bytes32 seriesId)
        external
        view
        returns (QuantityRow memory);
    function sealOf(uint256 streamId, uint32 periodIndex) external view returns (Seal memory);
}
