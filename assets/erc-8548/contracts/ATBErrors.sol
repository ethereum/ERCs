// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

// ATB errors
// Custom errors of the Agent Trial Balance registry and journal.

// registry: streams
error InvalidBasis(uint8 basis);
error InvalidMeasurement(uint8 measurement);
error InvalidAuthorizationKind(uint8 kind);
error UnitRegistryNotSupported(address unitRegistry);
error UnitVersionMismatch(uint256 unitId, uint32 version, bytes32 expected, bytes32 actual);
error AuthorizationRequired();
error AuthorizationNotForObserver();
error NotDefinitionController(address account);
error NotReportingDelegate(address account);
error UnitOfAccountRequired();
error UnitOfAccountNotAllowed();
error JournalRegistryMismatch(address journal);
error UnknownStream(uint256 streamId);
error NotIssuer(address account);
error ZeroAddress();

// registry: closes
error PeriodOutOfSequence(uint32 expected, uint32 given);
error PeriodStartMismatch(uint64 expected, uint64 given);
error PeriodEndMismatch(uint64 expected, uint64 given);
error PeriodEmpty();
error PeriodNotElapsed(uint64 periodEnd, uint64 now_);
error PrevCloseRequired();
error PrevCloseNotAllowed();
error PrevCloseNotLatest(bytes32 given, bytes32 latest);
error PrevCloseNotOfPreviousPeriod(bytes32 given);
error RevisesNotLatest(bytes32 given, bytes32 latest);
error UnbalancedTotals(uint256 debitTotal, uint256 creditTotal);
error AmountsNotAllowed();
error InvalidActivity(uint8 activity);
error DocumentHashRequired();
error SealMismatch();
error UnknownClose(bytes32 closeHash);
error DuplicateClose(bytes32 closeHash);

// registry: reviews
error InvalidReviewKind(uint8 kind);
error InvalidReviewConclusion(uint8 conclusion);
error ReportHashRequired();
error DuplicateReview(bytes32 reviewId);

// journal
error NotRegistry(address account);
error ChartEmpty();
error ChartNotSorted(uint256 index);
error ChartInvalidAccount(uint256 index);
error UnknownChart(bytes32 chartId);
error StreamNotBound(uint256 streamId);
error StreamAlreadyBound(uint256 streamId);
error StreamNotOnThisJournal(uint256 streamId);
error PostingRefRequired();
error DuplicatePostingRef(bytes32 postingRef);
error PeriodNotOpen(uint32 periodIndex);
error InvalidPostingKind(uint8 kind);
error InvalidCashActivity(uint8 activity);
error InvalidSupport(uint8 support);
error InvalidCrossing(uint8 crossing);
error UnknownAccount(bytes32 accountId);
error ZeroLeg(uint256 index);
error AmountsUnbalanced(int256 sum);
error AmountsNotPermitted();
error CashActivityRequired();
error CorrectionRefRequired();
error CorrectionRefNotAllowed();
error CorrectionAlreadyUsed(bytes32 correctionRef);
error InternalLegsUnbalanced(bytes32 seriesId, int256 net);
error CrossingSign(uint256 index);
error EmptyPosting();
error RevisionAlreadyOpen(uint32 periodIndex);
error RevisionNotSealedPeriod(uint32 periodIndex);
error RevisionPending(uint32 periodIndex);
error PeriodNotSealable(uint32 periodIndex);
