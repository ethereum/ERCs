// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.28;

import {IAgentCoevolution, CoevolutionRoles, CoevolutionCodes} from "../IAgentCoevolution.sol";
import {CoevolutionStorage} from "../CoevolutionStorage.sol";

/// @title Agent Coevolution reference registry: statement module
/// @notice Feedback, responses, reviews, selections, outcomes, relays, intake and provenance declarations.
/// @dev    Reached only through AgentCoevolutionRegistry by delegatecall.
contract StatementModule is CoevolutionStorage {
    function fileFeedback(uint256 sessionId, uint256 candidateId, uint8 severity, bytes32 claimHash, bytes32 evidenceHash)
        external
        returns (uint256 statementId)
    {
        IAgentCoevolution.SessionInfo storage s = _session(sessionId);
        _candidateIn(sessionId, candidateId);
        if (!s.config.openFeedback && _roles[sessionId][msg.sender] == 0) revert AC_NotAuthorised(0);
        if (severity == 0 || severity > CoevolutionCodes.SEVERITY_SUGGESTION) revert AC_InvalidCode();
        if (severity == CoevolutionCodes.SEVERITY_MATERIAL) {
            if (!_intakeOpen(s, candidateId)) revert AC_IntakeClosed();
        }
        statementId = _file(sessionId, IAgentCoevolution.Kind.FEEDBACK, severity, address(0), candidateId, 0, claimHash, evidenceHash, bytes32(0), bytes32(0));
        if (severity == CoevolutionCodes.SEVERITY_MATERIAL) _objections[candidateId].push(statementId);
    }

    function respond(uint256 sessionId, uint256 feedbackId, uint8 disposition, bytes32 claimHash, bytes32 evidenceHash)
        external
        returns (uint256 statementId)
    {
        _session(sessionId);
        IAgentCoevolution.Statement storage f = _statementIn(sessionId, feedbackId, IAgentCoevolution.Kind.FEEDBACK);
        if (_candidates[f.candidateId].author != msg.sender) revert AC_NotAuthor();
        if (disposition == 0 || disposition > CoevolutionCodes.RESPONSE_DEFERRED) revert AC_InvalidCode();
        statementId = _file(sessionId, IAgentCoevolution.Kind.RESPONSE, disposition, address(0), f.candidateId, feedbackId, claimHash, evidenceHash, bytes32(0), bytes32(0));
    }

    function review(uint256 sessionId, uint256 candidateId, uint256 feedbackId, uint8 verdict, bytes32 claimHash, bytes32 evidenceHash)
        external
        returns (uint256 statementId)
    {
        IAgentCoevolution.SessionInfo storage s = _session(sessionId);
        _requireRole(sessionId, CoevolutionRoles.REVIEW);
        _candidateIn(sessionId, candidateId);
        IAgentCoevolution.Statement storage f = _statementIn(sessionId, feedbackId, IAgentCoevolution.Kind.FEEDBACK);
        if (verdict == 0 || verdict > CoevolutionCodes.REVIEW_CARRIED) revert AC_InvalidCode();
        if (candidateId != f.candidateId) {
            (bool desc, bool det) = _isDescendant(f.candidateId, candidateId);
            if (!desc || !det) revert AC_NotInScope();
        }
        if (verdict == CoevolutionCodes.REVIEW_CARRIED) {
            if (s.config.carryMode != IAgentCoevolution.CarryMode.EXPLICIT || candidateId == f.candidateId) revert AC_CarryNotAllowed();
            if (!_parentClosed(sessionId, candidateId, feedbackId)) revert AC_CarryNotAllowed();
        }
        statementId = _file(sessionId, IAgentCoevolution.Kind.REVIEW, verdict, address(0), candidateId, feedbackId, claimHash, evidenceHash, bytes32(0), bytes32(0));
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
        IAgentCoevolution.SessionInfo storage s = _session(sessionId);
        _requireRole(sessionId, CoevolutionRoles.SELECT);
        IAgentCoevolution.Candidate storage c = _candidateIn(sessionId, candidateId);
        if (!s.config.authorMaySelect && c.author == msg.sender) revert AC_AuthorMayNotSelect();
        if (status == 0 || status >= CoevolutionCodes.SELECTION_WITHDRAWN) revert AC_InvalidCode();
        if (status == CoevolutionCodes.SELECTION_CONDITIONAL && conditionsHash == bytes32(0)) revert AC_ConditionsRequired();
        statementId = _file(sessionId, IAgentCoevolution.Kind.SELECTION, status, address(0), candidateId, 0, criteriaHash, evidenceHash, conditionsHash, purpose);
        _selections[candidateId].push(statementId);
        _selectionsFor[sessionId][purpose].push(statementId);
        if (status == CoevolutionCodes.SELECTION_SELECTED || status == CoevolutionCodes.SELECTION_CONDITIONAL) {
            _activeSelections[sessionId] += 1;
        }
    }

    function withdrawSelection(uint256 sessionId, uint256 selectionId, bytes32 reasonHash) external returns (uint256 statementId) {
        _session(sessionId);
        IAgentCoevolution.Statement storage sel = _statementIn(sessionId, selectionId, IAgentCoevolution.Kind.SELECTION);
        if (sel.filer != msg.sender) revert AC_NotSelector();
        if (sel.code != CoevolutionCodes.SELECTION_SELECTED && sel.code != CoevolutionCodes.SELECTION_CONDITIONAL) revert AC_InvalidCode();
        // a selection can be withdrawn once
        uint256[] storage list = _selections[sel.candidateId];
        for (uint256 i = 0; i < list.length; i++) {
            IAgentCoevolution.Statement storage w = _statements[list[i]];
            if (w.code == CoevolutionCodes.SELECTION_WITHDRAWN && w.targetStatementId == selectionId) revert AC_AlreadyClosed();
        }
        statementId = _file(sessionId, IAgentCoevolution.Kind.SELECTION, CoevolutionCodes.SELECTION_WITHDRAWN, address(0), sel.candidateId, selectionId, reasonHash, bytes32(0), bytes32(0), sel.purpose);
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
            IAgentCoevolution.Statement storage sel = _statementIn(sessionId, selectionId, IAgentCoevolution.Kind.SELECTION);
            if (sel.candidateId != candidateId) revert AC_WrongSession();
        }
        statementId = _file(sessionId, IAgentCoevolution.Kind.OUTCOME, result, address(0), candidateId, selectionId, resultHash, evidenceHash, bytes32(0), bytes32(0));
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
        relayId = _file(sessionId, IAgentCoevolution.Kind.RELAY, 0, recipient, candidateId, statementId, bytes32(0), bytes32(0), noteHash, bytes32(0));
    }

    function closeIntake(uint256 sessionId, uint256 candidateId) external returns (uint256 statementId) {
        IAgentCoevolution.SessionInfo storage s = _session(sessionId);
        if ((_roles[sessionId][msg.sender] & (CoevolutionRoles.HOST | CoevolutionRoles.INTAKE)) == 0) revert AC_NotAuthorised(CoevolutionRoles.INTAKE);
        IAgentCoevolution.Candidate storage c = _candidateIn(sessionId, candidateId);
        if (!_intakeOpen(s, candidateId)) revert AC_IntakeClosed();
        uint48 earliest = c.submittedAt + s.config.minIntake;
        if (_now() < earliest) revert AC_IntakeTooEarly(earliest);
        _intakeClosedAt[candidateId] = _now();
        statementId = _file(sessionId, IAgentCoevolution.Kind.INTAKE, CoevolutionCodes.INTAKE_CLOSE, address(0), candidateId, 0, bytes32(0), bytes32(0), bytes32(0), bytes32(0));
        _intakeClose[candidateId] = statementId;
        emit IAgentCoevolution.IntakeClosed(sessionId, candidateId, msg.sender, _now(), statementId);
    }

    function postIntakeDigest(uint256 sessionId, uint256 candidateId, uint32 count, bytes32 root) external returns (uint256 statementId) {
        IAgentCoevolution.SessionInfo storage s = _session(sessionId);
        _requireRole(sessionId, CoevolutionRoles.INTAKE);
        _candidateIn(sessionId, candidateId);
        if (s.config.intakeMode != IAgentCoevolution.IntakeMode.DIGEST) revert AC_InvalidConfig();
        if (_intakeOpen(s, candidateId)) revert AC_IntakeOpen();
        statementId = _file(sessionId, IAgentCoevolution.Kind.INTAKE, CoevolutionCodes.INTAKE_DIGEST, address(0), candidateId, 0, root, bytes32(0), bytes32(uint256(count)), bytes32(0));
        _intakeDigest[candidateId] = statementId;
    }

    function declareProvenance(uint256 sessionId, address participant, uint8 mode, bytes32 provenanceHash) external {
        _session(sessionId);
        if (mode == 0 || mode > CoevolutionCodes.PROVENANCE_UNKNOWN) revert AC_InvalidCode();
        if (mode == CoevolutionCodes.PROVENANCE_SELF && participant != msg.sender) revert AC_NotAuthor();
        _provenance[sessionId][participant][msg.sender] = Provenance(mode, provenanceHash);
        emit IAgentCoevolution.ProvenanceDeclared(sessionId, participant, msg.sender, mode, provenanceHash);
    }
}
