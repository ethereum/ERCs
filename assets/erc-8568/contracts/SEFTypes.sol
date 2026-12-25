// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.28;

/// @title  SEFTypes — Swarm Entropy Framework data model (reference v0.1.0)
/// @notice Enumerations, records and domain tags shared by the measure registry and the
///         observation registry. Every identifier derived on-chain is
///         `keccak256(abi.encode(<domain tag>, ...))` over fixed types in fixed order; the
///         encodings are listed next to each identifier in the ERC text and reproduced by the
///         off-chain recomputation clients.
library SEFTypes {
    // ------------------------------------------------------------------
    // Domain tags (keccak256 of the ASCII string)
    // ------------------------------------------------------------------
    bytes32 internal constant TYPE_MEASURE       = keccak256("sef.type.measure.v1");
    bytes32 internal constant TYPE_SERIES        = keccak256("sef.type.series.v1");
    bytes32 internal constant TYPE_OBSERVATION   = keccak256("sef.type.observation.v1");
    bytes32 internal constant TYPE_COMPARISON    = keccak256("sef.type.comparison.v1");
    bytes32 internal constant TYPE_RECOMPUTATION = keccak256("sef.type.recomputation.v1");
    bytes32 internal constant TYPE_ASSOCIATION   = keccak256("sef.type.association.v1");
    bytes32 internal constant TYPE_ANNOTATION    = keccak256("sef.type.annotation.v1");

    /// @dev Upper bounds that keep every call and every read bounded.
    uint256 internal constant MAX_METRICS  = 64;
    uint256 internal constant MAX_REFS     = 32;
    uint256 internal constant MAX_URI      = 2048;
    uint64  internal constant PPM_ONE      = 1_000_000;

    /// @dev Reason codes at or above this value are implementation-defined (ERC Section 8.3); their class is not checked.
    uint16  internal constant REASON_EXTENSION_FLOOR = 0x1000;

    /// @dev ERC-165 identifier of the ERC-8447 `ISwarmRegistry` interface (ERC-8447 Section 16).
    bytes4 internal constant ERC8447_INTERFACE_ID = 0x085203a4;

    /// @dev ERC-8447 `DecisionPoint.REPRESENT` (enum index 15) and lifecycle / member states read by this registry.
    uint8 internal constant ERC8447_DP_REPRESENT        = 15;
    uint8 internal constant ERC8447_STATE_NONE          = 0;
    uint8 internal constant ERC8447_STATE_DISSOLVED     = 5;
    uint8 internal constant ERC8447_MEMBER_ACTIVE       = 2;

    // ------------------------------------------------------------------
    // Enumerations
    // ------------------------------------------------------------------

    /// @notice What the measured subject is. NATIVE_SWARM is an ERC-8447 swarm on this chain whose
    ///         existence the registry checks; EXTERNAL is an opaque reference the registry does not check.
    enum SubjectKind { NATIVE_SWARM, EXTERNAL }

    /// @notice Unit of a metric value. MICROBIT: entropy-like quantity in 1e-6 bit; PPM: a ratio in
    ///         1e-6 (0..1_000_000); COUNT, BYTES, SECONDS: plain non-negative integers.
    enum UnitKind { MICROBIT, PPM, COUNT, BYTES, SECONDS }

    /// @notice Validity of one reported metric value. The value field is meaningful only when VALID.
    enum Validity { NOT_REPORTED, VALID, UNDEFINED, INSUFFICIENT_PRECISION, UNSUPPORTED }

    /// @notice The standing the issuer claims toward a native subject. Checked against the ERC-8447
    ///         registry at submission time; EXTERNAL claims nothing.
    enum IssuerRole { EXTERNAL, SWARM_ACCOUNT, REPRESENTATIVE, MEMBER }

    /// @notice Observation coverage of one flow direction across the measured boundary.
    enum Coverage { UNKNOWN, NONE_WITHIN_COVERAGE, OBSERVED }

    /// @notice Snapshot of the ERC-8447 phase boundary rule at submission (UNKNOWN for external subjects
    ///         or when the read fails).
    enum RuleBoundary { UNKNOWN, OPEN, GATED, CLOSED }

    enum SeriesStatus { NONE, OPEN, SEALED }
    enum ObservationStatus { NONE, RECORDED, SUPERSEDED, WITHDRAWN }

    /// @notice Per-metric comparison verdict (ERC Section 8).
    enum Verdict { INCOMPARABLE, INSUFFICIENT, DIRECT, ADJUSTED }
    enum DeltaValidity { NONE, VALID, INSUFFICIENT_PRECISION }
    enum ComparisonState { NONE, CURRENT, STALE }

    enum RecomputationLevel { COMMITMENT_ONLY, FROM_COUNTS, FROM_RAW_EVIDENCE }
    enum RecomputationOutcome { MATCH, DIVERGENT, MATERIAL_UNAVAILABLE }

    // ------------------------------------------------------------------
    // Records
    // ------------------------------------------------------------------

    struct Subject {
        SubjectKind kind;
        uint64  chainId;
        address registry;   // ERC-8447 registry for NATIVE_SWARM; any address for EXTERNAL
        bytes32 id;         // swarmId for NATIVE_SWARM; opaque for EXTERNAL
    }

    struct MetricSpec {
        bytes32  metricId;     // keccak256 of the metric identifier string, e.g. "sef:allocation/h-role-given-task/v1"
        bytes32  algorithmId;  // keccak256 of the algorithm identifier string, e.g. "sef:joint-counts/v1"
        UnitKind unit;
    }

    struct MeasureInput {
        bytes32      descriptorHash;  // SHA-256 of the JCS-canonical measure descriptor document
        string       descriptorURI;   // retrieval hint only; not part of measureId
        MetricSpec[] metrics;         // 1..MAX_METRICS, metricIds pairwise distinct
    }

    struct Measure {
        bytes32 descriptorHash;
        string  descriptorURI;
        address registeredBy;   // first registrant; confers no rights
        uint48  registeredAt;
        uint32  metricCount;
    }

    struct SeriesInput {
        Subject subject;
        bytes32 measureId;
        bytes32 scopeRuleHash;      // who qualifies and how units are sampled
        bytes32 planHash;           // the pre-committed measurement plan (immutable)
        bytes32 parentSeriesId;     // zero for a root series
        bytes32 selectionHash;      // basis of the restriction; required when parentSeriesId != 0
        bytes32 comparabilityClass; // index-only key for candidate selection
        bytes32 salt;               // lets one controller open several series with identical content
    }

    struct Series {
        address      controller;
        Subject      subject;
        bytes32      measureId;
        bytes32      scopeRuleHash;
        bytes32      planHash;
        bytes32      parentSeriesId;
        bytes32      selectionHash;
        bytes32      comparabilityClass;
        SeriesStatus status;
        uint48       openedAt;
        uint48       sealedAt;
        uint64       observationCount;
    }

    struct MetricValue {
        uint64   value;
        Validity validity;
    }

    struct Flows {
        Coverage members;
        Coverage information;
        Coverage resources;
    }

    struct Window {
        uint48 start;   // UTC Unix seconds, inclusive
        uint48 end;     // UTC Unix seconds, exclusive; start < end
    }

    struct Commitments {
        bytes32 counts;    // keccak256 commitment to the integer joint tables (canonical encoding, ERC Section 6)
        bytes32 evidence;  // keccak256 commitment to the evidence set
        bytes32 results;   // keccak256 commitment to the measurement results
    }

    struct SourceRef {
        uint64  blockNumber;  // block at which the subject's state was read; 0 = not stated
        bytes32 blockHash;    // its hash; zero = not stated
    }

    struct ObservationInput {
        bytes32       seriesId;
        Window        window;
        bytes32       scopeInstanceHash;  // who, when and which snapshot this observation actually covers
        bytes32       contextHash;        // actual background of the window
        SourceRef     source;
        Commitments   commitments;
        MetricValue[] values;             // one per metric of the series' measure, in measure order
        IssuerRole    role;
        Flows         flows;
        bytes32       revises;            // observation this one corrects (same series, same window); zero otherwise
    }

    struct Observation {
        bytes32           seriesId;
        address           issuer;
        IssuerRole        role;
        uint256           issuerSeatEpoch;  // ERC-8447 seatEpochOf at submission when role == MEMBER
        RuleBoundary      ruleBoundary;     // ERC-8447 phase boundary at submission for native subjects
        Flows             flows;
        Window            window;
        bytes32           scopeInstanceHash;
        bytes32           contextHash;
        SourceRef         source;
        Commitments       commitments;
        ObservationStatus status;
        bool              retrospective;    // series opened after the window started
        uint48            registeredAt;
        uint64            registeredBlock;
        bytes32           revises;
        bytes32           supersededBy;
    }

    struct MetricComparison {
        Verdict       verdict;
        uint16        reasonCode;      // ERC Section 8.3; zero for DIRECT
        int256        delta;           // right minus left, quantized after subtraction; zero unless deltaValidity != NONE
        DeltaValidity deltaValidity;
        bytes32       adjustmentHash;  // commitment to the adjustment (mapping, replay, weights); required for ADJUSTED
    }

    struct ComparisonInput {
        bytes32            left;
        bytes32            right;
        bytes32            questionHash;      // what is being asked
        bytes32            policyHash;        // the comparison policy: allowed changes, controls, mappings, tolerances
        bytes32            resultCommitment;  // commitment to the full off-chain comparison result
        MetricComparison[] metrics;           // one per metric of the shared measure
    }

    struct Comparison {
        address issuer;
        bytes32 left;
        bytes32 right;
        bytes32 measureId;
        bytes32 questionHash;
        bytes32 policyHash;
        bytes32 resultCommitment;
        uint48  registeredAt;
        uint32  metricCount;
    }

    struct RecomputationInput {
        bytes32              observationId;
        bytes32              methodHash;          // commitment to the method and client used
        Commitments          commitments;         // what the attester arrived at (zero where unavailable)
        RecomputationLevel   level;
        RecomputationOutcome outcome;
        MetricValue[]        values;              // empty, or one per metric
    }

    struct Recomputation {
        address              attester;
        bytes32              observationId;
        bytes32              methodHash;
        Commitments          commitments;
        RecomputationLevel   level;
        RecomputationOutcome outcome;
        uint48               registeredAt;
        bool                 hasValues;
    }

    /// @notice A typed, versioned reference to a record elsewhere (ERC Section 7). Recorded, not verified.
    struct EvidenceRef {
        bytes32 kind;         // keccak256 of the kind string, e.g. "sef.evidence.maintenance-cycle.v1"
        uint16  version;      // version of the kind's field layout
        uint64  chainId;
        address registry;
        bytes32 subject;      // subject inside that registry (swarmId, agent address as bytes32, ...)
        bytes32 ref;          // record reference inside that registry (sequence number, hash, ...)
        uint64  blockNumber;  // block of the referenced record; 0 = not stated
        bytes32 detailHash;   // commitment to the remaining fields (log position, payload, ...)
        uint64  metricMask;   // bit i set = metric i of the measure is related
    }

    struct Association {
        bytes32     observationId;
        address     issuer;
        uint48      registeredAt;
        EvidenceRef ref;
    }

    struct Annotation {
        bytes32 target;       // observation or comparison identifier
        address issuer;
        bytes32 kind;         // keccak256 of the kind string, e.g. "sef.annotation.objection.v1"
        bytes32 contentHash;
        uint48  registeredAt;
        string  uri;
    }
}
