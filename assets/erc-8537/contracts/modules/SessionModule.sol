// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.28;

import {IAgentCoevolution, CoevolutionRoles, CoevolutionCodes} from "../IAgentCoevolution.sol";
import {CoevolutionStorage} from "../CoevolutionStorage.sol";

/// @title Agent Coevolution reference registry: session module
/// @notice Sessions, roles, objective versions, facts, rounds, closure and the blind first round profile.
/// @dev    Reached only through AgentCoevolutionRegistry by delegatecall.
contract SessionModule is CoevolutionStorage {
    function openSession(IAgentCoevolution.SessionConfig calldata config) external returns (uint256 sessionId) {
        if (config.objectiveHash == bytes32(0)) revert AC_InvalidConfig();
        if (config.intakeWindow != 0 && config.minIntake > config.intakeWindow) revert AC_InvalidConfig();
        if (config.blindFirstRound) {
            if (config.commitDeadline <= _now() || config.revealDeadline <= config.commitDeadline) revert AC_InvalidConfig();
        }
        sessionId = ++sessionCount;
        IAgentCoevolution.SessionInfo storage s = _sessions[sessionId];
        s.config = config;
        s.state = IAgentCoevolution.SessionState.OPEN;
        s.host = msg.sender;
        s.round = 0;
        s.objectiveVersion = 1;
        s.openedAt = _now();
        _objectives[sessionId][1] = config.objectiveHash;
        _roles[sessionId][msg.sender] = CoevolutionRoles.ALL;
        emit IAgentCoevolution.SessionOpened(sessionId, msg.sender, config.charterHash, config.objectiveHash);
        emit IAgentCoevolution.RolesChanged(sessionId, msg.sender, CoevolutionRoles.ALL);
        emit IAgentCoevolution.ObjectiveChanged(sessionId, 1, config.objectiveHash);
    }

    function grantRoles(uint256 sessionId, address account, uint32 roles) external {
        _requireRole(sessionId, CoevolutionRoles.HOST);
        uint32 next = _roles[sessionId][account] | roles;
        _roles[sessionId][account] = next;
        emit IAgentCoevolution.RolesChanged(sessionId, account, next);
    }

    function revokeRoles(uint256 sessionId, address account, uint32 roles) external {
        _requireRole(sessionId, CoevolutionRoles.HOST);
        uint32 next = _roles[sessionId][account] & ~roles;
        _roles[sessionId][account] = next;
        emit IAgentCoevolution.RolesChanged(sessionId, account, next);
    }

    function setObjective(uint256 sessionId, bytes32 objectiveHash, bytes32 noteHash)
        external
        returns (uint256 statementId, uint32 version)
    {
        IAgentCoevolution.SessionInfo storage s = _openSession(sessionId);
        _requireRole(sessionId, CoevolutionRoles.OBJECTIVE);
        if (objectiveHash == bytes32(0)) revert AC_InvalidConfig();
        version = ++s.objectiveVersion;
        _objectives[sessionId][version] = objectiveHash;
        statementId = _file(sessionId, IAgentCoevolution.Kind.OBJECTIVE, 0, address(0), 0, 0, objectiveHash, bytes32(0), noteHash, bytes32(0));
        emit IAgentCoevolution.ObjectiveChanged(sessionId, version, objectiveHash);
    }

    function addFact(uint256 sessionId, bytes32 factHash, bytes32 evidenceHash) external returns (uint256 statementId) {
        IAgentCoevolution.SessionInfo storage s = _session(sessionId);
        if (!s.config.openFeedback && _roles[sessionId][msg.sender] == 0) revert AC_NotAuthorised(0);
        statementId = _file(sessionId, IAgentCoevolution.Kind.FACT, 0, address(0), 0, 0, factHash, evidenceHash, bytes32(0), bytes32(0));
    }

    function advanceRound(uint256 sessionId) external {
        IAgentCoevolution.SessionInfo storage s = _openSession(sessionId);
        _requireRole(sessionId, CoevolutionRoles.HOST);
        if (s.config.blindFirstRound && s.round == 0) {
            if (_now() < s.config.commitDeadline || _unrevealed[sessionId] != 0) revert AC_RevealsPending();
        }
        if (s.config.maxRounds != 0 && s.round + 1 >= s.config.maxRounds) revert AC_RoundLimit();
        s.round += 1;
        emit IAgentCoevolution.RoundAdvanced(sessionId, s.round);
    }

    function closeSession(uint256 sessionId, IAgentCoevolution.SessionState state, bytes32 summaryHash) external returns (uint256 statementId) {
        IAgentCoevolution.SessionInfo storage s = _openSession(sessionId);
        _requireRole(sessionId, CoevolutionRoles.HOST);
        if (state == IAgentCoevolution.SessionState.OPEN) revert AC_InvalidCode();
        if (state == IAgentCoevolution.SessionState.CONVERGED && _activeSelections[sessionId] == 0) revert AC_NothingSelected();
        s.state = state;
        s.closedAt = _now();
        statementId = _file(sessionId, IAgentCoevolution.Kind.CLOSURE, uint8(state), address(0), 0, 0, summaryHash, bytes32(0), bytes32(0), bytes32(0));
        emit IAgentCoevolution.SessionClosed(sessionId, state, summaryHash);
    }

    function commitSeed(uint256 sessionId, bytes32 commitment) external {
        IAgentCoevolution.SessionInfo storage s = _openSession(sessionId);
        if (!s.config.blindFirstRound || s.round != 0) revert AC_BlindRoundActive();
        _requireProposer(s, sessionId);
        if (_now() >= s.config.commitDeadline) revert AC_CommitWindowClosed();
        Commitment storage c = _commitments[sessionId][msg.sender];
        if (c.state != IAgentCoevolution.CommitState.NONE) revert AC_AlreadyCommitted();
        if (commitment == bytes32(0)) revert AC_InvalidConfig();
        c.commitment = commitment;
        c.state = IAgentCoevolution.CommitState.COMMITTED;
        _unrevealed[sessionId] += 1;
        emit IAgentCoevolution.SeedCommitted(sessionId, msg.sender, commitment);
    }

    function revealSeed(uint256 sessionId, bytes32 contentHash, bytes32 salt, bytes32 noteHash)
        external
        returns (uint256 candidateId)
    {
        IAgentCoevolution.SessionInfo storage s = _openSession(sessionId);
        if (!s.config.blindFirstRound || s.round != 0) revert AC_BlindRoundActive();
        if (_now() < s.config.commitDeadline) revert AC_CommitWindowClosed();
        if (_now() >= s.config.revealDeadline) revert AC_RevealWindowClosed();
        Commitment storage c = _commitments[sessionId][msg.sender];
        if (c.state != IAgentCoevolution.CommitState.COMMITTED) revert AC_NothingToReveal();
        if (keccak256(abi.encode(sessionId, msg.sender, contentHash, salt)) != c.commitment) revert AC_CommitmentMismatch();
        c.state = IAgentCoevolution.CommitState.REVEALED;
        _unrevealed[sessionId] -= 1;
        candidateId = _newCandidate(s, sessionId, contentHash, noteHash, IAgentCoevolution.Derivation.SEED, 0);
    }

    function forfeitCommitment(uint256 sessionId, address participant) external {
        IAgentCoevolution.SessionInfo storage s = _session(sessionId);
        if (_now() < s.config.revealDeadline) revert AC_RevealWindowClosed();
        Commitment storage c = _commitments[sessionId][participant];
        if (c.state != IAgentCoevolution.CommitState.COMMITTED) revert AC_NothingToReveal();
        c.state = IAgentCoevolution.CommitState.FORFEITED;
        _unrevealed[sessionId] -= 1;
        emit IAgentCoevolution.CommitmentForfeited(sessionId, participant);
    }
}
