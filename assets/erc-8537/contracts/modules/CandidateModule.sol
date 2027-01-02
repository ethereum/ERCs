// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.28;

import {IAgentCoevolution, CoevolutionRoles, CoevolutionCodes} from "../IAgentCoevolution.sol";
import {CoevolutionStorage} from "../CoevolutionStorage.sol";

/// @title Agent Coevolution reference registry: candidate module
/// @notice Candidate submission with derivation and parent validation.
/// @dev    Reached only through AgentCoevolutionRegistry by delegatecall.
contract CandidateModule is CoevolutionStorage {
    function submitCandidate(
        uint256 sessionId,
        bytes32 contentHash,
        bytes32 noteHash,
        IAgentCoevolution.Derivation derivation,
        IAgentCoevolution.Parent[] calldata parents,
        uint256[] calldata influences
    ) external returns (uint256 candidateId) {
        IAgentCoevolution.SessionInfo storage s = _openSession(sessionId);
        _requireProposer(s, sessionId);
        if (s.config.blindFirstRound && s.round == 0) revert AC_BlindRoundActive();
        if (contentHash == bytes32(0)) revert AC_InvalidConfig();

        uint32 generation = _validateParents(sessionId, derivation, parents);
        candidateId = _newCandidate(s, sessionId, contentHash, noteHash, derivation, generation);

        IAgentCoevolution.Parent[] storage stored = _parents[candidateId];
        for (uint256 i = 0; i < parents.length; i++) {
            IAgentCoevolution.Parent memory p = parents[i];
            if (p.sessionId != 0) p.contentHash = _candidates[p.candidateId].contentHash;
            stored.push(p);
        }
        for (uint256 i = 0; i < influences.length; i++) {
            if (influences[i] == 0 || influences[i] > statementCount) revert AC_InvalidInfluence(i);
            _influences[candidateId].push(influences[i]);
        }
    }

    function _validateParents(uint256 sessionId, IAgentCoevolution.Derivation derivation, IAgentCoevolution.Parent[] calldata parents)
        internal
        view
        returns (uint32 generation)
    {
        uint256 n = parents.length;
        if (derivation == IAgentCoevolution.Derivation.SEED) {
            if (n != 0) revert AC_InvalidDerivation();
            return 0;
        }
        if (derivation == IAgentCoevolution.Derivation.REVISION && n != 1) revert AC_InvalidDerivation();
        if (derivation == IAgentCoevolution.Derivation.RECOMBINATION && n < 2) revert AC_InvalidDerivation();
        if (derivation == IAgentCoevolution.Derivation.IMPORT && n == 0) revert AC_InvalidDerivation();

        uint32 maxGen = 0;
        for (uint256 i = 0; i < n; i++) {
            IAgentCoevolution.Parent calldata p = parents[i];
            // Parents must be distinct: an in-registry candidate is identified by its id, external
            // material by its content hash. The later duplicate is the offending parent.
            for (uint256 j = 0; j < i; j++) {
                IAgentCoevolution.Parent calldata q = parents[j];
                if ((p.sessionId == 0) != (q.sessionId == 0)) continue;
                if (p.sessionId == 0 ? p.contentHash == q.contentHash : p.candidateId == q.candidateId) revert AC_InvalidParent(i);
            }
            if (p.sessionId == 0) {
                // external material
                if (p.candidateId != 0 || p.contentHash == bytes32(0)) revert AC_InvalidParent(i);
                if (derivation == IAgentCoevolution.Derivation.REVISION) revert AC_InvalidParent(i);
                continue;
            }
            if (p.candidateId == 0 || p.candidateId > candidateCount) revert AC_InvalidParent(i);
            IAgentCoevolution.Candidate storage pc = _candidates[p.candidateId];
            if (pc.sessionId != p.sessionId) revert AC_InvalidParent(i);
            if (p.contentHash != bytes32(0) && p.contentHash != pc.contentHash) revert AC_InvalidParent(i);
            if (derivation == IAgentCoevolution.Derivation.REVISION && p.sessionId != sessionId) revert AC_InvalidParent(i);
            if (derivation == IAgentCoevolution.Derivation.IMPORT && p.sessionId == sessionId) revert AC_InvalidParent(i);
            if (pc.generation > maxGen) maxGen = pc.generation;
        }
        return maxGen + 1;
    }
}
