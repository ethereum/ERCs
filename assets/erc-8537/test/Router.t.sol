// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.28;

import {CoevolutionBase} from "./Base.t.sol";
import {AgentCoevolutionRegistry} from "../contracts/AgentCoevolutionRegistry.sol";
import {SessionModule} from "../contracts/modules/SessionModule.sol";
import {CandidateModule} from "../contracts/modules/CandidateModule.sol";
import {StatementModule} from "../contracts/modules/StatementModule.sol";
import {ViewModule} from "../contracts/modules/ViewModule.sol";
import {ICoevolutionErrors} from "../contracts/ICoevolutionErrors.sol";
import {IAgentCoevolution} from "../contracts/IAgentCoevolution.sol";

/// @dev The router: every function of IAgentCoevolution reaches a module, nothing else does,
///      module addresses are fixed at deployment and module storage is never used.
contract RouterTest is CoevolutionBase {
    function selectors() internal pure returns (bytes4[] memory s) {
        s = new bytes4[](39);
        s[0] = IAgentCoevolution.addFact.selector;
        s[1] = IAgentCoevolution.advanceRound.selector;
        s[2] = IAgentCoevolution.candidateOf.selector;
        s[3] = IAgentCoevolution.closeIntake.selector;
        s[4] = IAgentCoevolution.closeSession.selector;
        s[5] = IAgentCoevolution.commitmentOf.selector;
        s[6] = IAgentCoevolution.commitSeed.selector;
        s[7] = IAgentCoevolution.declareProvenance.selector;
        s[8] = IAgentCoevolution.fileFeedback.selector;
        s[9] = IAgentCoevolution.forfeitCommitment.selector;
        s[10] = IAgentCoevolution.grantRoles.selector;
        s[11] = IAgentCoevolution.influencesOf.selector;
        s[12] = IAgentCoevolution.intakeStatus.selector;
        s[13] = IAgentCoevolution.isDescendant.selector;
        s[14] = IAgentCoevolution.latestReviewOf.selector;
        s[15] = IAgentCoevolution.objectionsOn.selector;
        s[16] = IAgentCoevolution.objectionStatus.selector;
        s[17] = IAgentCoevolution.objectiveAt.selector;
        s[18] = IAgentCoevolution.openSession.selector;
        s[19] = IAgentCoevolution.parentsOf.selector;
        s[20] = IAgentCoevolution.postIntakeDigest.selector;
        s[21] = IAgentCoevolution.provenanceOf.selector;
        s[22] = IAgentCoevolution.relay.selector;
        s[23] = IAgentCoevolution.reportOutcome.selector;
        s[24] = IAgentCoevolution.respond.selector;
        s[25] = IAgentCoevolution.revealSeed.selector;
        s[26] = IAgentCoevolution.review.selector;
        s[27] = IAgentCoevolution.reviewClosureCheck.selector;
        s[28] = IAgentCoevolution.revokeRoles.selector;
        s[29] = IAgentCoevolution.rolesOf.selector;
        s[30] = IAgentCoevolution.select.selector;
        s[31] = IAgentCoevolution.selectionsFor.selector;
        s[32] = IAgentCoevolution.selectionsOf.selector;
        s[33] = IAgentCoevolution.sessionOf.selector;
        s[34] = IAgentCoevolution.setObjective.selector;
        s[35] = IAgentCoevolution.statementOf.selector;
        s[36] = IAgentCoevolution.submitCandidate.selector;
        s[37] = IAgentCoevolution.withdrawSelection.selector;
        s[38] = IAgentCoevolution.intakeClosedAt.selector;
    }

    function test_everyInterfaceFunctionIsRouted_andXorIsTheInterfaceId() public view {
        bytes4[] memory s = selectors();
        bytes4 x;
        for (uint256 i = 0; i < s.length; i++) {
            assertTrue(router.moduleOf(s[i]) != address(0));
            x ^= s[i];
        }
        assertEq(x, type(IAgentCoevolution).interfaceId);
    }

    function test_unknownFunctionReverts() public {
        vm.expectRevert(abi.encodeWithSelector(ICoevolutionErrors.AC_UnknownFunction.selector, bytes4(0xdeadbeef)));
        (bool ok,) = address(router).call(abi.encodeWithSelector(bytes4(0xdeadbeef)));
        ok;
        assertEq(router.moduleOf(0xdeadbeef), address(0));
    }

    function test_constructorRequiresModuleCode() public {
        address s = address(new SessionModule());
        address c = address(new CandidateModule());
        address st = address(new StatementModule());
        vm.expectRevert(ICoevolutionErrors.AC_NoModuleCode.selector);
        new AgentCoevolutionRegistry(s, c, st, address(0xBEEF));
    }

    function test_modulesAreImmutableAndStateLivesInTheRegistry() public {
        uint256 sid = openStandardSession();
        // the same module, called directly, sees none of the registry's state
        ViewModule direct = ViewModule(router.viewModule());
        vm.expectRevert(ICoevolutionErrors.AC_UnknownSession.selector);
        direct.sessionOf(sid);
        assertEq(reg.sessionOf(sid).host, host);
        // a second registry over the same modules starts empty
        AgentCoevolutionRegistry other = new AgentCoevolutionRegistry(
            router.sessionModule(), router.candidateModule(), router.statementModule(), router.viewModule()
        );
        vm.expectRevert(ICoevolutionErrors.AC_UnknownSession.selector);
        IAgentCoevolution(address(other)).sessionOf(sid);
    }
}
