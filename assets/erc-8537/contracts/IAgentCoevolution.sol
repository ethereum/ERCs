// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.28;

/// @title Agent Coevolution registry interface (ERC-8537)
/// @notice Records how agents and humans derive, review and select successive candidate
///         solutions inside a session, so that a party that never took part can later
///         identify what a version inherited, which feedback shaped it, which material
///         objections are still open on it, and who selected it for what purpose under
///         which objective version.
/// @dev    ERC-165 interface id: 0x60892142 (XOR of all function selectors below). The
///         registry also implements ERC-165, which is not part of this interface id.
///         All timepoints are block timestamps as uint48.
interface IAgentCoevolution {
    // ------------------------------------------------------------------
    // Enumerations
    // ------------------------------------------------------------------

    /// @notice How a candidate relates to its parents.
    enum Derivation {
        SEED,          // 0 parents: an opening proposal
        REVISION,      // 1 parent in the same session
        RECOMBINATION, // 2+ parents (same session, other sessions or external material)
        IMPORT         // 1+ parents, all from other sessions or external material
    }

    /// @notice How material feedback on a candidate is admitted (its intake scope).
    enum IntakeMode {
        NONE,    // no defined intake: closure checks are always UNDETERMINABLE
        ONCHAIN, // every material objection is filed in this registry
        DIGEST   // objections may be received off-chain; an intake digest states the total
    }

    /// @notice Whether a closure established on an ancestor may be carried to a descendant.
    enum CarryMode {
        NONE,    // every version needs its own closing review
        EXPLICIT // a reviewer may file a CARRIED review on the descendant
    }

    enum SessionState {
        OPEN,
        CONVERGED,
        NO_CONVERGENCE,
        ABORTED
    }

    /// @notice Statement kinds. The `code` field of a statement is interpreted per kind
    ///         (see the Statement codes section of the specification).
    enum Kind {
        NONE,
        FACT,       // host or participant adds evidence; objective version unchanged
        OBJECTIVE,  // objective version changes; `objectiveVersion` is the new version
        FEEDBACK,   // suggestion or objection against a candidate; code = severity
        RESPONSE,   // author's disposition of a feedback; code = disposition
        REVIEW,     // designated reviewer's verdict on (candidate, feedback); code = verdict
        SELECTION,  // authorised selector selects a candidate for a purpose; code = status
        OUTCOME,    // external result referencing a candidate (and optionally a selection)
        RELAY,      // host relayed a statement or candidate to a participant
        INTAKE,     // intake digest for a candidate (DIGEST mode)
        CLOSURE     // session closed; code = SessionState
    }

    /// @notice Four-valued result of a check.
    enum Check {
        UNDETERMINABLE,
        SATISFIED,
        UNSATISFIED,
        NOT_APPLICABLE
    }

    /// @notice Status of an objection on a given candidate.
    enum ObjectionStatus {
        NOT_APPLICABLE, // the objection is not in the candidate's scope
        OPEN,           // no closing review on this candidate, or reopened
        CLOSED,         // latest review on this candidate closed it
        CARRIED,        // latest review on this candidate carried an ancestor's closure
        UNDETERMINED    // latest review on this candidate is UNDETERMINABLE
    }

    enum CommitState {
        NONE,
        COMMITTED,
        REVEALED,
        FORFEITED
    }

    // ------------------------------------------------------------------
    // Structures
    // ------------------------------------------------------------------

    struct SessionConfig {
        bytes32 charterHash;    // off-chain charter: question, participants, access, interaction profile
        bytes32 objectiveHash;  // objective version 1: goal, constraints, evaluation basis
        IntakeMode intakeMode;
        CarryMode carryMode;
        uint32 maxRounds;       // 0 = unbounded
        uint48 intakeWindow;    // seconds after submission after which a candidate's intake closes; 0 = explicit close only
        uint48 minIntake;       // seconds after submission before which closeIntake reverts; 0 = no minimum
        bool openProposals;     // anyone may submit candidates (else PROPOSE role)
        bool openFeedback;      // anyone may file feedback and facts (else a role is required)
        bool authorMaySelect;   // a candidate's author may file selections on it
        bool blindFirstRound;   // round 0 seeds go through commit and reveal
        uint48 commitDeadline;  // blind first round: commitments accepted before this timepoint
        uint48 revealDeadline;  // blind first round: reveals accepted before this timepoint
    }

    struct SessionInfo {
        SessionConfig config;
        SessionState state;
        address host;
        uint32 round;
        uint32 objectiveVersion;
        uint48 openedAt;
        uint48 closedAt;
    }

    /// @notice A parent reference. `sessionId == 0` denotes material outside this registry,
    ///         identified by `contentHash` alone.
    struct Parent {
        uint256 sessionId;
        uint256 candidateId;
        bytes32 contentHash;
    }

