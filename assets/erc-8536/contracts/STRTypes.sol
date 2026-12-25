// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

/// @title  STR — Swarm Task Recruitment: shared types (reference v0.1)
/// @notice A recruitment is three layered records. A *call* keeps the continuous identity of a
///         recruitment for one task version into one roster. A *round* fixes one version of the
///         rules, windows and quotas and ends with its own outcome. A *placement* is one account's
///         assent to one round's terms, the selection made on it and — when it is delivered —
///         the placement receipt: which seat, which epoch, which phase, by which method.
library STRTypes {
    // ------------------------------------------------------------------ call

    /// Who the recruiter speaks for.
    enum Mandate {
        NONE,       // an independent organizer recruiting for its own team around a public task
        DELEGATED   // a recruiter named for this task version by the task's publisher (Section 4.2)
    }

    /// A content- and version-bound reference to the task (or other obligation) recruited for.
    struct TaskRef {
        uint256 chainId;
        address target;    // the task contract
        uint256 id;        // the task id (token id)
        uint64  version;   // the task's monotonic content version the recruitment is bound to
        bytes32 taskHash;  // the task's content commitment at that version
    }

    /// How many seats of a role the recruitment wants (round quota) or the task requires (call requirement).
    struct RoleQuota {
        bytes32 roleId;
        uint32  min;  // seats required for the quota to count as met
        uint32  max;  // seats this round may deliver; 0 = unbounded (rounds only)
    }

    struct CallInput {
        TaskRef     task;
        address     source;           // IObligationSource reading `task`; zero = no obligation reads
        Mandate     mandate;
        bytes32     mandateId;        // DELEGATED: the mandate registration (Section 4.2); otherwise zero
        address     sink;             // IPlacementSink that seats delivered placements
        bytes32     swarmId;          // the roster recruited into (a sink-defined identifier)
        bytes32     requirementHash;  // commitment to the task's composition requirement document
        RoleQuota[] requirement;      // the composition condition `coverageMet` evaluates
        string      uri;              // transport hint for the call document
    }

    struct Call {
        address recruiter;
        TaskRef task;
        address source;
        Mandate mandate;
        bytes32 mandateId;
        address sink;
        bytes32 swarmId;
        bytes32 requirementHash;
        string  uri;
        uint64  openedAt;
        uint64  retiredAt;
        uint32  roundCount;
        bytes32 liveRound;  // the one round that is not CLOSED; zero when none
    }

    /// A mandate: the task's publisher names a recruiter for one task version.
    struct Mandate_ {
        TaskRef task;
        address source;
        address recruiter;
        bytes32 scopeHash;  // commitment to the scope document (roles, budget, exclusivity)
        uint64  until;      // expiry; 0 = none
        uint64  registeredAt;
        bool    revoked;
    }

    // ------------------------------------------------------------------ round

    enum Intake {
        BATCH,    // assents close, the pool freezes, selection runs over the frozen pool, then delivery
        ROLLING   // assent, selection and delivery interleave while the round is open
    }

    enum SelectorKind {
        ADDRESS,  // an account (or contract) records selections
        MODULE    // an ISelectionModule orders the frozen pool; the kernel applies the quotas (BATCH only)
    }

    enum RoundState { NONE, OPEN, SELECTING, DELIVERING, CLOSED }

    enum RoundOutcome {
        NONE,
        FILLED,     // every role quota's `min` was delivered by this round
        PARTIAL,    // some placements were delivered, not every `min`
        UNFILLED,   // nothing was delivered and the round ran out
        CANCELLED   // the recruiter closed the round before anything was delivered
    }

    struct RoundInput {
        bytes32      policyHash;   // commitment to the round's rule document (screening, selection, tie rules)
        bytes32      termsHash;    // commitment to the terms every assent of this round accepts
        Intake       intake;
        SelectorKind selectorKind;
        address      selector;     // the selecting account, or the ISelectionModule
        address      screen;       // IScreeningModule consulted at assent; zero = none
        address      bond;         // IBondModule locked at delivery; zero = none
        address      observer;     // who may report and cure response-duty lapses; zero = the recruiter
        uint64       assentUntil;  // no assents after; > 0
        uint64       deliverUntil; // no deliveries after; anyone may close the round after; >= assentUntil
        uint64       cureWindow;   // seconds after a reported lapse in which it can be cured
        uint32       phase;        // the sink phase the round seats into
        RoleQuota[]  roles;        // quotas; a role not listed cannot be assented to
    }

    struct Round {
        bytes32      callId;
        uint32       index;
        RoundState   state;
        RoundOutcome outcome;
        bytes32      policyHash;
        bytes32      termsHash;
        Intake       intake;
        SelectorKind selectorKind;
        address      selector;
        address      screen;
        address      bond;
        address      observer;
        uint64       assentUntil;
        uint64       deliverUntil;
        uint64       cureWindow;
        uint32       phase;
        uint64       openedAt;
        uint64       closedAt;
        bytes32      poolRoot;        // BATCH: keccak256 of the frozen pool's placement ids, in assent order
        bytes32      inputsRoot;      // MODULE: the selection module's commitment to its inputs, taken at the freeze
        bytes32      rankRoot;        // MODULE: keccak256 of the order the module returned, as applied
        uint32       assentCount;     // every assent recorded, withdrawn ones included
        uint32       deliveredCount;
    }

    // ------------------------------------------------------------------ terms offer

    /// New terms for a delivered placement, offered by the call's recruiter against the terms version
    /// they replace; the placement's account accepts them by `reaffirm`. One open offer per placement.
    struct TermsOffer {
        uint32  baseVersion;
        bytes32 termsHash;
        bytes32 actionRoot;
    }

    // ------------------------------------------------------------------ placement

    enum Screen { PENDING, PASS, FAIL, DEFERRED }

    enum PlacementState {
        NONE,
        ASSENTED,   // the candidate's assent stands
        SELECTED,   // a selection was recorded on it
        DELIVERED,  // seated (or an incumbent's new work recorded); the receipt is final
        WITHDRAWN,  // the candidate withdrew before delivery
        EXPIRED     // the assent or the offer ran out before delivery
    }

    enum Selection {
        NONE,
        RECOMMENDED,  // a recommendation, not an offer
        WAITLISTED,   // next in line; becomes deliverable only by a later selection
        CONDITIONAL,  // deliverable only inside a group delivery that satisfies its group condition
        DELIVERABLE   // may be delivered now
    }

    enum DeliveryKind {
        NONE,
        SEATED,     // this round's delivery put the account in the seat
        INCUMBENT   // the account already held the seat; the round recorded new work on it
    }

    enum DeliveryMethod { NONE, ADMIT, SUBSTITUTE, INCUMBENT }

    struct AssentInput {
        bytes32 roundId;
        bytes32 roleId;
        bytes32 termsHash;        // MUST equal the round's termsHash
        bytes32 dataHash;         // commitment to the application document (capability claim, evidence refs, limits)
        bytes32 actionRoot;       // Merkle root of the action references the candidate authorizes under these terms
        uint256 bid;              // optional price or capacity figure read by selection modules; 0 = none
        bytes32 groupId;          // group condition: zero = none
        uint16  groupSize;        // CONDITIONAL: how many placements of `groupId` must be newly seated together
        uint64  expiresAt;        // the assent lapses after; > 0
        bool    revocable;        // may the candidate withdraw before delivery
        bytes32 charterHash;      // sink-side acceptance carried with the assent (zero = the candidate confirms on the sink itself)
        uint256 charterDeadline;
        bytes   charterSig;
    }

    struct Placement {
        bytes32        roundId;
        address        account;
        bytes32        roleId;
        bytes32        termsHash;
        bytes32        dataHash;
        bytes32        actionRoot;
        uint256        bid;
        bytes32        groupId;
        uint16         groupSize;
        uint64         expiresAt;
        bool           revocable;
        Screen         screen;
        PlacementState state;
        Selection      selection;
        bytes32        ruleRef;      // what the selection was made under (a module + pool root, a signed list, a decision id)
        uint64         assentedAt;
        uint64         selectedAt;
        // ---- receipt (set at delivery)
        DeliveryKind   kind;
        DeliveryMethod method;
        uint256        seatEpoch;
        uint32         phase;
        uint64         deliveredAt;
        uint32         termsVersion; // 1 at delivery; incremented by every reaffirmation
        bytes32        previous;     // SUBSTITUTE: the placement it replaced
        bytes32        supersededBy; // set when a later placement replaced this seat
        // ---- response duty
        uint64         lapsedAt;     // open lapse report; 0 = none
        bytes32        lapseRef;
    }
}
