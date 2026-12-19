// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.28;

import {IAgentCoevolution, CoevolutionRoles, CoevolutionCodes} from "../IAgentCoevolution.sol";
import {CoevolutionStorage} from "../CoevolutionStorage.sol";

/// @title Agent Coevolution reference registry: view module
/// @notice Read-only queries, including lineage, objection status, intake status and the review closure check.
/// @dev    Reached only through AgentCoevolutionRegistry by delegatecall.
contract ViewModule is CoevolutionStorage {
    function sessionOf(uint256 sessionId) external view returns (IAgentCoevolution.SessionInfo memory) {
        return _session(sessionId);
    }

    function rolesOf(uint256 sessionId, address account) external view returns (uint32) {
        return _roles[sessionId][account];
    }

    function objectiveAt(uint256 sessionId, uint32 version) external view returns (bytes32) {
        return _objectives[sessionId][version];
    }

    function candidateOf(uint256 candidateId) external view returns (IAgentCoevolution.Candidate memory) {
        if (candidateId == 0 || candidateId > candidateCount) revert AC_UnknownCandidate();
        return _candidates[candidateId];
    }

    function parentsOf(uint256 candidateId) external view returns (IAgentCoevolution.Parent[] memory) {
        return _parents[candidateId];
    }

    function influencesOf(uint256 candidateId) external view returns (uint256[] memory) {
        return _influences[candidateId];
    }

    function statementOf(uint256 statementId) external view returns (IAgentCoevolution.Statement memory) {
        if (statementId == 0 || statementId > statementCount) revert AC_UnknownStatement();
        return _statements[statementId];
    }

    function objectionsOn(uint256 candidateId) external view returns (uint256[] memory) {
        return _objections[candidateId];
    }

    function latestReviewOf(uint256 candidateId, uint256 feedbackId) external view returns (uint256) {
        return _latestReview[candidateId][feedbackId];
    }

    function objectionStatus(uint256 candidateId, uint256 feedbackId) external view returns (IAgentCoevolution.ObjectionStatus) {
        IAgentCoevolution.Statement storage f = _statements[feedbackId];
        if (f.kind != IAgentCoevolution.Kind.FEEDBACK || f.code != CoevolutionCodes.SEVERITY_MATERIAL) return IAgentCoevolution.ObjectionStatus.NOT_APPLICABLE;
        // in scope: the objection's candidate, and its descendants in the objection's session
        if (_candidates[candidateId].sessionId != f.sessionId) return IAgentCoevolution.ObjectionStatus.NOT_APPLICABLE;
        if (f.candidateId != candidateId) {
            (bool desc, bool det) = _isDescendant(f.candidateId, candidateId);
            if (!det) return IAgentCoevolution.ObjectionStatus.UNDETERMINED;
            if (!desc) return IAgentCoevolution.ObjectionStatus.NOT_APPLICABLE;
        }
        return _statusFromReview(candidateId, feedbackId);
    }

    function isDescendant(uint256 ancestorId, uint256 candidateId) external view returns (bool descendant, bool determinable) {
        return _isDescendant(ancestorId, candidateId);
    }

    function intakeStatus(uint256 candidateId) external view returns (IAgentCoevolution.Check) {
        return _intakeStatus(candidateId);
    }

    /// @notice When the candidate's intake closed: the explicit close and its INTAKE statement,
    ///         or the end of the intake window (statement 0), or (0, 0) while intake is open.
    function intakeClosedAt(uint256 candidateId) external view returns (uint48 at, uint256 statementId) {
        IAgentCoevolution.Candidate storage c = _candidates[candidateId];
        if (c.sessionId == 0) revert AC_UnknownCandidate();
        if (_intakeClosedAt[candidateId] != 0) return (_intakeClosedAt[candidateId], _intakeClose[candidateId]);
        uint48 window = _sessions[c.sessionId].config.intakeWindow;
        if (window != 0 && _now() >= c.submittedAt + window) return (c.submittedAt + window, 0);
        return (0, 0);
    }

    /// @notice Are all material objections in the candidate's scope (filed on it or on any
    ///         ancestor in its session, whatever path leads there) closed by a review on this
    ///         candidate, and is that determination complete? The walk follows every
    ///         in-registry parent edge; candidates of other sessions are passed through, and
    ///         neither their objections nor their intake count.
    function reviewClosureCheck(uint256 candidateId) external view returns (IAgentCoevolution.Check result, uint256 openObjections) {
        IAgentCoevolution.Candidate storage c = _candidates[candidateId];
        if (c.sessionId == 0) return (IAgentCoevolution.Check.NOT_APPLICABLE, 0);
        uint256 sessionId = c.sessionId;

        uint256[] memory nodes = new uint256[](NODE_CAP);
        uint256 count = 0;
        uint256 head = 0;
        nodes[count++] = candidateId;
        bool undetermined = false;

        while (head < count) {
            uint256 node = nodes[head++];
            if (_candidates[node].sessionId == sessionId) {
                if (_intakeStatus(node) != IAgentCoevolution.Check.SATISFIED) undetermined = true;
                uint256[] storage objs = _objections[node];
                for (uint256 i = 0; i < objs.length; i++) {
                    IAgentCoevolution.ObjectionStatus st = _statusFromReview(candidateId, objs[i]);
                    if (st == IAgentCoevolution.ObjectionStatus.OPEN) openObjections += 1;
                    else if (st == IAgentCoevolution.ObjectionStatus.UNDETERMINED) undetermined = true;
                }
            }
            IAgentCoevolution.Parent[] storage ps = _parents[node];
            for (uint256 i = 0; i < ps.length; i++) {
                if (ps[i].sessionId == 0) continue;
                uint256 pid = ps[i].candidateId;
                bool seen = false;
                for (uint256 j = 0; j < count; j++) {
                    if (nodes[j] == pid) {
                        seen = true;
                        break;
                    }
                }
                if (seen) continue;
                if (count == NODE_CAP) return (IAgentCoevolution.Check.UNDETERMINABLE, openObjections);
                nodes[count++] = pid;
            }
        }
        if (openObjections != 0) return (IAgentCoevolution.Check.UNSATISFIED, openObjections);
        if (undetermined) return (IAgentCoevolution.Check.UNDETERMINABLE, 0);
        return (IAgentCoevolution.Check.SATISFIED, 0);
    }

    function selectionsOf(uint256 candidateId) external view returns (uint256[] memory) {
        return _selections[candidateId];
    }

    function selectionsFor(uint256 sessionId, bytes32 purpose) external view returns (uint256[] memory) {
        return _selectionsFor[sessionId][purpose];
    }

    function commitmentOf(uint256 sessionId, address participant) external view returns (bytes32, IAgentCoevolution.CommitState) {
        Commitment storage c = _commitments[sessionId][participant];
        return (c.commitment, c.state);
    }

    function provenanceOf(uint256 sessionId, address participant, address declarer) external view returns (uint8, bytes32) {
        Provenance storage p = _provenance[sessionId][participant][declarer];
        return (p.mode, p.provenanceHash);
    }
}
