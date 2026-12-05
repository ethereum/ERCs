// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.28;

import {IAgentCoevolution, CoevolutionRoles, CoevolutionCodes} from "./IAgentCoevolution.sol";
import {IERC165} from "./interfaces/IERC165.sol";
import {IERC6372} from "./interfaces/IERC6372.sol";

/// @title Agent Coevolution reference registry
/// @notice Reference implementation of IAgentCoevolution. One registry hosts many sessions.
///         Identifiers of sessions, candidates and statements are global to the registry so
///         that candidates can reference parents in other sessions.
/// @dev    The registry holds no funds, executes no effects and contains no selection
///         logic: it records who proposed, objected, responded, reviewed and selected what,
///         and answers the lineage and closure queries that consumers rely on.
contract AgentCoevolutionRegistry is IAgentCoevolution, IERC165, IERC6372 {
    // ------------------------------------------------------------------
    // Errors
    // ------------------------------------------------------------------

    error AC_UnknownSession();
    error AC_UnknownCandidate();
    error AC_UnknownStatement();
    error AC_SessionNotOpen();
    error AC_NotAuthorised(uint32 required);
    error AC_InvalidConfig();
    error AC_InvalidDerivation();
    error AC_InvalidParent(uint256 index);
    error AC_InvalidInfluence(uint256 index);
    error AC_InvalidCode();
    error AC_WrongSession();
    error AC_WrongKind();
    error AC_NotAuthor();
    error AC_AuthorMayNotSelect();
    error AC_ConditionsRequired();
    error AC_BlindRoundActive();
    error AC_CommitWindowClosed();
    error AC_RevealWindowClosed();
    error AC_AlreadyCommitted();
    error AC_NothingToReveal();
    error AC_CommitmentMismatch();
    error AC_RevealsPending();
    error AC_RoundLimit();
    error AC_IntakeClosed();
    error AC_IntakeOpen();
    error AC_NotInScope();
    error AC_CarryNotAllowed();
    error AC_NotSelector();
    error AC_NothingSelected();
    error AC_AlreadyClosed();

    // ------------------------------------------------------------------
    // Storage
    // ------------------------------------------------------------------

    struct Commitment {
        bytes32 commitment;
        CommitState state;
    }

    struct Provenance {
        uint8 mode;
        bytes32 provenanceHash;
    }

    uint256 internal constant NODE_CAP = 128; // ancestry nodes examined by a closure check

    uint256 public sessionCount;
    uint256 public candidateCount;
    uint256 public statementCount;

    mapping(uint256 => SessionInfo) internal _sessions;
    mapping(uint256 => mapping(uint32 => bytes32)) internal _objectives;
    mapping(uint256 => mapping(address => uint32)) internal _roles;
    mapping(uint256 => uint256) internal _activeSelections; // sessionId => SELECTED/CONDITIONAL selections not withdrawn
    mapping(uint256 => uint256) internal _unrevealed;       // sessionId => committed but not revealed/forfeited
    mapping(uint256 => mapping(address => Commitment)) internal _commitments;
    mapping(uint256 => mapping(address => mapping(address => Provenance))) internal _provenance;

    mapping(uint256 => Candidate) internal _candidates;
    mapping(uint256 => Parent[]) internal _parents;
    mapping(uint256 => uint256[]) internal _influences;
    mapping(uint256 => uint256[]) internal _objections;     // candidateId => material FEEDBACK ids filed on it
    mapping(uint256 => uint48) internal _intakeClosedAt;    // candidateId => explicit close timepoint
    mapping(uint256 => uint256) internal _intakeDigest;     // candidateId => latest INTAKE statement
    mapping(uint256 => uint256[]) internal _selections;     // candidateId => SELECTION statement ids
    mapping(uint256 => mapping(bytes32 => uint256[])) internal _selectionsFor; // sessionId => purpose => ids
    mapping(uint256 => mapping(uint256 => uint256)) internal _latestReview;     // candidateId => feedbackId => reviewId

    mapping(uint256 => Statement) internal _statements;

    // ------------------------------------------------------------------
    // ERC-165 / ERC-6372
    // ------------------------------------------------------------------

    function supportsInterface(bytes4 interfaceId) public pure virtual returns (bool) {
        return interfaceId == type(IERC165).interfaceId
            || interfaceId == type(IERC6372).interfaceId
            || interfaceId == type(IAgentCoevolution).interfaceId;
    }

    function clock() public view virtual returns (uint48) {
        return uint48(block.timestamp);
    }

    // solhint-disable-next-line func-name-mixedcase
    function CLOCK_MODE() public pure virtual returns (string memory) {
        return "mode=timestamp";
    }

    // ------------------------------------------------------------------
    // Session lifecycle
    // ------------------------------------------------------------------

    function openSession(SessionConfig calldata config) external returns (uint256 sessionId) {
        if (config.objectiveHash == bytes32(0)) revert AC_InvalidConfig();
        if (config.blindFirstRound) {
            if (config.commitDeadline <= clock() || config.revealDeadline <= config.commitDeadline) revert AC_InvalidConfig();
        }
        sessionId = ++sessionCount;
        SessionInfo storage s = _sessions[sessionId];
        s.config = config;
        s.state = SessionState.OPEN;
        s.host = msg.sender;
        s.round = 0;
        s.objectiveVersion = 1;
        s.openedAt = clock();
        _objectives[sessionId][1] = config.objectiveHash;
        _roles[sessionId][msg.sender] = CoevolutionRoles.ALL;
        emit SessionOpened(sessionId, msg.sender, config.charterHash, config.objectiveHash);
        emit RolesChanged(sessionId, msg.sender, CoevolutionRoles.ALL);
        emit ObjectiveChanged(sessionId, 1, config.objectiveHash);
    }

    function grantRoles(uint256 sessionId, address account, uint32 roles) external {
        _requireRole(sessionId, CoevolutionRoles.HOST);
        uint32 next = _roles[sessionId][account] | roles;
        _roles[sessionId][account] = next;
        emit RolesChanged(sessionId, account, next);
    }

    function revokeRoles(uint256 sessionId, address account, uint32 roles) external {
        _requireRole(sessionId, CoevolutionRoles.HOST);
        uint32 next = _roles[sessionId][account] & ~roles;
        _roles[sessionId][account] = next;
        emit RolesChanged(sessionId, account, next);
    }

    function setObjective(uint256 sessionId, bytes32 objectiveHash, bytes32 noteHash)
        external
        returns (uint256 statementId, uint32 version)
    {
        SessionInfo storage s = _openSession(sessionId);
        _requireRole(sessionId, CoevolutionRoles.OBJECTIVE);
        if (objectiveHash == bytes32(0)) revert AC_InvalidConfig();
        version = ++s.objectiveVersion;
        _objectives[sessionId][version] = objectiveHash;
        statementId = _file(sessionId, Kind.OBJECTIVE, 0, address(0), 0, 0, objectiveHash, bytes32(0), noteHash, bytes32(0));
        emit ObjectiveChanged(sessionId, version, objectiveHash);
    }

    function addFact(uint256 sessionId, bytes32 factHash, bytes32 evidenceHash) external returns (uint256 statementId) {
        SessionInfo storage s = _session(sessionId);
        if (!s.config.openFeedback && _roles[sessionId][msg.sender] == 0) revert AC_NotAuthorised(0);
        statementId = _file(sessionId, Kind.FACT, 0, address(0), 0, 0, factHash, evidenceHash, bytes32(0), bytes32(0));
    }

    function advanceRound(uint256 sessionId) external {
        SessionInfo storage s = _openSession(sessionId);
        _requireRole(sessionId, CoevolutionRoles.HOST);
        if (s.config.blindFirstRound && s.round == 0) {
            if (clock() < s.config.commitDeadline || _unrevealed[sessionId] != 0) revert AC_RevealsPending();
        }
        if (s.config.maxRounds != 0 && s.round + 1 >= s.config.maxRounds) revert AC_RoundLimit();
        s.round += 1;
        emit RoundAdvanced(sessionId, s.round);
    }

    function closeSession(uint256 sessionId, SessionState state, bytes32 summaryHash) external returns (uint256 statementId) {
        SessionInfo storage s = _openSession(sessionId);
        _requireRole(sessionId, CoevolutionRoles.HOST);
        if (state == SessionState.OPEN) revert AC_InvalidCode();
        if (state == SessionState.CONVERGED && _activeSelections[sessionId] == 0) revert AC_NothingSelected();
        s.state = state;
        s.closedAt = clock();
        statementId = _file(sessionId, Kind.CLOSURE, uint8(state), address(0), 0, 0, summaryHash, bytes32(0), bytes32(0), bytes32(0));
        emit SessionClosed(sessionId, state, summaryHash);
    }

    // ------------------------------------------------------------------
    // Blind first round profile
    // ------------------------------------------------------------------

    function commitSeed(uint256 sessionId, bytes32 commitment) external {
        SessionInfo storage s = _openSession(sessionId);
        if (!s.config.blindFirstRound || s.round != 0) revert AC_BlindRoundActive();
        _requireProposer(s, sessionId);
        if (clock() >= s.config.commitDeadline) revert AC_CommitWindowClosed();
        Commitment storage c = _commitments[sessionId][msg.sender];
        if (c.state != CommitState.NONE) revert AC_AlreadyCommitted();
        if (commitment == bytes32(0)) revert AC_InvalidConfig();
        c.commitment = commitment;
        c.state = CommitState.COMMITTED;
        _unrevealed[sessionId] += 1;
        emit SeedCommitted(sessionId, msg.sender, commitment);
    }

    function revealSeed(uint256 sessionId, bytes32 contentHash, bytes32 salt, bytes32 noteHash)
        external
        returns (uint256 candidateId)
    {
        SessionInfo storage s = _openSession(sessionId);
        if (!s.config.blindFirstRound || s.round != 0) revert AC_BlindRoundActive();
        if (clock() < s.config.commitDeadline) revert AC_CommitWindowClosed();
        if (clock() >= s.config.revealDeadline) revert AC_RevealWindowClosed();
        Commitment storage c = _commitments[sessionId][msg.sender];
        if (c.state != CommitState.COMMITTED) revert AC_NothingToReveal();
        if (keccak256(abi.encode(sessionId, msg.sender, contentHash, salt)) != c.commitment) revert AC_CommitmentMismatch();
        c.state = CommitState.REVEALED;
        _unrevealed[sessionId] -= 1;
        candidateId = _newCandidate(s, sessionId, contentHash, noteHash, Derivation.SEED, 0);
    }

    function forfeitCommitment(uint256 sessionId, address participant) external {
        SessionInfo storage s = _session(sessionId);
        if (clock() < s.config.revealDeadline) revert AC_RevealWindowClosed();
        Commitment storage c = _commitments[sessionId][participant];
        if (c.state != CommitState.COMMITTED) revert AC_NothingToReveal();
        c.state = CommitState.FORFEITED;
        _unrevealed[sessionId] -= 1;
        emit CommitmentForfeited(sessionId, participant);
    }

    // ------------------------------------------------------------------
    // Candidates
    // ------------------------------------------------------------------

    function submitCandidate(
        uint256 sessionId,
        bytes32 contentHash,
        bytes32 noteHash,
        Derivation derivation,
        Parent[] calldata parents,
        uint256[] calldata influences
    ) external returns (uint256 candidateId) {
        SessionInfo storage s = _openSession(sessionId);
        _requireProposer(s, sessionId);
        if (s.config.blindFirstRound && s.round == 0) revert AC_BlindRoundActive();
        if (contentHash == bytes32(0)) revert AC_InvalidConfig();

        uint32 generation = _validateParents(sessionId, derivation, parents);
        candidateId = _newCandidate(s, sessionId, contentHash, noteHash, derivation, generation);

        Parent[] storage stored = _parents[candidateId];
        for (uint256 i = 0; i < parents.length; i++) {
            Parent memory p = parents[i];
            if (p.sessionId != 0) p.contentHash = _candidates[p.candidateId].contentHash;
            stored.push(p);
        }
        for (uint256 i = 0; i < influences.length; i++) {
            if (influences[i] == 0 || influences[i] > statementCount) revert AC_InvalidInfluence(i);
            _influences[candidateId].push(influences[i]);
        }
    }

    function _validateParents(uint256 sessionId, Derivation derivation, Parent[] calldata parents)
        internal
        view
        returns (uint32 generation)
    {
        uint256 n = parents.length;
        if (derivation == Derivation.SEED) {
            if (n != 0) revert AC_InvalidDerivation();
            return 0;
        }
        if (derivation == Derivation.REVISION && n != 1) revert AC_InvalidDerivation();
        if (derivation == Derivation.RECOMBINATION && n < 2) revert AC_InvalidDerivation();
        if (derivation == Derivation.IMPORT && n == 0) revert AC_InvalidDerivation();

        uint32 maxGen = 0;
        for (uint256 i = 0; i < n; i++) {
            Parent calldata p = parents[i];
            if (p.sessionId == 0) {
                // external material
                if (p.candidateId != 0 || p.contentHash == bytes32(0)) revert AC_InvalidParent(i);
                if (derivation == Derivation.REVISION) revert AC_InvalidParent(i);
                continue;
            }
            if (p.candidateId == 0 || p.candidateId > candidateCount) revert AC_InvalidParent(i);
            Candidate storage pc = _candidates[p.candidateId];
            if (pc.sessionId != p.sessionId) revert AC_InvalidParent(i);
            if (p.contentHash != bytes32(0) && p.contentHash != pc.contentHash) revert AC_InvalidParent(i);
            if (derivation == Derivation.REVISION && p.sessionId != sessionId) revert AC_InvalidParent(i);
            if (derivation == Derivation.IMPORT && p.sessionId == sessionId) revert AC_InvalidParent(i);
            if (pc.generation > maxGen) maxGen = pc.generation;
        }
        return maxGen + 1;
    }

    function _newCandidate(
        SessionInfo storage s,
        uint256 sessionId,
        bytes32 contentHash,
        bytes32 noteHash,
        Derivation derivation,
        uint32 generation
    ) internal returns (uint256 candidateId) {
        candidateId = ++candidateCount;
        Candidate storage c = _candidates[candidateId];
        c.sessionId = sessionId;
        c.author = msg.sender;
        c.derivation = derivation;
        c.generation = generation;
        c.round = s.round;
        c.objectiveVersion = s.objectiveVersion;
        c.submittedAt = clock();
        c.contentHash = contentHash;
        c.noteHash = noteHash;
        emit CandidateSubmitted(sessionId, candidateId, msg.sender, derivation, generation, s.round, contentHash);
    }

    // ------------------------------------------------------------------
    // Statements
    // ------------------------------------------------------------------

    function fileFeedback(uint256 sessionId, uint256 candidateId, uint8 severity, bytes32 claimHash, bytes32 evidenceHash)
        external
        returns (uint256 statementId)
    {
        SessionInfo storage s = _session(sessionId);
        _candidateIn(sessionId, candidateId);
        if (!s.config.openFeedback && _roles[sessionId][msg.sender] == 0) revert AC_NotAuthorised(0);
        if (severity == 0 || severity > CoevolutionCodes.SEVERITY_SUGGESTION) revert AC_InvalidCode();
        if (severity == CoevolutionCodes.SEVERITY_MATERIAL) {
            if (!_intakeOpen(s, candidateId)) revert AC_IntakeClosed();
        }
        statementId = _file(sessionId, Kind.FEEDBACK, severity, address(0), candidateId, 0, claimHash, evidenceHash, bytes32(0), bytes32(0));
        if (severity == CoevolutionCodes.SEVERITY_MATERIAL) _objections[candidateId].push(statementId);
    }

    function respond(uint256 sessionId, uint256 feedbackId, uint8 disposition, bytes32 claimHash, bytes32 evidenceHash)
        external
        returns (uint256 statementId)
    {
        _session(sessionId);
        Statement storage f = _statementIn(sessionId, feedbackId, Kind.FEEDBACK);
        if (_candidates[f.candidateId].author != msg.sender) revert AC_NotAuthor();
        if (disposition == 0 || disposition > CoevolutionCodes.RESPONSE_DEFERRED) revert AC_InvalidCode();
        statementId = _file(sessionId, Kind.RESPONSE, disposition, address(0), f.candidateId, feedbackId, claimHash, evidenceHash, bytes32(0), bytes32(0));
    }

    function review(uint256 sessionId, uint256 candidateId, uint256 feedbackId, uint8 verdict, bytes32 claimHash, bytes32 evidenceHash)
        external
        returns (uint256 statementId)
    {
        SessionInfo storage s = _session(sessionId);
        _requireRole(sessionId, CoevolutionRoles.REVIEW);
        _candidateIn(sessionId, candidateId);
        Statement storage f = _statementIn(sessionId, feedbackId, Kind.FEEDBACK);
        if (verdict == 0 || verdict > CoevolutionCodes.REVIEW_CARRIED) revert AC_InvalidCode();
        if (candidateId != f.candidateId) {
            (bool desc, bool det) = _isDescendant(f.candidateId, candidateId);
            if (!desc || !det) revert AC_NotInScope();
        }
        if (verdict == CoevolutionCodes.REVIEW_CARRIED) {
            if (s.config.carryMode != CarryMode.EXPLICIT || candidateId == f.candidateId) revert AC_CarryNotAllowed();
            if (!_parentClosed(sessionId, candidateId, feedbackId)) revert AC_CarryNotAllowed();
        }
        statementId = _file(sessionId, Kind.REVIEW, verdict, address(0), candidateId, feedbackId, claimHash, evidenceHash, bytes32(0), bytes32(0));
        _latestReview[candidateId][feedbackId] = statementId;
    }

    function select(
        uint256 sessionId,
        uint256 candidateId,
        bytes32 purpose,
        uint8 status,
        bytes32 criteriaHash,
        bytes32 evidenceHash,
        bytes32 conditionsHash
    ) external returns (uint256 statementId) {
        SessionInfo storage s = _session(sessionId);
        _requireRole(sessionId, CoevolutionRoles.SELECT);
        Candidate storage c = _candidateIn(sessionId, candidateId);
        if (!s.config.authorMaySelect && c.author == msg.sender) revert AC_AuthorMayNotSelect();
        if (status == 0 || status >= CoevolutionCodes.SELECTION_WITHDRAWN) revert AC_InvalidCode();
        if (status == CoevolutionCodes.SELECTION_CONDITIONAL && conditionsHash == bytes32(0)) revert AC_ConditionsRequired();
        statementId = _file(sessionId, Kind.SELECTION, status, address(0), candidateId, 0, criteriaHash, evidenceHash, conditionsHash, purpose);
        _selections[candidateId].push(statementId);
        _selectionsFor[sessionId][purpose].push(statementId);
        if (status == CoevolutionCodes.SELECTION_SELECTED || status == CoevolutionCodes.SELECTION_CONDITIONAL) {
            _activeSelections[sessionId] += 1;
        }
    }

    function withdrawSelection(uint256 sessionId, uint256 selectionId, bytes32 reasonHash) external returns (uint256 statementId) {
        _session(sessionId);
        Statement storage sel = _statementIn(sessionId, selectionId, Kind.SELECTION);
        if (sel.filer != msg.sender) revert AC_NotSelector();
        if (sel.code != CoevolutionCodes.SELECTION_SELECTED && sel.code != CoevolutionCodes.SELECTION_CONDITIONAL) revert AC_InvalidCode();
        // a selection can be withdrawn once
        uint256[] storage list = _selections[sel.candidateId];
        for (uint256 i = 0; i < list.length; i++) {
            Statement storage w = _statements[list[i]];
            if (w.code == CoevolutionCodes.SELECTION_WITHDRAWN && w.targetStatementId == selectionId) revert AC_AlreadyClosed();
        }
        statementId = _file(sessionId, Kind.SELECTION, CoevolutionCodes.SELECTION_WITHDRAWN, address(0), sel.candidateId, selectionId, reasonHash, bytes32(0), bytes32(0), sel.purpose);
        _selections[sel.candidateId].push(statementId);
        _selectionsFor[sessionId][sel.purpose].push(statementId);
        _activeSelections[sessionId] -= 1;
    }

    function reportOutcome(uint256 sessionId, uint256 candidateId, uint256 selectionId, uint8 result, bytes32 resultHash, bytes32 evidenceHash)
        external
        returns (uint256 statementId)
    {
        _session(sessionId);
        _candidateIn(sessionId, candidateId);
        if (result == 0 || result > CoevolutionCodes.OUTCOME_INCONCLUSIVE) revert AC_InvalidCode();
        if (selectionId != 0) {
            Statement storage sel = _statementIn(sessionId, selectionId, Kind.SELECTION);
            if (sel.candidateId != candidateId) revert AC_WrongSession();
        }
        statementId = _file(sessionId, Kind.OUTCOME, result, address(0), candidateId, selectionId, resultHash, evidenceHash, bytes32(0), bytes32(0));
    }

    function relay(uint256 sessionId, uint256 statementId, uint256 candidateId, address recipient, bytes32 noteHash)
        external
        returns (uint256 relayId)
    {
        _session(sessionId);
        if ((_roles[sessionId][msg.sender] & (CoevolutionRoles.HOST | CoevolutionRoles.RELAY)) == 0) revert AC_NotAuthorised(CoevolutionRoles.RELAY);
        if (statementId == 0 && candidateId == 0) revert AC_InvalidCode();
        if (statementId != 0 && _statements[statementId].sessionId != sessionId) revert AC_WrongSession();
        if (candidateId != 0) _candidateIn(sessionId, candidateId);
        relayId = _file(sessionId, Kind.RELAY, 0, recipient, candidateId, statementId, bytes32(0), bytes32(0), noteHash, bytes32(0));
    }

    function closeIntake(uint256 sessionId, uint256 candidateId) external {
        SessionInfo storage s = _session(sessionId);
        if ((_roles[sessionId][msg.sender] & (CoevolutionRoles.HOST | CoevolutionRoles.INTAKE)) == 0) revert AC_NotAuthorised(CoevolutionRoles.INTAKE);
        _candidateIn(sessionId, candidateId);
        if (!_intakeOpen(s, candidateId)) revert AC_IntakeClosed();
        _intakeClosedAt[candidateId] = clock();
        emit IntakeClosed(sessionId, candidateId, clock());
    }

    function postIntakeDigest(uint256 sessionId, uint256 candidateId, uint32 count, bytes32 root) external returns (uint256 statementId) {
        SessionInfo storage s = _session(sessionId);
        _requireRole(sessionId, CoevolutionRoles.INTAKE);
        _candidateIn(sessionId, candidateId);
        if (s.config.intakeMode != IntakeMode.DIGEST) revert AC_InvalidConfig();
        if (_intakeOpen(s, candidateId)) revert AC_IntakeOpen();
        statementId = _file(sessionId, Kind.INTAKE, CoevolutionCodes.INTAKE_DIGEST, address(0), candidateId, 0, root, bytes32(0), bytes32(uint256(count)), bytes32(0));
        _intakeDigest[candidateId] = statementId;
    }

    function declareProvenance(uint256 sessionId, address participant, uint8 mode, bytes32 provenanceHash) external {
        _session(sessionId);
        if (mode == 0 || mode > CoevolutionCodes.PROVENANCE_UNKNOWN) revert AC_InvalidCode();
        if (mode == CoevolutionCodes.PROVENANCE_SELF && participant != msg.sender) revert AC_NotAuthor();
        _provenance[sessionId][participant][msg.sender] = Provenance(mode, provenanceHash);
        emit ProvenanceDeclared(sessionId, participant, msg.sender, mode, provenanceHash);
    }

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    function sessionOf(uint256 sessionId) external view returns (SessionInfo memory) {
        return _session(sessionId);
    }

    function rolesOf(uint256 sessionId, address account) external view returns (uint32) {
        return _roles[sessionId][account];
    }

    function objectiveAt(uint256 sessionId, uint32 version) external view returns (bytes32) {
        return _objectives[sessionId][version];
    }

    function candidateOf(uint256 candidateId) external view returns (Candidate memory) {
        if (candidateId == 0 || candidateId > candidateCount) revert AC_UnknownCandidate();
        return _candidates[candidateId];
    }

    function parentsOf(uint256 candidateId) external view returns (Parent[] memory) {
        return _parents[candidateId];
    }

    function influencesOf(uint256 candidateId) external view returns (uint256[] memory) {
        return _influences[candidateId];
    }

    function statementOf(uint256 statementId) external view returns (Statement memory) {
        if (statementId == 0 || statementId > statementCount) revert AC_UnknownStatement();
        return _statements[statementId];
    }

    function objectionsOn(uint256 candidateId) external view returns (uint256[] memory) {
        return _objections[candidateId];
    }

    function latestReviewOf(uint256 candidateId, uint256 feedbackId) external view returns (uint256) {
        return _latestReview[candidateId][feedbackId];
    }

    function objectionStatus(uint256 candidateId, uint256 feedbackId) public view returns (ObjectionStatus) {
        Statement storage f = _statements[feedbackId];
        if (f.kind != Kind.FEEDBACK || f.code != CoevolutionCodes.SEVERITY_MATERIAL) return ObjectionStatus.NOT_APPLICABLE;
        if (f.candidateId != candidateId) {
            (bool desc, bool det) = _isDescendant(f.candidateId, candidateId);
            if (!det) return ObjectionStatus.UNDETERMINED;
            if (!desc) return ObjectionStatus.NOT_APPLICABLE;
        }
        return _statusFromReview(candidateId, feedbackId);
    }

    function isDescendant(uint256 ancestorId, uint256 candidateId) external view returns (bool descendant, bool determinable) {
        return _isDescendant(ancestorId, candidateId);
    }

    function intakeStatus(uint256 candidateId) public view returns (Check) {
        Candidate storage c = _candidates[candidateId];
        if (c.sessionId == 0) return Check.NOT_APPLICABLE;
        SessionInfo storage s = _sessions[c.sessionId];
        if (s.config.intakeMode == IntakeMode.NONE) return Check.UNDETERMINABLE;
        if (_intakeOpen(s, candidateId)) return Check.UNDETERMINABLE;
        if (s.config.intakeMode == IntakeMode.ONCHAIN) return Check.SATISFIED;
        uint256 digestId = _intakeDigest[candidateId];
        if (digestId == 0) return Check.UNDETERMINABLE;
        if (uint256(_statements[digestId].auxHash) != _objections[candidateId].length) return Check.UNDETERMINABLE;
        return Check.SATISFIED;
    }

    /// @notice Are all material objections in the candidate's scope (filed on it or on any
    ///         same-session ancestor) closed by a review on this candidate, and is that
    ///         determination complete?
    function reviewClosureCheck(uint256 candidateId) external view returns (Check result, uint256 openObjections) {
        Candidate storage c = _candidates[candidateId];
        if (c.sessionId == 0) return (Check.NOT_APPLICABLE, 0);
        uint256 sessionId = c.sessionId;

        uint256[] memory nodes = new uint256[](NODE_CAP);
        uint256 count = 0;
        uint256 head = 0;
        nodes[count++] = candidateId;
        bool undetermined = false;

        while (head < count) {
            uint256 node = nodes[head++];
            if (intakeStatus(node) != Check.SATISFIED) undetermined = true;
            uint256[] storage objs = _objections[node];
            for (uint256 i = 0; i < objs.length; i++) {
                ObjectionStatus st = _statusFromReview(candidateId, objs[i]);
                if (st == ObjectionStatus.OPEN) openObjections += 1;
                else if (st == ObjectionStatus.UNDETERMINED) undetermined = true;
            }
            Parent[] storage ps = _parents[node];
            for (uint256 i = 0; i < ps.length; i++) {
                if (ps[i].sessionId != sessionId) continue;
                uint256 pid = ps[i].candidateId;
                bool seen = false;
                for (uint256 j = 0; j < count; j++) {
                    if (nodes[j] == pid) {
                        seen = true;
                        break;
                    }
                }
                if (seen) continue;
                if (count == NODE_CAP) return (Check.UNDETERMINABLE, openObjections);
                nodes[count++] = pid;
            }
        }
        if (openObjections != 0) return (Check.UNSATISFIED, openObjections);
        if (undetermined) return (Check.UNDETERMINABLE, 0);
        return (Check.SATISFIED, 0);
    }

    function selectionsOf(uint256 candidateId) external view returns (uint256[] memory) {
        return _selections[candidateId];
    }

    function selectionsFor(uint256 sessionId, bytes32 purpose) external view returns (uint256[] memory) {
        return _selectionsFor[sessionId][purpose];
    }

    function commitmentOf(uint256 sessionId, address participant) external view returns (bytes32, CommitState) {
        Commitment storage c = _commitments[sessionId][participant];
        return (c.commitment, c.state);
    }

    function provenanceOf(uint256 sessionId, address participant, address declarer) external view returns (uint8, bytes32) {
        Provenance storage p = _provenance[sessionId][participant][declarer];
        return (p.mode, p.provenanceHash);
    }

    // ------------------------------------------------------------------
    // Internals
    // ------------------------------------------------------------------

    function _session(uint256 sessionId) internal view returns (SessionInfo storage s) {
        if (sessionId == 0 || sessionId > sessionCount) revert AC_UnknownSession();
        s = _sessions[sessionId];
    }

    function _openSession(uint256 sessionId) internal view returns (SessionInfo storage s) {
        s = _session(sessionId);
        if (s.state != SessionState.OPEN) revert AC_SessionNotOpen();
    }

    function _requireRole(uint256 sessionId, uint32 role) internal view {
        if ((_roles[sessionId][msg.sender] & role) == 0) revert AC_NotAuthorised(role);
    }

    function _requireProposer(SessionInfo storage s, uint256 sessionId) internal view {
        if (!s.config.openProposals) _requireRole(sessionId, CoevolutionRoles.PROPOSE);
    }

    function _candidateIn(uint256 sessionId, uint256 candidateId) internal view returns (Candidate storage c) {
        if (candidateId == 0 || candidateId > candidateCount) revert AC_UnknownCandidate();
        c = _candidates[candidateId];
        if (c.sessionId != sessionId) revert AC_WrongSession();
    }

    function _statementIn(uint256 sessionId, uint256 statementId, Kind kind) internal view returns (Statement storage st) {
        if (statementId == 0 || statementId > statementCount) revert AC_UnknownStatement();
        st = _statements[statementId];
        if (st.sessionId != sessionId) revert AC_WrongSession();
        if (st.kind != kind) revert AC_WrongKind();
    }

    function _intakeOpen(SessionInfo storage s, uint256 candidateId) internal view returns (bool) {
        if (_intakeClosedAt[candidateId] != 0) return false;
        uint48 window = s.config.intakeWindow;
        if (window == 0) return true;
        return clock() < _candidates[candidateId].submittedAt + window;
    }

    function _statusFromReview(uint256 candidateId, uint256 feedbackId) internal view returns (ObjectionStatus) {
        uint256 rid = _latestReview[candidateId][feedbackId];
        if (rid == 0) return ObjectionStatus.OPEN;
        uint8 verdict = _statements[rid].code;
        if (verdict == CoevolutionCodes.REVIEW_CLOSED) return ObjectionStatus.CLOSED;
        if (verdict == CoevolutionCodes.REVIEW_CARRIED) return ObjectionStatus.CARRIED;
        if (verdict == CoevolutionCodes.REVIEW_UNDETERMINABLE) return ObjectionStatus.UNDETERMINED;
        return ObjectionStatus.OPEN;
    }

    /// @dev A CARRIED review on `candidateId` requires a direct same-session parent on which
    ///      the objection is CLOSED or CARRIED.
    function _parentClosed(uint256 sessionId, uint256 candidateId, uint256 feedbackId) internal view returns (bool) {
        Parent[] storage ps = _parents[candidateId];
        for (uint256 i = 0; i < ps.length; i++) {
            if (ps[i].sessionId != sessionId) continue;
            ObjectionStatus st = _statusFromReview(ps[i].candidateId, feedbackId);
            if (st == ObjectionStatus.CLOSED || st == ObjectionStatus.CARRIED) return true;
        }
        return false;
    }

    /// @dev Breadth-first walk over same-session parents, bounded by NODE_CAP.
    function _isDescendant(uint256 ancestorId, uint256 candidateId) internal view returns (bool descendant, bool determinable) {
        if (ancestorId == candidateId) return (true, true);
        uint256 sessionId = _candidates[candidateId].sessionId;
        if (sessionId == 0 || _candidates[ancestorId].sessionId != sessionId) return (false, true);
        uint256[] memory nodes = new uint256[](NODE_CAP);
        uint256 count = 0;
        uint256 head = 0;
        nodes[count++] = candidateId;
        while (head < count) {
            Parent[] storage ps = _parents[nodes[head++]];
            for (uint256 i = 0; i < ps.length; i++) {
                if (ps[i].sessionId != sessionId) continue;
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
        Kind kind,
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
        Statement storage st = _statements[statementId];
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
        st.filedAt = clock();
        emit StatementFiled(sessionId, statementId, kind, code, msg.sender, candidateId, targetStatementId);
    }
}
