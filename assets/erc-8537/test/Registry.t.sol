// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.28;

import {CoevolutionBase} from "./Base.t.sol";
import {ICoevolutionErrors} from "../contracts/ICoevolutionErrors.sol";
import {IAgentCoevolution, CoevolutionRoles, CoevolutionCodes} from "../contracts/IAgentCoevolution.sol";
import {IERC165} from "../contracts/interfaces/IERC165.sol";

contract RegistryTest is CoevolutionBase {
    // ---------------- introspection ----------------

    function test_interfaceIdMatchesVectors() public pure {
        // assets/erc-8537/vectors/vectors.json: interfaceIds.IAgentCoevolution
        assertEq(type(IAgentCoevolution).interfaceId, bytes4(0x60892142));
        assertEq(type(IERC165).interfaceId, bytes4(0x01ffc9a7));
    }

    function test_commitmentVector() public pure {
        // assets/erc-8537/vectors/vectors.json: commitments[0]
        bytes32 c = keccak256(abi.encode(uint256(1), address(0x00000000000000000000000000000000000000A1), keccak256("A0 blind draft"), keccak256("saltA")));
        assertEq(c, 0x6143d5bbd499dd6c610c8c9821bb93c8afc10faa021dab6a7ae9cc750dae3e17);
    }

    function test_supportsInterface() public view {
        assertTrue(reg.supportsInterface(type(IERC165).interfaceId));
        assertTrue(reg.supportsInterface(type(IAgentCoevolution).interfaceId));
        assertFalse(reg.supportsInterface(0xffffffff));
    }

    // ---------------- sessions and roles ----------------

    function test_openSession_setsHostRolesAndObjectiveV1() public {
        uint256 sid = openStandardSession();
        IAgentCoevolution.SessionInfo memory s = reg.sessionOf(sid);
        assertEq(s.host, host);
        assertEq(uint8(s.state), uint8(IAgentCoevolution.SessionState.OPEN));
        assertEq(s.round, 0);
        assertEq(s.objectiveVersion, 1);
        assertEq(reg.rolesOf(sid, host), CoevolutionRoles.ALL);
        assertEq(reg.objectiveAt(sid, 1), defaultConfig().objectiveHash);
        assertEq(reg.rolesOf(sid, agentA), CoevolutionRoles.PROPOSE);
    }

    function test_openSession_rejectsEmptyObjective() public {
        IAgentCoevolution.SessionConfig memory c = defaultConfig();
        c.objectiveHash = bytes32(0);
        vm.expectRevert(ICoevolutionErrors.AC_InvalidConfig.selector);
        reg.openSession(c);
    }

    function test_grantRoles_onlyHost() public {
        uint256 sid = openStandardSession();
        vm.prank(agentA);
        vm.expectRevert(abi.encodeWithSelector(ICoevolutionErrors.AC_NotAuthorised.selector, CoevolutionRoles.HOST));
        reg.grantRoles(sid, agentA, CoevolutionRoles.SELECT);

        vm.prank(host);
        reg.revokeRoles(sid, agentA, CoevolutionRoles.PROPOSE);
        assertEq(reg.rolesOf(sid, agentA), 0);
        vm.prank(agentA);
        vm.expectRevert(abi.encodeWithSelector(ICoevolutionErrors.AC_NotAuthorised.selector, CoevolutionRoles.PROPOSE));
        reg.submitCandidate(sid, keccak256("x"), bytes32(0), IAgentCoevolution.Derivation.SEED, noParents, noInfluences);
    }

    function test_hostDelegation_grantsHostBitToAgent() public {
        uint256 sid = openStandardSession();
        vm.prank(host);
        reg.grantRoles(sid, agentA, CoevolutionRoles.HOST);
        vm.prank(agentA);
        reg.advanceRound(sid); // delegated host action
        assertEq(reg.sessionOf(sid).round, 1);
    }

    function test_objectiveChange_versionsAndFactsDoNot() public {
        uint256 sid = openStandardSession();
        vm.prank(host);
        uint256 factId = reg.addFact(sid, keccak256("fact: new machine logs arrived"), keccak256("evidence"));
        assertEq(reg.sessionOf(sid).objectiveVersion, 1);
        assertEq(uint8(reg.statementOf(factId).kind), uint8(IAgentCoevolution.Kind.FACT));

        vm.prank(host);
        (uint256 stId, uint32 v) = reg.setObjective(sid, keccak256("objective v2: a stranger operator must finish unaided"), keccak256("why"));
        assertEq(v, 2);
        assertEq(reg.sessionOf(sid).objectiveVersion, 2);
        IAgentCoevolution.Statement memory st = reg.statementOf(stId);
        assertEq(uint8(st.kind), uint8(IAgentCoevolution.Kind.OBJECTIVE));
        assertEq(st.objectiveVersion, 2);
        assertEq(reg.objectiveAt(sid, 1), defaultConfig().objectiveHash);
        assertEq(reg.objectiveAt(sid, 2), keccak256("objective v2: a stranger operator must finish unaided"));

        // only OBJECTIVE role may change the objective; agentA cannot
        vm.prank(agentA);
        vm.expectRevert(abi.encodeWithSelector(ICoevolutionErrors.AC_NotAuthorised.selector, CoevolutionRoles.OBJECTIVE));
        reg.setObjective(sid, keccak256("v3"), bytes32(0));
    }

    function test_factRequiresRoleUnlessOpenFeedback() public {
        uint256 sid = openStandardSession();
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(ICoevolutionErrors.AC_NotAuthorised.selector, uint32(0)));
        reg.addFact(sid, keccak256("f"), bytes32(0));

        IAgentCoevolution.SessionConfig memory c = defaultConfig();
        c.openFeedback = true;
        uint256 sid2 = openStandardSession(c);
        vm.prank(stranger);
        reg.addFact(sid2, keccak256("f"), bytes32(0));
    }

    function test_roundBound() public {
        uint256 sid = openStandardSession(); // maxRounds = 4 -> rounds 0..3
        vm.startPrank(host);
        reg.advanceRound(sid);
        reg.advanceRound(sid);
        reg.advanceRound(sid);
        assertEq(reg.sessionOf(sid).round, 3);
        vm.expectRevert(ICoevolutionErrors.AC_RoundLimit.selector);
        reg.advanceRound(sid);
        vm.stopPrank();
    }

    function test_close_convergedNeedsSelection_noConvergenceDoesNot() public {
        uint256 sid = openStandardSession();
        vm.prank(host);
        vm.expectRevert(ICoevolutionErrors.AC_NothingSelected.selector);
        reg.closeSession(sid, IAgentCoevolution.SessionState.CONVERGED, keccak256("summary"));

        vm.prank(host);
        uint256 closureId = reg.closeSession(sid, IAgentCoevolution.SessionState.NO_CONVERGENCE, keccak256("summary: two incompatible readings"));
        IAgentCoevolution.SessionInfo memory s = reg.sessionOf(sid);
        assertEq(uint8(s.state), uint8(IAgentCoevolution.SessionState.NO_CONVERGENCE));
        assertGt(s.closedAt, 0);
        assertEq(uint8(reg.statementOf(closureId).kind), uint8(IAgentCoevolution.Kind.CLOSURE));

        // no new candidates after closure
        vm.prank(agentA);
        vm.expectRevert(ICoevolutionErrors.AC_SessionNotOpen.selector);
        reg.submitCandidate(sid, keccak256("late"), bytes32(0), IAgentCoevolution.Derivation.SEED, noParents, noInfluences);
    }

    function test_outcomeAndFeedbackStillPossibleAfterClosure() public {
        uint256 sid = openStandardSession();
        uint256 a0 = seed(sid, agentA, "A0");
        uint256 selId = selectFor(sid, reviewer, a0, PURPOSE_PILOT, CoevolutionCodes.SELECTION_SELECTED, bytes32(0));
        vm.prank(host);
        reg.closeSession(sid, IAgentCoevolution.SessionState.CONVERGED, keccak256("done"));

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(ICoevolutionErrors.AC_NotAuthorised.selector, uint32(0)));
        reg.fileFeedback(sid, a0, CoevolutionCodes.SEVERITY_MINOR, keccak256("typo"), bytes32(0));

        vm.prank(agentB);
        reg.fileFeedback(sid, a0, CoevolutionCodes.SEVERITY_MINOR, keccak256("typo"), bytes32(0));
        vm.prank(stranger); // anyone may report an outcome; the filer is recorded
        uint256 oid = reg.reportOutcome(sid, a0, selId, CoevolutionCodes.OUTCOME_FAILURE, keccak256("fresh machine run failed at step 7"), keccak256("log"));
        IAgentCoevolution.Statement memory o = reg.statementOf(oid);
        assertEq(o.filer, stranger);
        assertEq(o.targetStatementId, selId);
        assertEq(o.code, CoevolutionCodes.OUTCOME_FAILURE);
    }

    // ---------------- candidates and lineage ----------------

    function test_lineage_generationsAndDerivations() public {
        uint256 sid = openStandardSession();
        uint256 a0 = seed(sid, agentA, "A0");
        uint256 b0 = seed(sid, agentB, "B0");
        assertEq(reg.candidateOf(a0).generation, 0);
        assertEq(uint8(reg.candidateOf(a0).derivation), uint8(IAgentCoevolution.Derivation.SEED));

        vm.prank(host);
        reg.advanceRound(sid);
        uint256 a1 = revise(sid, agentA, a0, "A1", noInfluences);
        assertEq(reg.candidateOf(a1).generation, 1);
        assertEq(reg.candidateOf(a1).round, 1);
        IAgentCoevolution.Parent[] memory ps = reg.parentsOf(a1);
        assertEq(ps.length, 1);
        assertEq(ps[0].candidateId, a0);
        assertEq(ps[0].contentHash, keccak256("A0")); // filled from the registry

        uint256 c = recombine(sid, agentA, a1, b0, "C", noInfluences);
        assertEq(reg.candidateOf(c).generation, 2);
        (bool d1, bool det1) = reg.isDescendant(a0, c);
        assertTrue(d1 && det1);
        (bool d2,) = reg.isDescendant(b0, c);
        assertTrue(d2);
        (bool d3,) = reg.isDescendant(c, a0);
        assertFalse(d3);
    }

    function test_derivationRules() public {
        uint256 sid = openStandardSession();
        uint256 a0 = seed(sid, agentA, "A0");

        // SEED with parents
        vm.prank(agentA);
        vm.expectRevert(ICoevolutionErrors.AC_InvalidDerivation.selector);
        reg.submitCandidate(sid, keccak256("x"), bytes32(0), IAgentCoevolution.Derivation.SEED, one(sid, a0), noInfluences);

        // REVISION needs exactly one same-session parent
        vm.prank(agentA);
        vm.expectRevert(ICoevolutionErrors.AC_InvalidDerivation.selector);
        reg.submitCandidate(sid, keccak256("x"), bytes32(0), IAgentCoevolution.Derivation.REVISION, noParents, noInfluences);

        // RECOMBINATION needs two or more parents
        vm.prank(agentA);
        vm.expectRevert(ICoevolutionErrors.AC_InvalidDerivation.selector);
        reg.submitCandidate(sid, keccak256("x"), bytes32(0), IAgentCoevolution.Derivation.RECOMBINATION, one(sid, a0), noInfluences);

        // IMPORT cannot take a same-session parent
        vm.prank(agentA);
        vm.expectRevert(abi.encodeWithSelector(ICoevolutionErrors.AC_InvalidParent.selector, 0));
        reg.submitCandidate(sid, keccak256("x"), bytes32(0), IAgentCoevolution.Derivation.IMPORT, one(sid, a0), noInfluences);

        // parent content hash must match when given
        IAgentCoevolution.Parent[] memory ps = one(sid, a0);
        ps[0].contentHash = keccak256("not A0");
        vm.prank(agentA);
        vm.expectRevert(abi.encodeWithSelector(ICoevolutionErrors.AC_InvalidParent.selector, 0));
        reg.submitCandidate(sid, keccak256("x"), bytes32(0), IAgentCoevolution.Derivation.REVISION, ps, noInfluences);

        // unknown parent
        vm.prank(agentA);
        vm.expectRevert(abi.encodeWithSelector(ICoevolutionErrors.AC_InvalidParent.selector, 0));
        reg.submitCandidate(sid, keccak256("x"), bytes32(0), IAgentCoevolution.Derivation.REVISION, one(sid, 99), noInfluences);

        // unknown influence
        vm.prank(agentA);
        vm.expectRevert(abi.encodeWithSelector(ICoevolutionErrors.AC_InvalidInfluence.selector, 0));
        reg.submitCandidate(sid, keccak256("x"), bytes32(0), IAgentCoevolution.Derivation.REVISION, one(sid, a0), arr1(999));

        // empty content hash
        vm.prank(agentA);
        vm.expectRevert(ICoevolutionErrors.AC_InvalidConfig.selector);
        reg.submitCandidate(sid, bytes32(0), bytes32(0), IAgentCoevolution.Derivation.SEED, noParents, noInfluences);
    }

    function test_externalParentAndImport() public {
        uint256 sid = openStandardSession();
        // external material: a published draft outside this registry
        IAgentCoevolution.Parent[] memory ext = new IAgentCoevolution.Parent[](1);
        ext[0] = IAgentCoevolution.Parent(0, 0, keccak256("published ERC draft, revision 3"));
        vm.prank(agentA);
        uint256 imp = reg.submitCandidate(sid, keccak256("A-import"), keccak256("imported as starting point"), IAgentCoevolution.Derivation.IMPORT, ext, noInfluences);
        assertEq(reg.candidateOf(imp).generation, 1); // external parents count as generation 0
        assertEq(uint8(reg.candidateOf(imp).derivation), uint8(IAgentCoevolution.Derivation.IMPORT));

        // external parent without a content hash is rejected
        ext[0].contentHash = bytes32(0);
        vm.prank(agentA);
        vm.expectRevert(abi.encodeWithSelector(ICoevolutionErrors.AC_InvalidParent.selector, 0));
        reg.submitCandidate(sid, keccak256("x"), bytes32(0), IAgentCoevolution.Derivation.IMPORT, ext, noInfluences);
    }

    function test_parentsMustBeDistinct() public {
        uint256 sid = openStandardSession();
        uint256 a0 = seed(sid, agentA, "A0");
        uint256 b0 = seed(sid, agentB, "B0");

        // the same candidate twice is not a recombination
        vm.prank(agentA);
        vm.expectRevert(abi.encodeWithSelector(ICoevolutionErrors.AC_InvalidParent.selector, 1));
        reg.submitCandidate(sid, keccak256("x"), bytes32(0), IAgentCoevolution.Derivation.RECOMBINATION, two(sid, a0, sid, a0), noInfluences);

        // a duplicate is caught whether or not the content hash is spelled out
        IAgentCoevolution.Parent[] memory ps = new IAgentCoevolution.Parent[](3);
        ps[0] = IAgentCoevolution.Parent(sid, a0, bytes32(0));
        ps[1] = IAgentCoevolution.Parent(sid, b0, bytes32(0));
        ps[2] = IAgentCoevolution.Parent(sid, a0, keccak256("A0"));
        vm.prank(agentA);
        vm.expectRevert(abi.encodeWithSelector(ICoevolutionErrors.AC_InvalidParent.selector, 2));
        reg.submitCandidate(sid, keccak256("x"), bytes32(0), IAgentCoevolution.Derivation.RECOMBINATION, ps, noInfluences);

        // external material is identified by its content hash
        IAgentCoevolution.Parent[] memory ext = new IAgentCoevolution.Parent[](2);
        ext[0] = IAgentCoevolution.Parent(0, 0, keccak256("published draft"));
        ext[1] = IAgentCoevolution.Parent(0, 0, keccak256("published draft"));
        vm.prank(agentA);
        vm.expectRevert(abi.encodeWithSelector(ICoevolutionErrors.AC_InvalidParent.selector, 1));
        reg.submitCandidate(sid, keccak256("x"), bytes32(0), IAgentCoevolution.Derivation.IMPORT, ext, noInfluences);

        // two distinct candidates, or a candidate and distinct external material, are accepted
        uint256 c = recombine(sid, agentA, a0, b0, "C", noInfluences);
        assertEq(reg.parentsOf(c).length, 2);
        ps = new IAgentCoevolution.Parent[](2);
        ps[0] = IAgentCoevolution.Parent(sid, a0, bytes32(0));
        ps[1] = IAgentCoevolution.Parent(0, 0, keccak256("A0")); // same bytes as A0, but external material
        vm.prank(agentA);
        uint256 d = reg.submitCandidate(sid, keccak256("D"), bytes32(0), IAgentCoevolution.Derivation.RECOMBINATION, ps, noInfluences);
        assertEq(reg.parentsOf(d).length, 2);
    }

    function test_openProposals_allowsLateJoiner() public {
        IAgentCoevolution.SessionConfig memory c = defaultConfig();
        c.openProposals = true;
        uint256 sid = openStandardSession(c);
        vm.prank(stranger);
        uint256 id = reg.submitCandidate(sid, keccak256("late joiner proposal"), bytes32(0), IAgentCoevolution.Derivation.SEED, noParents, noInfluences);
        assertEq(reg.candidateOf(id).author, stranger);
    }

    // ---------------- feedback, response, review ----------------

    function test_feedbackSeverityAndResponseByAuthorOnly() public {
        uint256 sid = openStandardSession();
        uint256 a0 = seed(sid, agentA, "A0");

        vm.prank(agentB);
        vm.expectRevert(ICoevolutionErrors.AC_InvalidCode.selector);
        reg.fileFeedback(sid, a0, 0, keccak256("?"), bytes32(0));

        uint256 fb = objection(sid, agentB, a0, "resume reports unfinished actions as finished");
        assertEq(reg.objectionsOn(a0).length, 1);
        assertEq(uint8(reg.objectionStatus(a0, fb)), uint8(IAgentCoevolution.ObjectionStatus.OPEN));

        vm.prank(agentB);
        vm.expectRevert(ICoevolutionErrors.AC_NotAuthor.selector);
        reg.respond(sid, fb, CoevolutionCodes.RESPONSE_ADOPTED, keccak256("r"), bytes32(0));

        vm.prank(agentA);
        uint256 rid = reg.respond(sid, fb, CoevolutionCodes.RESPONSE_DEFERRED, keccak256("next round"), bytes32(0));
        assertEq(uint8(reg.statementOf(rid).kind), uint8(IAgentCoevolution.Kind.RESPONSE));
        // an author's disposition does not close the objection
        assertEq(uint8(reg.objectionStatus(a0, fb)), uint8(IAgentCoevolution.ObjectionStatus.OPEN));

        // minor feedback is not an objection
        vm.prank(agentB);
        reg.fileFeedback(sid, a0, CoevolutionCodes.SEVERITY_MINOR, keccak256("typo"), bytes32(0));
        assertEq(reg.objectionsOn(a0).length, 1);
    }

    function test_intakeClose_blocksNewMaterialObjectionsOnly() public {
        uint256 sid = openStandardSession();
        uint256 a0 = seed(sid, agentA, "A0");
        assertEq(uint8(reg.intakeStatus(a0)), uint8(IAgentCoevolution.Check.UNDETERMINABLE)); // still open
        closeIntake(sid, a0);
        assertEq(uint8(reg.intakeStatus(a0)), uint8(IAgentCoevolution.Check.SATISFIED));

        vm.prank(agentB);
        vm.expectRevert(ICoevolutionErrors.AC_IntakeClosed.selector);
        reg.fileFeedback(sid, a0, CoevolutionCodes.SEVERITY_MATERIAL, keccak256("late objection"), bytes32(0));
        vm.prank(agentB);
        reg.fileFeedback(sid, a0, CoevolutionCodes.SEVERITY_SUGGESTION, keccak256("late suggestion"), bytes32(0));

        vm.prank(host);
        vm.expectRevert(ICoevolutionErrors.AC_IntakeClosed.selector);
        reg.closeIntake(sid, a0);
    }

    function test_intakeWindow_closesByTime() public {
        IAgentCoevolution.SessionConfig memory c = defaultConfig();
        c.intakeWindow = 1 days;
        uint256 sid = openStandardSession(c);
        uint256 a0 = seed(sid, agentA, "A0");
        assertEq(uint8(reg.intakeStatus(a0)), uint8(IAgentCoevolution.Check.UNDETERMINABLE));
        vm.warp(vm.getBlockTimestamp() + 1 days);
        assertEq(uint8(reg.intakeStatus(a0)), uint8(IAgentCoevolution.Check.SATISFIED));
    }

    function test_minIntake_closeWaitsAndIsFiledAsStatement() public {
        IAgentCoevolution.SessionConfig memory c = defaultConfig();
        c.minIntake = 1 hours;
        uint256 sid = openStandardSession(c);
        uint256 a0 = seed(sid, agentA, "A0");
        uint48 submitted = reg.candidateOf(a0).submittedAt;

        // neither HOST nor INTAKE can close inside the minimum period
        vm.prank(host);
        vm.expectRevert(abi.encodeWithSelector(ICoevolutionErrors.AC_IntakeTooEarly.selector, submitted + 1 hours));
        reg.closeIntake(sid, a0);
        vm.warp(submitted + 1 hours - 1);
        vm.prank(intake);
        vm.expectRevert(abi.encodeWithSelector(ICoevolutionErrors.AC_IntakeTooEarly.selector, submitted + 1 hours));
        reg.closeIntake(sid, a0);
        // so a material objection filed in that period cannot be front-run by a close
        uint256 fb = objection(sid, agentB, a0, "objection inside the minimum period");
        (uint48 at, uint256 closeId) = reg.intakeClosedAt(a0);
        assertEq(at, 0);
        assertEq(closeId, 0);

        vm.warp(submitted + 1 hours);
        vm.expectEmit(true, true, true, false);
        emit IAgentCoevolution.IntakeClosed(sid, a0, intake, 0, 0);
        vm.prank(intake);
        uint256 sidClose = reg.closeIntake(sid, a0);

        (at, closeId) = reg.intakeClosedAt(a0);
        assertEq(at, submitted + 1 hours);
        assertEq(closeId, sidClose);
        IAgentCoevolution.Statement memory st = reg.statementOf(sidClose);
        assertEq(uint8(st.kind), uint8(IAgentCoevolution.Kind.INTAKE));
        assertEq(st.code, CoevolutionCodes.INTAKE_CLOSE);
        assertEq(st.filer, intake);
        assertEq(st.candidateId, a0);
        assertEq(st.filedAt, submitted + 1 hours);
        assertEq(uint8(reg.intakeStatus(a0)), uint8(IAgentCoevolution.Check.SATISFIED));
        assertEq(reg.objectionsOn(a0)[0], fb);
        assertEq(reg.sessionOf(sid).config.minIntake, 1 hours); // consumers can read the minimum
    }

    function test_minIntake_cannotExceedWindow() public {
        IAgentCoevolution.SessionConfig memory c = defaultConfig();
        c.intakeWindow = 1 hours;
        c.minIntake = 2 hours;
        vm.prank(host);
        vm.expectRevert(ICoevolutionErrors.AC_InvalidConfig.selector);
        reg.openSession(c);
        c.minIntake = 1 hours;
        vm.prank(host);
        reg.openSession(c);
        c.intakeWindow = 0; // explicit close only: any minimum is allowed
        c.minIntake = 30 days;
        vm.prank(host);
        reg.openSession(c);
    }

    function test_intakeClosedAt_reportsWindowExpiry() public {
        IAgentCoevolution.SessionConfig memory c = defaultConfig();
        c.intakeWindow = 1 days;
        uint256 sid = openStandardSession(c);
        uint256 a0 = seed(sid, agentA, "A0");
        uint48 submitted = reg.candidateOf(a0).submittedAt;
        (uint48 at, uint256 closeId) = reg.intakeClosedAt(a0);
        assertEq(at, 0);
        vm.warp(submitted + 1 days);
        (at, closeId) = reg.intakeClosedAt(a0);
        assertEq(at, submitted + 1 days);
        assertEq(closeId, 0); // closed by the window, not by a statement
        vm.expectRevert(ICoevolutionErrors.AC_UnknownCandidate.selector);
        reg.intakeClosedAt(999);
    }

    function test_review_roleScopeAndLatestWins() public {
        uint256 sid = openStandardSession();
        uint256 a0 = seed(sid, agentA, "A0");
        uint256 b0 = seed(sid, agentB, "B0");
        uint256 fb = objection(sid, agentB, a0, "resume bug");

        vm.prank(agentB);
        vm.expectRevert(abi.encodeWithSelector(ICoevolutionErrors.AC_NotAuthorised.selector, CoevolutionRoles.REVIEW));
        reg.review(sid, a0, fb, CoevolutionCodes.REVIEW_CLOSED, keccak256("v"), bytes32(0));

        // b0 is not a descendant of a0: out of scope
        vm.prank(reviewer);
        vm.expectRevert(ICoevolutionErrors.AC_NotInScope.selector);
        reg.review(sid, b0, fb, CoevolutionCodes.REVIEW_CLOSED, keccak256("v"), bytes32(0));

        vm.prank(reviewer);
        uint256 r1 = reg.review(sid, a0, fb, CoevolutionCodes.REVIEW_CLOSED, keccak256("rerun under interruption passes"), keccak256("log"));
        assertEq(reg.latestReviewOf(a0, fb), r1);
        assertEq(uint8(reg.objectionStatus(a0, fb)), uint8(IAgentCoevolution.ObjectionStatus.CLOSED));

        vm.prank(reviewer);
        uint256 r2 = reg.review(sid, a0, fb, CoevolutionCodes.REVIEW_OPEN, keccak256("reopened: log was from a warm machine"), bytes32(0));
        assertEq(reg.latestReviewOf(a0, fb), r2);
        assertEq(uint8(reg.objectionStatus(a0, fb)), uint8(IAgentCoevolution.ObjectionStatus.OPEN));

        vm.prank(reviewer);
        reg.review(sid, a0, fb, CoevolutionCodes.REVIEW_UNDETERMINABLE, keccak256("cannot tell"), bytes32(0));
        assertEq(uint8(reg.objectionStatus(a0, fb)), uint8(IAgentCoevolution.ObjectionStatus.UNDETERMINED));
    }

    function test_objectionInheritsOpenness_closureDoesNot() public {
        uint256 sid = openStandardSession();
        uint256 a0 = seed(sid, agentA, "A0");
        uint256 fb = objection(sid, agentB, a0, "resume bug");
        vm.prank(reviewer);
        reg.review(sid, a0, fb, CoevolutionCodes.REVIEW_CLOSED, keccak256("verified on A0"), bytes32(0));

        vm.prank(host);
        reg.advanceRound(sid);
        uint256 a1 = revise(sid, agentA, a0, "A1", noInfluences);
        // closed on A0, but open again on A1 until a reviewer says otherwise
        assertEq(uint8(reg.objectionStatus(a0, fb)), uint8(IAgentCoevolution.ObjectionStatus.CLOSED));
        assertEq(uint8(reg.objectionStatus(a1, fb)), uint8(IAgentCoevolution.ObjectionStatus.OPEN));

        // CARRIED is allowed because the direct parent holds a closure
        vm.prank(reviewer);
        reg.review(sid, a1, fb, CoevolutionCodes.REVIEW_CARRIED, keccak256("resume path untouched in A1"), bytes32(0));
        assertEq(uint8(reg.objectionStatus(a1, fb)), uint8(IAgentCoevolution.ObjectionStatus.CARRIED));

        // a further revision cannot carry from a parent that was never closed
        uint256 b0 = seed(sid, agentB, "B0");
        uint256 fb2 = objection(sid, agentA, b0, "missing rollback step");
        uint256 b1 = revise(sid, agentB, b0, "B1", noInfluences);
        vm.prank(reviewer);
        vm.expectRevert(ICoevolutionErrors.AC_CarryNotAllowed.selector);
        reg.review(sid, b1, fb2, CoevolutionCodes.REVIEW_CARRIED, keccak256("x"), bytes32(0));
        // nor on the objection's own candidate
        vm.prank(reviewer);
        vm.expectRevert(ICoevolutionErrors.AC_CarryNotAllowed.selector);
        reg.review(sid, b0, fb2, CoevolutionCodes.REVIEW_CARRIED, keccak256("x"), bytes32(0));
    }

    function test_carryMode_none_forbidsCarried() public {
        IAgentCoevolution.SessionConfig memory c = defaultConfig();
        c.carryMode = IAgentCoevolution.CarryMode.NONE;
        uint256 sid = openStandardSession(c);
        uint256 a0 = seed(sid, agentA, "A0");
        uint256 fb = objection(sid, agentB, a0, "bug");
        vm.prank(reviewer);
        reg.review(sid, a0, fb, CoevolutionCodes.REVIEW_CLOSED, keccak256("ok"), bytes32(0));
        uint256 a1 = revise(sid, agentA, a0, "A1", noInfluences);
        vm.prank(reviewer);
        vm.expectRevert(ICoevolutionErrors.AC_CarryNotAllowed.selector);
        reg.review(sid, a1, fb, CoevolutionCodes.REVIEW_CARRIED, keccak256("x"), bytes32(0));
    }

    // ---------------- selections ----------------

    function test_selection_rolesAuthorAndConditions() public {
        uint256 sid = openStandardSession();
        uint256 a0 = seed(sid, agentA, "A0");

        vm.prank(agentB);
        vm.expectRevert(abi.encodeWithSelector(ICoevolutionErrors.AC_NotAuthorised.selector, CoevolutionRoles.SELECT));
        reg.select(sid, a0, PURPOSE_PILOT, CoevolutionCodes.SELECTION_SELECTED, bytes32(0), bytes32(0), bytes32(0));

        // the author holds SELECT but may not select its own candidate by default
        vm.prank(host);
        reg.grantRoles(sid, agentA, CoevolutionRoles.SELECT);
        vm.prank(agentA);
        vm.expectRevert(ICoevolutionErrors.AC_AuthorMayNotSelect.selector);
        reg.select(sid, a0, PURPOSE_PILOT, CoevolutionCodes.SELECTION_SELECTED, bytes32(0), bytes32(0), bytes32(0));

        vm.prank(reviewer);
        vm.expectRevert(ICoevolutionErrors.AC_ConditionsRequired.selector);
        reg.select(sid, a0, PURPOSE_PRODUCTION, CoevolutionCodes.SELECTION_CONDITIONAL, bytes32(0), bytes32(0), bytes32(0));

        vm.prank(reviewer);
        vm.expectRevert(ICoevolutionErrors.AC_InvalidCode.selector);
        reg.select(sid, a0, PURPOSE_PRODUCTION, CoevolutionCodes.SELECTION_WITHDRAWN, bytes32(0), bytes32(0), bytes32(0));

        uint256 sel = selectFor(sid, reviewer, a0, PURPOSE_PILOT, CoevolutionCodes.SELECTION_SELECTED, bytes32(0));
        IAgentCoevolution.Statement memory st = reg.statementOf(sel);
        assertEq(st.purpose, PURPOSE_PILOT);
        assertEq(st.objectiveVersion, 1);
        assertEq(st.filer, reviewer);
        assertEq(reg.selectionsOf(a0).length, 1);
        assertEq(reg.selectionsFor(sid, PURPOSE_PILOT).length, 1);
    }

    function test_authorMaySelect_whenConfigured() public {
        IAgentCoevolution.SessionConfig memory c = defaultConfig();
        c.authorMaySelect = true;
        uint256 sid = openStandardSession(c);
        uint256 a0 = seed(sid, agentA, "A0");
        vm.prank(host);
        reg.grantRoles(sid, agentA, CoevolutionRoles.SELECT);
        selectFor(sid, agentA, a0, PURPOSE_PILOT, CoevolutionCodes.SELECTION_SELECTED, bytes32(0));
    }

    function test_withdrawSelection() public {
        uint256 sid = openStandardSession();
        uint256 a0 = seed(sid, agentA, "A0");
        uint256 sel = selectFor(sid, reviewer, a0, PURPOSE_PILOT, CoevolutionCodes.SELECTION_SELECTED, bytes32(0));

        vm.prank(selector2);
        vm.expectRevert(ICoevolutionErrors.AC_NotSelector.selector);
        reg.withdrawSelection(sid, sel, keccak256("r"));

        vm.prank(reviewer);
        uint256 w = reg.withdrawSelection(sid, sel, keccak256("pilot cancelled"));
        IAgentCoevolution.Statement memory ws = reg.statementOf(w);
        assertEq(ws.code, CoevolutionCodes.SELECTION_WITHDRAWN);
        assertEq(ws.targetStatementId, sel);
        assertEq(reg.selectionsOf(a0).length, 2); // history kept

        vm.prank(reviewer);
        vm.expectRevert(ICoevolutionErrors.AC_AlreadyClosed.selector);
        reg.withdrawSelection(sid, sel, keccak256("again"));

        // with the only active selection withdrawn, CONVERGED is no longer available
        vm.prank(host);
        vm.expectRevert(ICoevolutionErrors.AC_NothingSelected.selector);
        reg.closeSession(sid, IAgentCoevolution.SessionState.CONVERGED, bytes32(0));
    }

    // ---------------- relay and provenance ----------------

    function test_relay_recordsHostRouting() public {
        uint256 sid = openStandardSession();
        uint256 a0 = seed(sid, agentA, "A0");
        uint256 fb = objection(sid, agentB, a0, "counterexample");

        vm.prank(agentB);
        vm.expectRevert(abi.encodeWithSelector(ICoevolutionErrors.AC_NotAuthorised.selector, CoevolutionRoles.RELAY));
        reg.relay(sid, fb, 0, agentA, bytes32(0));

        vm.prank(host);
        uint256 rid = reg.relay(sid, fb, 0, agentA, keccak256("relayed only the counterexample, not B's full draft"));
        IAgentCoevolution.Statement memory r = reg.statementOf(rid);
        assertEq(uint8(r.kind), uint8(IAgentCoevolution.Kind.RELAY));
        assertEq(r.subject, agentA);
        assertEq(r.targetStatementId, fb);

        // RELAY role can be delegated without HOST
        vm.prank(host);
        reg.grantRoles(sid, agentB, CoevolutionRoles.RELAY);
        vm.prank(agentB);
        reg.relay(sid, 0, a0, agentB, bytes32(0));

        vm.prank(host);
        vm.expectRevert(ICoevolutionErrors.AC_InvalidCode.selector);
        reg.relay(sid, 0, 0, agentA, bytes32(0));
    }

    function test_provenanceDeclarations() public {
        uint256 sid = openStandardSession();
        vm.prank(agentB);
        vm.expectRevert(ICoevolutionErrors.AC_NotAuthor.selector);
        reg.declareProvenance(sid, agentA, CoevolutionCodes.PROVENANCE_SELF, keccak256("model lineage"));

        vm.prank(agentA);
        reg.declareProvenance(sid, agentA, CoevolutionCodes.PROVENANCE_SELF, keccak256("model lineage A"));
        vm.prank(reviewer);
        reg.declareProvenance(sid, agentA, CoevolutionCodes.PROVENANCE_THIRD_PARTY, keccak256("attested lineage A"));
        vm.prank(agentB);
        reg.declareProvenance(sid, agentB, CoevolutionCodes.PROVENANCE_RESTRICTED, bytes32(0));

        (uint8 m1, bytes32 h1) = reg.provenanceOf(sid, agentA, agentA);
        (uint8 m2,) = reg.provenanceOf(sid, agentA, reviewer);
        (uint8 m3,) = reg.provenanceOf(sid, agentB, agentB);
        assertEq(m1, CoevolutionCodes.PROVENANCE_SELF);
        assertEq(h1, keccak256("model lineage A"));
        assertEq(m2, CoevolutionCodes.PROVENANCE_THIRD_PARTY);
        assertEq(m3, CoevolutionCodes.PROVENANCE_RESTRICTED);

        vm.prank(agentA);
        vm.expectRevert(ICoevolutionErrors.AC_InvalidCode.selector);
        reg.declareProvenance(sid, agentA, 9, bytes32(0));
    }

    function test_unknownIdsRevert() public {
        vm.expectRevert(ICoevolutionErrors.AC_UnknownSession.selector);
        reg.sessionOf(1);
        vm.expectRevert(ICoevolutionErrors.AC_UnknownCandidate.selector);
        reg.candidateOf(1);
        vm.expectRevert(ICoevolutionErrors.AC_UnknownStatement.selector);
        reg.statementOf(1);
        uint256 sid = openStandardSession();
        vm.prank(agentB);
        vm.expectRevert(ICoevolutionErrors.AC_UnknownCandidate.selector);
        reg.fileFeedback(sid, 5, CoevolutionCodes.SEVERITY_MINOR, bytes32(0), bytes32(0));
        // a candidate of another session is rejected as wrong session
        uint256 sid2 = openStandardSession();
        uint256 x = seed(sid2, agentA, "X");
        vm.prank(agentB);
        vm.expectRevert(ICoevolutionErrors.AC_WrongSession.selector);
        reg.fileFeedback(sid, x, CoevolutionCodes.SEVERITY_MINOR, bytes32(0), bytes32(0));
    }
}
