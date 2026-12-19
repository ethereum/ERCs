// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

/// @title  ISwarmKernel — the subset of the swarm registry interface (Swarm AI Framework, reference
///         v0.2) used by the swarm placement adapter. Enum orders and struct layouts are copied
///         verbatim from that registry so that ABI decoding of the returned records matches its
///         deployed contract. Informative: the adapter, not the recruitment registry, depends on it.
interface ISwarmKernel {
    enum Boundary { OPEN, GATED, CLOSED }
    enum Admission { RECRUIT, INHERIT, SELECT }
    enum AuthorityKind { NONE, ADDRESS, ROLE, ANY_MEMBER, INITIATOR }
    enum DecisionPoint { ACTIVATE, ABORT, SUSPEND, RESUME, ADVANCE, CONCLUDE, DISSOLVE, SUCCEED, ADMIT, REMOVE,
                         REINSTATE, AMEND, ATTACH, DETACH, SET_ACCOUNT, REPRESENT }
    enum LifecycleState { NONE, FORMING, ACTIVE, SUSPENDED, CONCLUDING, DISSOLVED }
    enum OutcomeType { NONE, ACHIEVED, PARTIAL, FAILED, ABANDONED, SUPERSEDED }
    enum Reason { NONE, AUTHORITY, ACCEPTANCE, RECRUITMENT_EXPIRED, TIMEOUT, INACTIVITY, ROSTER_LOST, SUCCESSION }
    enum MemberStatus { NONE, CANDIDATE, ACTIVE, SUSPENDED, EXITED }
    enum SuspensionCause { NONE, AUTHORITY, INELIGIBLE }
    enum ExitReason { NONE, LEFT, REMOVED, INELIGIBLE, NOT_CARRIED, REPLACED, SWARM_DISSOLVED }

    struct Authority { AuthorityKind kind; address target; bytes32 roleId; }
    struct Origin { bytes32 kind; bytes32 ref; }
    struct PhaseSpec {
        bytes32 name; bytes32 payoff; bytes32 topology; bytes32 coordination;
        Boundary boundary; Admission admission; uint64 inputWindow; bytes32 descriptorHash;
    }
    struct Swarm {
        bytes32 specHash; bytes32 charterHash; bytes32 commitmentHash; uint32 charterVersion; uint32 commitmentVersion;
        string charterURI; address initiator; Origin origin; bytes32 parentId; bytes32 predecessorId; bytes32 successorId;
        address account; LifecycleState state; OutcomeType outcome; Reason reason; bytes32 resultHash; uint32 phase;
        uint32 rosterPhase; uint64 revision; uint64 formedAt; uint64 activatedAt; uint64 phaseStartedAt; uint64 suspendedAt;
        uint64 concludedAt; uint64 dissolvedAt; uint64 lastAmendedAt; uint64 exitWindowUntil; uint64 lastActivity;
    }
    struct Member {
        bytes32 roleId; MemberStatus status; SuspensionCause suspension; ExitReason exitReason;
        bool admitted; bool accepted; bool substituted; uint32 admittedPhase; uint32 carriedPhase;
        uint64 admittedAt; uint64 suspendedAt; uint64 exitedAt; uint64 lastActivity;
        bytes32 acceptedCharter; uint32 acceptedVersion; uint32 acceptedCommitment;
    }

    function getSwarm(bytes32 swarmId) external view returns (Swarm memory);
    function phaseSpecOf(bytes32 swarmId, uint32 phase) external view returns (PhaseSpec memory);
    function getMember(bytes32 swarmId, address account) external view returns (Member memory);
    function memberStatus(bytes32 swarmId, address account) external view returns (MemberStatus status, ExitReason exitReason);
    function seatEpochOf(bytes32 swarmId, address account) external view returns (uint256);
    function acceptedCharterOf(bytes32 swarmId, address account) external view
        returns (bytes32 charterHash, uint32 charterVersion, uint32 commitmentVersion);
    function authorityOf(bytes32 swarmId, DecisionPoint decisionPoint) external view returns (Authority memory);
    function isAuthorized(bytes32 swarmId, DecisionPoint decisionPoint, address account) external view returns (bool);
    function roleCount(bytes32 swarmId, bytes32 roleId) external view returns (uint32 active, uint32 suspended);

    function admit(bytes32 swarmId, address account, bytes32 roleId) external;
    function substitute(bytes32 swarmId, address previous, address next) external;
    function joinBySig(bytes32 swarmId, address account, bytes32 roleId, bytes32 charterHash,
                       uint256 deadline, bytes calldata signature) external;
}