    struct Candidate {
        uint256 sessionId;
        address author;
        Derivation derivation;
        uint32 generation;      // 0 for seeds; 1 + max(parent generation) otherwise
        uint32 round;           // session round at submission
        uint32 objectiveVersion;// objective version at submission
        uint48 submittedAt;
        bytes32 contentHash;    // hash of the candidate content (off-chain)
        bytes32 noteHash;       // hash of the derivation note: parts taken from each parent, reasons
    }

    struct Statement {
        uint256 sessionId;
        Kind kind;
        uint8 code;
        address filer;
        address subject;        // RELAY: recipient; otherwise zero
        uint256 candidateId;    // candidate the statement is about, or 0
        uint256 targetStatementId; // statement the statement is about, or 0
        bytes32 claimHash;      // content, claim or criteria hash
        bytes32 evidenceHash;   // digest of evidence references, or 0
        bytes32 auxHash;        // kind-specific: conditions (SELECTION), count (INTAKE), note (OBJECTIVE/RELAY)
        bytes32 purpose;        // SELECTION only
        uint32 objectiveVersion;// objective version at filing (OBJECTIVE: the new version)
        uint48 filedAt;
    }

    // ------------------------------------------------------------------
    // Events
    // ------------------------------------------------------------------

    event SessionOpened(uint256 indexed sessionId, address indexed host, bytes32 charterHash, bytes32 objectiveHash);
    event RolesChanged(uint256 indexed sessionId, address indexed account, uint32 roles);
    event SeedCommitted(uint256 indexed sessionId, address indexed participant, bytes32 commitment);
    event CommitmentForfeited(uint256 indexed sessionId, address indexed participant);
    event CandidateSubmitted(
        uint256 indexed sessionId,
        uint256 indexed candidateId,
        address indexed author,
        Derivation derivation,
        uint32 generation,
        uint32 round,
        bytes32 contentHash
    );
    event StatementFiled(
        uint256 indexed sessionId,
        uint256 indexed statementId,
        Kind indexed kind,
        uint8 code,
        address filer,
        uint256 candidateId,
        uint256 targetStatementId
    );
    event ObjectiveChanged(uint256 indexed sessionId, uint32 indexed version, bytes32 objectiveHash);
    event RoundAdvanced(uint256 indexed sessionId, uint32 round);
    event IntakeClosed(uint256 indexed sessionId, uint256 indexed candidateId, address indexed by, uint48 at, uint256 statementId);
    event SessionClosed(uint256 indexed sessionId, SessionState state, bytes32 summaryHash);
    event ProvenanceDeclared(uint256 indexed sessionId, address indexed participant, address indexed declarer, uint8 mode, bytes32 provenanceHash);

    // ------------------------------------------------------------------
    // Session lifecycle
    // ------------------------------------------------------------------

    function openSession(SessionConfig calldata config) external returns (uint256 sessionId);
    function grantRoles(uint256 sessionId, address account, uint32 roles) external;
    function revokeRoles(uint256 sessionId, address account, uint32 roles) external;
    function setObjective(uint256 sessionId, bytes32 objectiveHash, bytes32 noteHash) external returns (uint256 statementId, uint32 version);
    function addFact(uint256 sessionId, bytes32 factHash, bytes32 evidenceHash) external returns (uint256 statementId);
    function advanceRound(uint256 sessionId) external;
    function closeSession(uint256 sessionId, SessionState state, bytes32 summaryHash) external returns (uint256 statementId);

    // ------------------------------------------------------------------
    // Blind first round profile
    // ------------------------------------------------------------------

    function commitSeed(uint256 sessionId, bytes32 commitment) external;
    function revealSeed(uint256 sessionId, bytes32 contentHash, bytes32 salt, bytes32 noteHash) external returns (uint256 candidateId);
    function forfeitCommitment(uint256 sessionId, address participant) external;

    // ------------------------------------------------------------------
    // Candidates and statements
    // ------------------------------------------------------------------

    function submitCandidate(
        uint256 sessionId,
        bytes32 contentHash,
        bytes32 noteHash,
        Derivation derivation,
        Parent[] calldata parents,
        uint256[] calldata influences
    ) external returns (uint256 candidateId);

