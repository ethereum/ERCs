// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.28;

import {IAgentCoevolution, CoevolutionRoles, CoevolutionCodes} from "./IAgentCoevolution.sol";
import {ICoevolutionErrors} from "./ICoevolutionErrors.sol";

/// @title Agent Coevolution reference registry: shared storage and internal logic
/// @notice Every module of the reference registry inherits this contract, so all of them
///         use one storage layout. Modules run only through the registry's delegatecall,
///         never on their own storage.
abstract contract CoevolutionStorage is ICoevolutionErrors {
    struct Commitment {
        bytes32 commitment;
        IAgentCoevolution.CommitState state;
    }

    struct Provenance {
        uint8 mode;
        bytes32 provenanceHash;
    }

    uint256 internal constant NODE_CAP = 128; // ancestry nodes examined by a closure check

    uint256 internal sessionCount;
    uint256 internal candidateCount;
    uint256 internal statementCount;

    mapping(uint256 => IAgentCoevolution.SessionInfo) internal _sessions;
    mapping(uint256 => mapping(uint32 => bytes32)) internal _objectives;
    mapping(uint256 => mapping(address => uint32)) internal _roles;
    mapping(uint256 => uint256) internal _activeSelections; // sessionId => SELECTED/CONDITIONAL selections not withdrawn
    mapping(uint256 => uint256) internal _unrevealed;       // sessionId => committed but not revealed/forfeited
    mapping(uint256 => mapping(address => Commitment)) internal _commitments;
    mapping(uint256 => mapping(address => mapping(address => Provenance))) internal _provenance;

    mapping(uint256 => IAgentCoevolution.Candidate) internal _candidates;
    mapping(uint256 => IAgentCoevolution.Parent[]) internal _parents;
    mapping(uint256 => uint256[]) internal _influences;
    mapping(uint256 => uint256[]) internal _objections;     // candidateId => material FEEDBACK ids filed on it
    mapping(uint256 => uint48) internal _intakeClosedAt;    // candidateId => explicit close timepoint
    mapping(uint256 => uint256) internal _intakeDigest;     // candidateId => latest INTAKE DIGEST statement
    mapping(uint256 => uint256) internal _intakeClose;      // candidateId => INTAKE CLOSE statement
    mapping(uint256 => uint256[]) internal _selections;     // candidateId => SELECTION statement ids
    mapping(uint256 => mapping(bytes32 => uint256[])) internal _selectionsFor; // sessionId => purpose => ids
    mapping(uint256 => mapping(uint256 => uint256)) internal _latestReview;     // candidateId => feedbackId => reviewId

    mapping(uint256 => IAgentCoevolution.Statement) internal _statements;


    // ------------------------------------------------------------------
    // Internal logic shared by the modules
    // ------------------------------------------------------------------

    /// @dev Every timepoint recorded or compared by the registry: the block timestamp as uint48.
    function _now() internal view virtual returns (uint48) {
        return uint48(block.timestamp);
    }

    function _session(uint256 sessionId) internal view returns (IAgentCoevolution.SessionInfo storage s) {
        if (sessionId == 0 || sessionId > sessionCount) revert AC_UnknownSession();
        s = _sessions[sessionId];
    }

    function _openSession(uint256 sessionId) internal view returns (IAgentCoevolution.SessionInfo storage s) {
        s = _session(sessionId);
        if (s.state != IAgentCoevolution.SessionState.OPEN) revert AC_SessionNotOpen();
    }

    function _requireRole(uint256 sessionId, uint32 role) internal view {
        if ((_roles[sessionId][msg.sender] & role) == 0) revert AC_NotAuthorised(role);
    }

    function _requireProposer(IAgentCoevolution.SessionInfo storage s, uint256 sessionId) internal view {
        if (!s.config.openProposals) _requireRole(sessionId, CoevolutionRoles.PROPOSE);
    }

    function _candidateIn(uint256 sessionId, uint256 candidateId) internal view returns (IAgentCoevolution.Candidate storage c) {
        if (candidateId == 0 || candidateId > candidateCount) revert AC_UnknownCandidate();
        c = _candidates[candidateId];
        if (c.sessionId != sessionId) revert AC_WrongSession();
    }

    function _statementIn(uint256 sessionId, uint256 statementId, IAgentCoevolution.Kind kind) internal view returns (IAgentCoevolution.Statement storage st) {
        if (statementId == 0 || statementId > statementCount) revert AC_UnknownStatement();
        st = _statements[statementId];
        if (st.sessionId != sessionId) revert AC_WrongSession();
        if (st.kind != kind) revert AC_WrongKind();
    }

    function _intakeOpen(IAgentCoevolution.SessionInfo storage s, uint256 candidateId) internal view returns (bool) {
        if (_intakeClosedAt[candidateId] != 0) return false;
        uint48 window = s.config.intakeWindow;
        if (window == 0) return true;
        return _now() < _candidates[candidateId].submittedAt + window;
    }

    function _statusFromReview(uint256 candidateId, uint256 feedbackId) internal view returns (IAgentCoevolution.ObjectionStatus) {
        uint256 rid = _latestReview[candidateId][feedbackId];
        if (rid == 0) return IAgentCoevolution.ObjectionStatus.OPEN;
        uint8 verdict = _statements[rid].code;
        if (verdict == CoevolutionCodes.REVIEW_CLOSED) return IAgentCoevolution.ObjectionStatus.CLOSED;
        if (verdict == CoevolutionCodes.REVIEW_CARRIED) return IAgentCoevolution.ObjectionStatus.CARRIED;
        if (verdict == CoevolutionCodes.REVIEW_UNDETERMINABLE) return IAgentCoevolution.ObjectionStatus.UNDETERMINED;
        return IAgentCoevolution.ObjectionStatus.OPEN;
    }

    /// @dev A CARRIED review on `candidateId` requires a direct same-session parent on which
    ///      the objection is CLOSED or CARRIED.
    function _parentClosed(uint256 sessionId, uint256 candidateId, uint256 feedbackId) internal view returns (bool) {
        IAgentCoevolution.Parent[] storage ps = _parents[candidateId];
        for (uint256 i = 0; i < ps.length; i++) {
            if (ps[i].sessionId != sessionId) continue;
            IAgentCoevolution.ObjectionStatus st = _statusFromReview(ps[i].candidateId, feedbackId);
            if (st == IAgentCoevolution.ObjectionStatus.CLOSED || st == IAgentCoevolution.ObjectionStatus.CARRIED) return true;
        }
        return false;
    }

    /// @dev Breadth-first walk over every in-registry parent edge, in any session, bounded by
    ///      NODE_CAP. Objection scope adds the same-session condition on the two endpoints; the
    ///      path between them may pass through other sessions.
    function _isDescendant(uint256 ancestorId, uint256 candidateId) internal view returns (bool descendant, bool determinable) {
        if (ancestorId == candidateId) return (true, true);
        if (_candidates[candidateId].sessionId == 0 || _candidates[ancestorId].sessionId == 0) return (false, true);
        uint256[] memory nodes = new uint256[](NODE_CAP);
        uint256 count = 0;
        uint256 head = 0;
        nodes[count++] = candidateId;
        while (head < count) {
            IAgentCoevolution.Parent[] storage ps = _parents[nodes[head++]];
            for (uint256 i = 0; i < ps.length; i++) {
                if (ps[i].sessionId == 0) continue; // external material has no parents here
                uint256 pid = ps[i].candidateId;
                if (pid == ancestorId) return (true, true);
                bool seen = false;
                for (uint256 j = 0; j < count; j++) {
                    if (nodes[j] == pid) {
                        seen = true;
                        break;
                    }
                }
                if (seen) continue;
                if (count == NODE_CAP) return (false, false);
                nodes[count++] = pid;
            }
        }
        return (false, true);
    }

    function _file(
        uint256 sessionId,
        IAgentCoevolution.Kind kind,
        uint8 code,
        address subject,
        uint256 candidateId,
        uint256 targetStatementId,
        bytes32 claimHash,
        bytes32 evidenceHash,
        bytes32 auxHash,
        bytes32 purpose
    ) internal returns (uint256 statementId) {
        statementId = ++statementCount;
        IAgentCoevolution.Statement storage st = _statements[statementId];
        st.sessionId = sessionId;
        st.kind = kind;
        st.code = code;
        st.filer = msg.sender;
        st.subject = subject;
        st.candidateId = candidateId;
        st.targetStatementId = targetStatementId;
        st.claimHash = claimHash;
        st.evidenceHash = evidenceHash;
        st.auxHash = auxHash;
        st.purpose = purpose;
        st.objectiveVersion = _sessions[sessionId].objectiveVersion;
        st.filedAt = _now();
        emit IAgentCoevolution.StatementFiled(sessionId, statementId, kind, code, msg.sender, candidateId, targetStatementId);
    }

    function _newCandidate(
        IAgentCoevolution.SessionInfo storage s,
        uint256 sessionId,
        bytes32 contentHash,
        bytes32 noteHash,
        IAgentCoevolution.Derivation derivation,
        uint32 generation
    ) internal returns (uint256 candidateId) {
        candidateId = ++candidateCount;
        IAgentCoevolution.Candidate storage c = _candidates[candidateId];
        c.sessionId = sessionId;
        c.author = msg.sender;
        c.derivation = derivation;
        c.generation = generation;
        c.round = s.round;
        c.objectiveVersion = s.objectiveVersion;
        c.submittedAt = _now();
        c.contentHash = contentHash;
        c.noteHash = noteHash;
        emit IAgentCoevolution.CandidateSubmitted(sessionId, candidateId, msg.sender, derivation, generation, s.round, contentHash);
    }

    function _intakeStatus(uint256 candidateId) internal view returns (IAgentCoevolution.Check) {
        IAgentCoevolution.Candidate storage c = _candidates[candidateId];
        if (c.sessionId == 0) return IAgentCoevolution.Check.NOT_APPLICABLE;
        IAgentCoevolution.SessionInfo storage s = _sessions[c.sessionId];
        if (s.config.intakeMode == IAgentCoevolution.IntakeMode.NONE) return IAgentCoevolution.Check.UNDETERMINABLE;
        if (_intakeOpen(s, candidateId)) return IAgentCoevolution.Check.UNDETERMINABLE;
        if (s.config.intakeMode == IAgentCoevolution.IntakeMode.ONCHAIN) return IAgentCoevolution.Check.SATISFIED;
        uint256 digestId = _intakeDigest[candidateId];
        if (digestId == 0) return IAgentCoevolution.Check.UNDETERMINABLE;
        if (uint256(_statements[digestId].auxHash) != _objections[candidateId].length) return IAgentCoevolution.Check.UNDETERMINABLE;
        return IAgentCoevolution.Check.SATISFIED;
    }
}
