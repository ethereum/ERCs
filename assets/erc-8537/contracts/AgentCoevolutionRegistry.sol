// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.28;

import {IAgentCoevolution} from "./IAgentCoevolution.sol";
import {ICoevolutionErrors} from "./ICoevolutionErrors.sol";
import {IERC165} from "./interfaces/IERC165.sol";

/// @title Agent Coevolution reference registry
/// @notice Reference implementation of IAgentCoevolution. One registry hosts many sessions.
///         Identifiers of sessions, candidates and statements are global to the registry so
///         that candidates can reference parents in other sessions.
/// @dev    The registry is a small router over four modules that share one storage layout
///         (CoevolutionStorage) and run by delegatecall, so that every deployable unit fits
///         under per-transaction gas caps on networks that price state creation highly.
///         The registry holds no funds, has no owner, cannot be upgraded (module addresses
///         are immutable), executes no effects and contains no selection logic.
contract AgentCoevolutionRegistry is IERC165, ICoevolutionErrors {
    address public immutable sessionModule;
    address public immutable candidateModule;
    address public immutable statementModule;
    address public immutable viewModule;

    constructor(address sessionModule_, address candidateModule_, address statementModule_, address viewModule_) {
        if (sessionModule_.code.length == 0 || candidateModule_.code.length == 0 || statementModule_.code.length == 0
            || viewModule_.code.length == 0) revert AC_NoModuleCode();
        sessionModule = sessionModule_;
        candidateModule = candidateModule_;
        statementModule = statementModule_;
        viewModule = viewModule_;
    }

    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == type(IERC165).interfaceId || interfaceId == type(IAgentCoevolution).interfaceId;
    }

    /// @notice Module that serves a function selector of IAgentCoevolution, or zero.
    function moduleOf(bytes4 s) public view returns (address) {
        if (
            s == IAgentCoevolution.openSession.selector ||
            s == IAgentCoevolution.grantRoles.selector ||
            s == IAgentCoevolution.revokeRoles.selector ||
            s == IAgentCoevolution.setObjective.selector ||
            s == IAgentCoevolution.addFact.selector ||
            s == IAgentCoevolution.advanceRound.selector ||
            s == IAgentCoevolution.closeSession.selector ||
            s == IAgentCoevolution.commitSeed.selector ||
            s == IAgentCoevolution.revealSeed.selector ||
            s == IAgentCoevolution.forfeitCommitment.selector
        ) return sessionModule;
        if (s == IAgentCoevolution.submitCandidate.selector) return candidateModule;
        if (
            s == IAgentCoevolution.fileFeedback.selector ||
            s == IAgentCoevolution.respond.selector ||
            s == IAgentCoevolution.review.selector ||
            s == IAgentCoevolution.select.selector ||
            s == IAgentCoevolution.withdrawSelection.selector ||
            s == IAgentCoevolution.reportOutcome.selector ||
            s == IAgentCoevolution.relay.selector ||
            s == IAgentCoevolution.closeIntake.selector ||
            s == IAgentCoevolution.postIntakeDigest.selector ||
            s == IAgentCoevolution.declareProvenance.selector
        ) return statementModule;
        if (
            s == IAgentCoevolution.sessionOf.selector ||
            s == IAgentCoevolution.rolesOf.selector ||
            s == IAgentCoevolution.objectiveAt.selector ||
            s == IAgentCoevolution.candidateOf.selector ||
            s == IAgentCoevolution.parentsOf.selector ||
            s == IAgentCoevolution.influencesOf.selector ||
            s == IAgentCoevolution.statementOf.selector ||
            s == IAgentCoevolution.objectionsOn.selector ||
            s == IAgentCoevolution.latestReviewOf.selector ||
            s == IAgentCoevolution.objectionStatus.selector ||
            s == IAgentCoevolution.isDescendant.selector ||
            s == IAgentCoevolution.intakeStatus.selector ||
            s == IAgentCoevolution.intakeClosedAt.selector ||
            s == IAgentCoevolution.reviewClosureCheck.selector ||
            s == IAgentCoevolution.selectionsOf.selector ||
            s == IAgentCoevolution.selectionsFor.selector ||
            s == IAgentCoevolution.commitmentOf.selector ||
            s == IAgentCoevolution.provenanceOf.selector
        ) return viewModule;
        return address(0);
    }

    fallback() external {
        address module = moduleOf(msg.sig);
        if (module == address(0)) revert AC_UnknownFunction(msg.sig);
        assembly ("memory-safe") {
            calldatacopy(0, 0, calldatasize())
            let ok := delegatecall(gas(), module, 0, calldatasize(), 0, 0)
            returndatacopy(0, 0, returndatasize())
            if iszero(ok) { revert(0, returndatasize()) }
            return(0, returndatasize())
        }
    }
}
