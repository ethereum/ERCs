// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

// ATB shared types
// Structs, enums and codes shared by the Agent Trial Balance registry (Tier A) and journal (Tier B).

/// @notice Binding of a reporting stream to one version of an ERC-8454 Unit.
struct UnitBinding {
    address unitRegistry; // IAUFUnitRegistry that keeps the Unit
    uint256 unitId;
    uint32 unitVersion; // Unit Definition version in force when the stream was opened
    bytes32 boundaryHash; // canonical hash of that Unit Definition
}

/// @notice Who the books are issued by, in relation to the Unit (Section 4.2).
enum StreamBasis {
    None, // 0, invalid
    Self, // 1 books issued under a reporting authorization of the Unit
    Observer // 2 books kept by a third party from its own evidence
}

/// @notice What a stream measures (Section 4.3).
enum Measurement {
    None, // 0, invalid
    QuantityOnly, // 1 native quantities reconciled, no financial measurement
    Financial // 2 quantities reconciled and amounts balanced in the unit of account
}

/// @notice Basis of the reporting authorization of a Self stream (Section 4.2).
enum AuthorizationKind {
    None, // 0, Observer streams only
    DefinitionController, // 1 issuer is the Unit's Definition Controller at opening (verified on chain)
    DelegatedByController, // 2 issuer holds a reporting grant from the current Definition Controller (verified on chain)
    UnitDefinitionAuthority, // 3 issuer is named as reporting authority in the pinned Unit Definition (verified off chain)
    ExternalDocument // 4 authorization document referenced by hash and URI (verified off chain)
}

/// @notice Activity status of a period (Section 4.5).
enum Activity {
    None, // 0, invalid
    Active, // 1 postings were recorded for the period
    NoActivity, // 2 the issuer confirms that nothing happened in the period
    DataMissing // 3 the issuer could not obtain the data for all or part of the period
}

/// @notice Kinds of reviews a third party records about a close (Section 7).
enum ReviewKind {
    None, // 0, invalid
    CommitmentCheck, // 1 issuer and content hash verified against the published documents
    Recomputation, // 2 trial balance and statements rebuilt from the journal
    SourceCheck, // 3 claims checked against on-chain records, invoices, contracts or counterparties
    Assurance, // 4 a full engagement under a stated framework
    Dissent // 5 a disagreement with the close, with reasons
}

/// @notice Conclusion codes of a review (Section 7).
enum ReviewConclusion {
    None, // 0, invalid
    Consistent, // 1
    ExceptionsNoted, // 2
    Inconsistent, // 3
    UnableToConclude // 4
}

/// @notice Input of `openStream` (Section 9.1).
struct StreamInput {
    UnitBinding unit;
    uint8 basis; // StreamBasis
    uint8 measurement; // Measurement
    uint8 authorizationKind; // AuthorizationKind
    bytes32 policyId; // keccak256 of the canonical accounting-policy document
    bytes32 unitOfAccount; // keccak256 of the denomination string; zero for QuantityOnly streams
    uint64 openedFrom; // UTC unix seconds; start of period 1
    bytes32 authorizationHash; // canonical hash of the reporting-authorization record (Self streams)
    string authorizationURI;
    string descriptorURI; // location of the stream descriptor
    address journal; // optional Tier B journal; address(0) for commit-only streams
}

/// @notice Stored stream record.
struct Stream {
    UnitBinding unit;
    address issuer;
    uint8 basis;
    uint8 measurement;
    uint8 authorizationKind;
    bool authorizationVerified; // true when the authorization was checked on chain at opening
    uint32 periodCount; // number of periods with at least one close
    uint64 openedFrom;
    uint64 openedAt; // block timestamp of opening
    bytes32 policyId;
    bytes32 unitOfAccount;
    bytes32 authorizationHash;
    address journal;
    string authorizationURI;
    string descriptorURI;
}