    function fileFeedback(uint256 sessionId, uint256 candidateId, uint8 severity, bytes32 claimHash, bytes32 evidenceHash) external returns (uint256 statementId);
    function respond(uint256 sessionId, uint256 feedbackId, uint8 disposition, bytes32 claimHash, bytes32 evidenceHash) external returns (uint256 statementId);
    function review(uint256 sessionId, uint256 candidateId, uint256 feedbackId, uint8 verdict, bytes32 claimHash, bytes32 evidenceHash) external returns (uint256 statementId);
    function select(
        uint256 sessionId,
        uint256 candidateId,
        bytes32 purpose,
        uint8 status,
        bytes32 criteriaHash,
        bytes32 evidenceHash,
        bytes32 conditionsHash
    ) external returns (uint256 statementId);
    function withdrawSelection(uint256 sessionId, uint256 selectionId, bytes32 reasonHash) external returns (uint256 statementId);
    function reportOutcome(uint256 sessionId, uint256 candidateId, uint256 selectionId, uint8 result, bytes32 resultHash, bytes32 evidenceHash) external returns (uint256 statementId);
    function relay(uint256 sessionId, uint256 statementId, uint256 candidateId, address recipient, bytes32 noteHash) external returns (uint256 relayId);
    function closeIntake(uint256 sessionId, uint256 candidateId) external returns (uint256 statementId);
    function postIntakeDigest(uint256 sessionId, uint256 candidateId, uint32 count, bytes32 root) external returns (uint256 statementId);
    function declareProvenance(uint256 sessionId, address participant, uint8 mode, bytes32 provenanceHash) external;

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    function sessionOf(uint256 sessionId) external view returns (SessionInfo memory);
    function rolesOf(uint256 sessionId, address account) external view returns (uint32);
    function objectiveAt(uint256 sessionId, uint32 version) external view returns (bytes32);
    function candidateOf(uint256 candidateId) external view returns (Candidate memory);
    function parentsOf(uint256 candidateId) external view returns (Parent[] memory);
    function influencesOf(uint256 candidateId) external view returns (uint256[] memory);
    function statementOf(uint256 statementId) external view returns (Statement memory);
    function objectionsOn(uint256 candidateId) external view returns (uint256[] memory);
    function latestReviewOf(uint256 candidateId, uint256 feedbackId) external view returns (uint256 reviewId);
    function objectionStatus(uint256 candidateId, uint256 feedbackId) external view returns (ObjectionStatus);
    function isDescendant(uint256 ancestorId, uint256 candidateId) external view returns (bool descendant, bool determinable);
    function intakeClosedAt(uint256 candidateId) external view returns (uint48 at, uint256 statementId);
    function intakeStatus(uint256 candidateId) external view returns (Check);
    function reviewClosureCheck(uint256 candidateId) external view returns (Check result, uint256 openObjections);
    function selectionsOf(uint256 candidateId) external view returns (uint256[] memory);
    function selectionsFor(uint256 sessionId, bytes32 purpose) external view returns (uint256[] memory);
    function commitmentOf(uint256 sessionId, address participant) external view returns (bytes32 commitment, CommitState state);
    function provenanceOf(uint256 sessionId, address participant, address declarer) external view returns (uint8 mode, bytes32 provenanceHash);
}

/// @notice Role bits for `grantRoles` / `revokeRoles` / `rolesOf`.
library CoevolutionRoles {
    uint32 internal constant HOST = 1;      // open/close session, grant roles, advance rounds, relay, close intake
    uint32 internal constant PROPOSE = 2;   // submit candidates, commit and reveal seeds
    uint32 internal constant REVIEW = 4;    // file reviews
    uint32 internal constant SELECT = 8;    // file selections
    uint32 internal constant INTAKE = 16;   // close intake, post intake digests
    uint32 internal constant OBJECTIVE = 32;// change the objective version
    uint32 internal constant RELAY = 64;    // record relays without HOST
    uint32 internal constant ALL = 127;
}

/// @notice Statement codes, by kind.
library CoevolutionCodes {
    // FEEDBACK severity
    uint8 internal constant SEVERITY_MATERIAL = 1;
    uint8 internal constant SEVERITY_MINOR = 2;
    uint8 internal constant SEVERITY_SUGGESTION = 3;
    // RESPONSE disposition
    uint8 internal constant RESPONSE_ADOPTED = 1;
    uint8 internal constant RESPONSE_PARTIAL = 2;
    uint8 internal constant RESPONSE_REJECTED = 3;
    uint8 internal constant RESPONSE_DEFERRED = 4;
    // REVIEW verdict
    uint8 internal constant REVIEW_CLOSED = 1;
    uint8 internal constant REVIEW_OPEN = 2;
    uint8 internal constant REVIEW_UNDETERMINABLE = 3;
    uint8 internal constant REVIEW_CARRIED = 4;
    // SELECTION status
    uint8 internal constant SELECTION_SELECTED = 1;
    uint8 internal constant SELECTION_CONDITIONAL = 2;
    uint8 internal constant SELECTION_DEFERRED = 3;
    uint8 internal constant SELECTION_NOT_SELECTED = 4;
    uint8 internal constant SELECTION_WITHDRAWN = 5;
    // OUTCOME result
    uint8 internal constant OUTCOME_SUCCESS = 1;
    uint8 internal constant OUTCOME_FAILURE = 2;
    uint8 internal constant OUTCOME_INCONCLUSIVE = 3;
    // INTAKE
    uint8 internal constant INTAKE_DIGEST = 1;
    uint8 internal constant INTAKE_CLOSE = 2;
    // PROVENANCE mode
    uint8 internal constant PROVENANCE_SELF = 1;
    uint8 internal constant PROVENANCE_THIRD_PARTY = 2;
    uint8 internal constant PROVENANCE_RESTRICTED = 3;
    uint8 internal constant PROVENANCE_UNKNOWN = 4;
}