/// @notice Input of `closePeriod` (Section 9.1).
struct CloseInput {
    uint256 streamId;
    uint32 periodIndex; // 1-based
    uint64 periodStart; // UTC unix seconds, inclusive
    uint64 periodEnd; // UTC unix seconds, exclusive
    bytes32 prevCloseHash; // close of period periodIndex-1 this close carries forward from; zero for period 1
    bytes32 revises; // close of the same period this one revises; zero for a first version
    uint32 unitVersion; // Unit Definition version in force at periodEnd
    bytes32 boundaryHash;
    bytes32 policyId;
    bytes32 journalRoot; // ATB Merkle root of the posting hashes of the period, in posting order
    uint32 postingCount;
    bytes32 trialBalanceRoot; // ATB Merkle root of the trial balance rows (Section 5.2)
    bytes32 quantityRoot; // ATB Merkle root of the quantity register rows (Section 5.1)
    uint256 debitTotal; // sum of debit movements of the period, minor units of the unit of account
    uint256 creditTotal; // sum of credit movements of the period
    uint8 activity; // Activity
    bytes32 documentHash; // keccak256 of the canonical period-close document
    string closeURI;
}

/// @notice Stored close record. `closeHash` is computed by the registry (Section 5.5).
struct Close {
    uint256 streamId;
    uint32 periodIndex;
    uint32 version; // 1-based per period
    uint32 unitVersion;
    uint32 postingCount;
    uint8 activity;
    uint64 periodStart;
    uint64 periodEnd;
    uint64 closedAt;
    address issuer;
    bool authorizationVerified; // kinds 1 and 2: the issuer still held the authorization when this close was recorded
    bytes32 prevCloseHash;
    bytes32 revises;
    bytes32 boundaryHash;
    bytes32 policyId;
    bytes32 journalRoot;
    bytes32 trialBalanceRoot;
    bytes32 quantityRoot;
    uint256 debitTotal;
    uint256 creditTotal;
    bytes32 documentHash;
    string closeURI;
}

/// @notice Input of `review` (Section 9.1).
struct ReviewInput {
    bytes32 closeHash;
    uint8 kind; // ReviewKind
    uint8 conclusion; // ReviewConclusion
    bytes32 scopeHash; // canonical hash of the scope statement (claims, periods, sources covered)
    bytes32 reportHash; // canonical hash of the review report
    string reportURI;
}

/// @notice Stored review record.
struct Review {
    bytes32 closeHash;
    address reviewer;
    uint8 kind;
    uint8 conclusion;
    uint64 reviewedAt;
    bytes32 scopeHash;
    bytes32 reportHash;
    string reportURI;
}

/// @notice One account of a chart as registered with a journal (Section 6.1).
struct ChartAccount {
    bytes32 accountId; // keccak256 of the UTF-8 account code
    uint8 nature; // 1 debit, 2 credit
    uint8 class; // AccountClass
    uint16 flags; // AccountFlags bits
}

/// @notice Account classes. Classes 1-5 carry the minimum statement semantics; class 6 is memorandum.
library AccountClass {
    uint8 internal constant ASSET = 1;
    uint8 internal constant LIABILITY = 2;
    uint8 internal constant NET_ASSETS = 3;
    uint8 internal constant INCOME = 4;
    uint8 internal constant EXPENSE = 5;
    uint8 internal constant MEMORANDUM = 6;
    uint8 internal constant MAX = 6;
}

/// @notice Account flag bits.
library AccountFlags {
    uint16 internal constant CASH_SCOPE = 1; // in the cash and equivalents scope of the policy
    uint16 internal constant RESTRICTED = 2; // owned by the Unit but not freely usable
    uint16 internal constant CUSTODY = 4; // held for others (asset) or owed to those others (liability)
    uint16 internal constant CAPACITY = 8; // inference, compute or similar consumable capacity
}

/// @notice Posting kinds (Section 5.3).
library PostingKind {
    uint8 internal constant NORMAL = 1;
    uint8 internal constant PRIOR_PERIOD_ADJUSTMENT = 2; // posted in the current period, corrects a prior period
    uint8 internal constant ELIMINATION = 3; // consolidation elimination
    uint8 internal constant CARRY_OVER = 4; // opening balances or boundary change
    uint8 internal constant RESTATEMENT = 5; // posted into a revised period
    uint8 internal constant MAX = 5;
}

/// @notice Cash-flow activities (Section 5.3).
library CashActivity {
    uint8 internal constant NONE = 0;
    uint8 internal constant OPERATING = 1;
    uint8 internal constant INVESTING = 2;
    uint8 internal constant FINANCING = 3;
    uint8 internal constant MAX = 3;
}

/// @notice External support markers (Section 5.3).
library SupportKind {
    uint8 internal constant NONE = 0;
    uint8 internal constant CASH_CONTRIBUTION = 1; // a supporter contributes cash
    uint8 internal constant OBLIGATION_SETTLED = 2; // a supporter settles an obligation of the Unit (non-cash)
    uint8 internal constant FREE_RESOURCE = 3; // a resource is received without an obligation to pay
    uint8 internal constant MAX = 3;
}

/// @notice Boundary crossings of a quantity leg (Section 5.1).
library Crossing {
    uint8 internal constant INTERNAL = 0; // move between holdings of the Unit; nets to zero per series in a posting
    uint8 internal constant IN = 1; // entered the boundary
    uint8 internal constant OUT = 2; // left the boundary
    uint8 internal constant MINT = 3; // created inside the boundary
    uint8 internal constant BURN = 4; // consumed, expired or destroyed inside the boundary
    uint8 internal constant ADJUST = 5; // count correction with a stated basis
    uint8 internal constant MAX = 5;
}

/// @notice One financial leg of a posting: debit positive, credit negative, minor units of the unit of account.
struct AmountLeg {
    bytes32 accountId;
    int256 amount;
}

/// @notice One quantity leg of a posting: signed change of the holding (account, series) in native units.
struct QuantityLeg {
    bytes32 accountId;
    bytes32 seriesId; // keccak256 of the series identifier string
    int256 quantity;
    uint8 crossing; // Crossing
}

/// @notice A posting (Section 5.3). `postingHash = keccak256(abi.encode(streamId, posting))`.
struct Posting {
    bytes32 postingRef; // issuer reference, unique within the stream
    uint32 periodIndex;
    uint64 occurredAt; // economic occurrence time, UTC unix seconds
    uint8 kind; // PostingKind
    uint8 cashActivity; // CashActivity; required when a cash-scope account moves
    uint8 support; // SupportKind
    bytes32 correctionRef; // kinds 2 and 5: identifier of the correction, unique within the stream
    bytes32 measurementHash; // canonical hash of the measurement record (cost lot, receipt, invoice, policy rule)
    bytes32 evidenceHash; // canonical hash of the evidence list (claims and sources)
    bytes32 dimensionsHash; // canonical hash of the dimensions (counterparty, task, skill, element, provider, payer...)
    bytes32 memoHash;
    AmountLeg[] amounts;
    QuantityLeg[] quantities;
}

/// @notice Seal of a period produced by a journal (Section 6.4).
struct Seal {
    bytes32 journalRoot;
    uint32 postingCount;
    bytes32 trialBalanceRoot;
    bytes32 quantityRoot;
    uint256 debitTotal;
    uint256 creditTotal;
    uint64 sealedAt;
}

/// @notice One row of the quantity register for a holding over a period (Section 5.1).
struct QuantityRow {
    bytes32 accountId;
    bytes32 seriesId;
    int256 opening;
    uint256 inQty;
    uint256 outQty;
    uint256 mintQty;
    uint256 burnQty;
    int256 adjustQty;
    int256 internalNet;
    int256 closing;
}
