// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.28;

import {CoevolutionBase} from "./Base.t.sol";
import {ICoevolutionErrors} from "../contracts/ICoevolutionErrors.sol";
import {IAgentCoevolution, CoevolutionRoles, CoevolutionCodes} from "../contracts/IAgentCoevolution.sol";

/// @dev The acceptance cases: the three fixed before the interface was converged, and
///      case 4 (an execution failure prompting a new element), added in v0.2.0.
///      Two independent implementations reading the same records must reach the
///      same answers; these tests pin the answers for the reference registry.
contract AcceptanceCasesTest is CoevolutionBase {
    /// @dev Runs the common part of case 1 for one group: A0, B0 -> C (recombination),
    ///      one material objection on C, three selectors approve C for the pilot.
    uint256 internal lastA0;
    uint256 internal lastB0;

    function _groupUpToObjection(uint256 sid) internal returns (uint256 c, uint256 fb) {
        uint256 a0 = seed(sid, agentA, "A0 node manual");
        uint256 b0 = seed(sid, agentB, "B0 node manual with failure recovery");
        lastA0 = a0;
        lastB0 = b0;
        vm.prank(host);
        reg.advanceRound(sid);
        c = recombine(sid, agentA, a0, b0, "C merged manual", noInfluences);
        fb = objection(sid, reviewer, c, "after resume from interruption, does the report mark unfinished actions as finished?");
        closeIntake(sid, a0);
        closeIntake(sid, b0);
    }

    // ------------------------------------------------------------------
    // Case 1: same merged draft, same votes, different review evidence
    // ------------------------------------------------------------------

    function test_case1_group1_fixedRerunAndReviewed_isSatisfied() public {
        uint256 sid = openStandardSession();
        (uint256 c, uint256 fb) = _groupUpToObjection(sid);

        // the author adopts, fixes, reruns under the interruption condition, and files C2
        vm.prank(agentA);
        uint256 resp = reg.respond(sid, fb, CoevolutionCodes.RESPONSE_ADOPTED, keccak256("fixed resume reporting"), bytes32(0));
        uint256 c2 = revise(sid, agentA, c, "C2 merged manual, resume fixed", arr1(fb));
        vm.prank(agentA);
        uint256 outcome = reg.reportOutcome(sid, c2, 0, CoevolutionCodes.OUTCOME_SUCCESS, keccak256("rerun under interruption: pass"), keccak256("run log"));

        // the designated reviewer closes the objection on C2, citing the rerun
        vm.prank(reviewer);
        reg.review(sid, c2, fb, CoevolutionCodes.REVIEW_CLOSED, keccak256("verified on C2"), bytes32(uint256(outcome)));
        closeIntake(sid, c);
        closeIntake(sid, c2);

        // three selectors approve C2 for the pilot
        selectFor(sid, reviewer, c2, PURPOSE_PILOT, CoevolutionCodes.SELECTION_SELECTED, bytes32(0));
        selectFor(sid, selector2, c2, PURPOSE_PILOT, CoevolutionCodes.SELECTION_SELECTED, bytes32(0));
        selectFor(sid, selector3, c2, PURPOSE_PILOT, CoevolutionCodes.SELECTION_SELECTED, bytes32(0));

        // cell D, which never took part, checks C2 under the rule
        // "material objections must be closed by a designated reviewer"
        vm.startPrank(stranger);
        (IAgentCoevolution.Check r, uint256 open) = reg.reviewClosureCheck(c2);
        assertEq(uint8(r), uint8(IAgentCoevolution.Check.SATISFIED));
        assertEq(open, 0);
        // and can see the three distinct facts: fixed (author), verified (reviewer), adopted (selectors)
        assertEq(reg.statementOf(resp).code, CoevolutionCodes.RESPONSE_ADOPTED);
        assertEq(uint8(reg.objectionStatus(c2, fb)), uint8(IAgentCoevolution.ObjectionStatus.CLOSED));
        assertEq(reg.selectionsFor(sid, PURPOSE_PILOT).length, 3);
        // the parent C still carries the objection as open: closure is per version
        assertEq(uint8(reg.objectionStatus(c, fb)), uint8(IAgentCoevolution.ObjectionStatus.OPEN));
        // influences point from C2 to the objection that shaped it
        assertEq(reg.influencesOf(c2)[0], fb);
        vm.stopPrank();
    }

    function test_case1_group2_deferredButApproved_isUnsatisfied() public {
        uint256 sid = openStandardSession();
        (uint256 c, uint256 fb) = _groupUpToObjection(sid);

        // the author answers "next round" and the three selectors approve anyway
        vm.prank(agentA);
        reg.respond(sid, fb, CoevolutionCodes.RESPONSE_DEFERRED, keccak256("next round"), bytes32(0));
        closeIntake(sid, c);
        selectFor(sid, reviewer, c, PURPOSE_PILOT, CoevolutionCodes.SELECTION_SELECTED, bytes32(0));
        selectFor(sid, selector2, c, PURPOSE_PILOT, CoevolutionCodes.SELECTION_SELECTED, bytes32(0));
        selectFor(sid, selector3, c, PURPOSE_PILOT, CoevolutionCodes.SELECTION_SELECTED, bytes32(0));

        vm.startPrank(stranger);
        (IAgentCoevolution.Check r, uint256 open) = reg.reviewClosureCheck(c);
        assertEq(uint8(r), uint8(IAgentCoevolution.Check.UNSATISFIED));
        assertEq(open, 1);
        assertEq(reg.selectionsFor(sid, PURPOSE_PILOT).length, 3); // "three votes" is visible but not enough
        vm.stopPrank();
    }

    function test_case1_authorFixedWithoutReview_isStillUnsatisfied() public {
        uint256 sid = openStandardSession();
        (uint256 c, uint256 fb) = _groupUpToObjection(sid);
        vm.prank(agentA);
        reg.respond(sid, fb, CoevolutionCodes.RESPONSE_ADOPTED, keccak256("fixed"), bytes32(0));
        uint256 c2 = revise(sid, agentA, c, "C2", arr1(fb));
        closeIntake(sid, c);
        closeIntake(sid, c2);
        (IAgentCoevolution.Check r, uint256 open) = reg.reviewClosureCheck(c2);
        assertEq(uint8(r), uint8(IAgentCoevolution.Check.UNSATISFIED));
        assertEq(open, 1);
    }

    function test_case1_intakeIncomplete_isUndeterminable() public {
        // DIGEST mode: objections may arrive off-chain; without a matching digest the check
        // cannot say that there are no further objections.
        IAgentCoevolution.SessionConfig memory cfg = defaultConfig();
        cfg.intakeMode = IAgentCoevolution.IntakeMode.DIGEST;
        uint256 sid = openStandardSession(cfg);
        (uint256 c, uint256 fb) = _groupUpToObjection(sid);
        uint256 c2 = revise(sid, agentA, c, "C2", arr1(fb));
        vm.prank(reviewer);
        reg.review(sid, c2, fb, CoevolutionCodes.REVIEW_CLOSED, keccak256("verified"), bytes32(0));
        closeIntake(sid, c);
        closeIntake(sid, c2);

        (IAgentCoevolution.Check r,) = reg.reviewClosureCheck(c2);
        assertEq(uint8(r), uint8(IAgentCoevolution.Check.UNDETERMINABLE));

        // digests whose count exceeds what is on-chain keep it undeterminable
        vm.startPrank(intake);
        reg.postIntakeDigest(sid, c, 2, keccak256("root"));
        reg.postIntakeDigest(sid, lastA0, 0, bytes32(0));
        reg.postIntakeDigest(sid, lastB0, 0, bytes32(0));
        reg.postIntakeDigest(sid, c2, 0, bytes32(0));
        vm.stopPrank();
        (r,) = reg.reviewClosureCheck(c2);
        assertEq(uint8(r), uint8(IAgentCoevolution.Check.UNDETERMINABLE));

        // a digest matching the on-chain intake makes the scope complete
        vm.prank(intake);
        reg.postIntakeDigest(sid, c, 1, keccak256("root"));
        (r,) = reg.reviewClosureCheck(c2);
        assertEq(uint8(r), uint8(IAgentCoevolution.Check.SATISFIED));
    }

    function test_case1_noIntakeMode_alwaysUndeterminable() public {
        IAgentCoevolution.SessionConfig memory cfg = defaultConfig();
        cfg.intakeMode = IAgentCoevolution.IntakeMode.NONE;
        uint256 sid = openStandardSession(cfg);
        uint256 a0 = seed(sid, agentA, "A0");
        closeIntake(sid, a0);
        (IAgentCoevolution.Check r,) = reg.reviewClosureCheck(a0);
        assertEq(uint8(r), uint8(IAgentCoevolution.Check.UNDETERMINABLE));
        // but an open objection is still reported as UNSATISFIED
        IAgentCoevolution.SessionConfig memory cfg2 = defaultConfig();
        cfg2.intakeMode = IAgentCoevolution.IntakeMode.NONE;
        uint256 sid2 = openStandardSession(cfg2);
        uint256 x = seed(sid2, agentA, "X");
        objection(sid2, agentB, x, "problem");
        (IAgentCoevolution.Check r2, uint256 open) = reg.reviewClosureCheck(x);
        assertEq(uint8(r2), uint8(IAgentCoevolution.Check.UNSATISFIED));
        assertEq(open, 1);
    }

    function test_case1_intakeStillOpen_isUndeterminable() public {
        uint256 sid = openStandardSession();
        uint256 a0 = seed(sid, agentA, "A0");
        (IAgentCoevolution.Check r,) = reg.reviewClosureCheck(a0);
        assertEq(uint8(r), uint8(IAgentCoevolution.Check.UNDETERMINABLE));
        closeIntake(sid, a0);
        (r,) = reg.reviewClosureCheck(a0);
        assertEq(uint8(r), uint8(IAgentCoevolution.Check.SATISFIED));
    }

    function test_digestRequiresIntakeClosedAndRole() public {
        IAgentCoevolution.SessionConfig memory cfg = defaultConfig();
        cfg.intakeMode = IAgentCoevolution.IntakeMode.DIGEST;
        uint256 sid = openStandardSession(cfg);
        uint256 a0 = seed(sid, agentA, "A0");
        vm.prank(intake);
        vm.expectRevert(ICoevolutionErrors.AC_IntakeOpen.selector);
        reg.postIntakeDigest(sid, a0, 0, bytes32(0));
        closeIntake(sid, a0);
        vm.prank(agentA);
        vm.expectRevert(abi.encodeWithSelector(ICoevolutionErrors.AC_NotAuthorised.selector, CoevolutionRoles.INTAKE));
        reg.postIntakeDigest(sid, a0, 0, bytes32(0));
        vm.prank(intake);
        uint256 d = reg.postIntakeDigest(sid, a0, 0, bytes32(0));
        assertEq(uint8(reg.statementOf(d).kind), uint8(IAgentCoevolution.Kind.INTAKE));

        // ONCHAIN sessions reject digests
        uint256 sid2 = openStandardSession();
        uint256 x = seed(sid2, agentA, "X");
        closeIntake(sid2, x);
        vm.prank(intake);
        vm.expectRevert(ICoevolutionErrors.AC_InvalidConfig.selector);
        reg.postIntakeDigest(sid2, x, 0, bytes32(0));
    }

    // ------------------------------------------------------------------
    // Case 2: one result, two legitimate purposes
    // ------------------------------------------------------------------

    function test_case2_pilotSelected_productionConditional_thenSatisfied() public {
        uint256 sid = openStandardSession();
        uint256 c = seed(sid, agentA, "C");
        closeIntake(sid, c);

        uint256 pilot = selectFor(sid, reviewer, c, PURPOSE_PILOT, CoevolutionCodes.SELECTION_SELECTED, bytes32(0));
        bytes32 conditions = keccak256("production requires a fresh-machine run by an external operator");
        uint256 prodCond = selectFor(sid, reviewer, c, PURPOSE_PRODUCTION, CoevolutionCodes.SELECTION_CONDITIONAL, conditions);

        // a client reads both at once
        uint256[] memory pilotSel = reg.selectionsFor(sid, PURPOSE_PILOT);
        uint256[] memory prodSel = reg.selectionsFor(sid, PURPOSE_PRODUCTION);
        assertEq(pilotSel.length, 1);
        assertEq(prodSel.length, 1);
        assertEq(reg.statementOf(pilotSel[0]).code, CoevolutionCodes.SELECTION_SELECTED);
        assertEq(reg.statementOf(prodSel[0]).code, CoevolutionCodes.SELECTION_CONDITIONAL);
        assertEq(reg.statementOf(prodSel[0]).auxHash, conditions);

        // the host raises the bar (objective v2) before the evidence arrives
        vm.prank(host);
        (, uint32 v2) = reg.setObjective(sid, keccak256("objective v2: unaided stranger operator"), bytes32(0));
        assertEq(v2, 2);

        // evidence arrives later as a new record; the old selection keeps its historical meaning
        vm.prank(stranger);
        uint256 run = reg.reportOutcome(sid, c, prodCond, CoevolutionCodes.OUTCOME_SUCCESS, keccak256("fresh machine: pass"), keccak256("log"));
        uint256 prod = selectFor(sid, reviewer, c, PURPOSE_PRODUCTION, CoevolutionCodes.SELECTION_SELECTED, bytes32(0));

        prodSel = reg.selectionsFor(sid, PURPOSE_PRODUCTION);
        assertEq(prodSel.length, 2);
        assertEq(reg.statementOf(prodSel[0]).objectiveVersion, 1); // conditional, decided under v1
        assertEq(reg.statementOf(prodSel[1]).objectiveVersion, 2); // selected, decided under v2
        assertEq(reg.statementOf(prod).code, CoevolutionCodes.SELECTION_SELECTED);
        assertEq(reg.statementOf(run).targetStatementId, prodCond);
        assertEq(reg.selectionsOf(c).length, 3);
        assertEq(reg.statementOf(pilot).purpose, PURPOSE_PILOT);
    }

    // ------------------------------------------------------------------
    // Case 3: a set-aside branch produces a new solution
    // ------------------------------------------------------------------

    function test_case3_setAsideBranchRevivedInAnotherSession() public {
        // group 1 selects A1 and sets B1 aside
        uint256 s1 = openStandardSession();
        uint256 a0 = seed(s1, agentA, "A0 constraints-first design");
        uint256 b0 = seed(s1, agentB, "B0 local method");
        vm.prank(host);
        reg.advanceRound(s1);
        uint256 a1 = revise(s1, agentA, a0, "A1", noInfluences);
        uint256 b1 = revise(s1, agentB, b0, "B1", noInfluences);
        uint256 fbOnB1 = objection(s1, agentA, b1, "B1 ignores the gas cap constraint");
        selectFor(s1, reviewer, a1, PURPOSE_PILOT, CoevolutionCodes.SELECTION_SELECTED, bytes32(0));
        selectFor(s1, reviewer, b1, PURPOSE_PILOT, CoevolutionCodes.SELECTION_NOT_SELECTED, bytes32(0));
        vm.prank(host);
        reg.closeSession(s1, IAgentCoevolution.SessionState.CONVERGED, keccak256("A1 selected, B1 kept"));

        // group 2 (different host and agents) takes B1 over with a new fact
        address host2 = makeAddr("host2");
        address agentE = makeAddr("agentE");
        IAgentCoevolution.SessionConfig memory cfg = defaultConfig();
        cfg.objectiveHash = keccak256("objective: same problem, new gas schedule");
        vm.startPrank(host2);
        uint256 s2 = reg.openSession(cfg);
        reg.grantRoles(s2, agentE, CoevolutionRoles.PROPOSE);
        uint256 fact = reg.addFact(s2, keccak256("fact: new gas schedule measured on the target chain"), keccak256("measurements"));
        vm.stopPrank();

        IAgentCoevolution.Parent[] memory importB = new IAgentCoevolution.Parent[](1);
        importB[0] = IAgentCoevolution.Parent(s1, b1, bytes32(0));
        vm.prank(agentE);
        uint256 bImp = reg.submitCandidate(s2, keccak256("B1 as imported"), keccak256("note: taken over from session 1"), IAgentCoevolution.Derivation.IMPORT, importB, arr1(fact));

        IAgentCoevolution.Parent[] memory importA = new IAgentCoevolution.Parent[](1);
        importA[0] = IAgentCoevolution.Parent(s1, a1, bytes32(0));
        vm.prank(agentE);
        uint256 aImp = reg.submitCandidate(s2, keccak256("A1 constraints as imported"), bytes32(0), IAgentCoevolution.Derivation.IMPORT, importA, noInfluences);

        // D recombines B1's local method with A1's constraint design
        vm.prank(agentE);
        uint256 d = reg.submitCandidate(
            s2, keccak256("D"), keccak256("note: method from B1, constraints from A1"), IAgentCoevolution.Derivation.RECOMBINATION, two(s2, bImp, s2, aImp), arr2(fact, fbOnB1)
        );

        // a third client, with no access to the original chats, resolves D's two origins
        vm.startPrank(stranger);
        IAgentCoevolution.Parent[] memory dp = reg.parentsOf(d);
        assertEq(dp.length, 2);
        IAgentCoevolution.Parent[] memory p0 = reg.parentsOf(dp[0].candidateId);
        IAgentCoevolution.Parent[] memory p1 = reg.parentsOf(dp[1].candidateId);
        assertEq(p0[0].sessionId, s1);
        assertEq(p0[0].candidateId, b1);
        assertEq(p0[0].contentHash, keccak256("B1"));
        assertEq(p1[0].candidateId, a1);
        assertEq(reg.candidateOf(d).generation, 3); // B1 (gen 1) -> import (gen 2) -> D (gen 3)

        // the feedback that shaped D is referenced, and its status on D is NOT_APPLICABLE
        // (the objection was filed in session 1; group 2 has its own intake)
        uint256[] memory infl = reg.influencesOf(d);
        assertEq(infl[0], fact);
        assertEq(infl[1], fbOnB1);
        assertEq(uint8(reg.objectionStatus(d, fbOnB1)), uint8(IAgentCoevolution.ObjectionStatus.NOT_APPLICABLE));
        assertEq(uint8(reg.objectionStatus(b1, fbOnB1)), uint8(IAgentCoevolution.ObjectionStatus.OPEN)); // still open where it was filed

        // what still awaits verification on D: its own intake is open
        (IAgentCoevolution.Check r,) = reg.reviewClosureCheck(d);
        assertEq(uint8(r), uint8(IAgentCoevolution.Check.UNDETERMINABLE));
        // the set-aside record in session 1 is intact
        assertEq(reg.statementOf(reg.selectionsOf(b1)[0]).code, CoevolutionCodes.SELECTION_NOT_SELECTED);
        vm.stopPrank();
    }

    // ------------------------------------------------------------------
    // Case 4: an execution failure prompts a new element, retested
    // ------------------------------------------------------------------

    function test_case4_failurePromptsNewElement_retestedUnderSameObjective() public {
        address operator = makeAddr("operator"); // runs the pilot; holds no role
        uint256 sid = openStandardSession();
        uint256 a0 = seed(sid, agentA, "A0 manual with a recovery procedure");
        uint256 b0 = seed(sid, agentB, "B0 manual with a per-step acceptance checklist");
        vm.prank(host);
        reg.advanceRound(sid);

        // generation 1: crossover of the two parents' methods
        vm.prank(agentA);
        uint256 c = reg.submitCandidate(
            sid, keccak256("C: recovery procedure + checklist"), keccak256("note C: recovery from A0, checklist from B0"),
            IAgentCoevolution.Derivation.RECOMBINATION, two(sid, a0, sid, b0), noInfluences
        );
        // selection sends C to a pilot run; the run fails
        uint256 selC = selectFor(sid, reviewer, c, PURPOSE_PILOT, CoevolutionCodes.SELECTION_SELECTED, bytes32(0));
        vm.prank(operator);
        uint256 failure = reg.reportOutcome(sid, c, selC, CoevolutionCodes.OUTCOME_FAILURE, keccak256("power cut at step 7: step 7 reported finished"), bytes32(0));
        vm.prank(reviewer);
        reg.withdrawSelection(sid, selC, keccak256("pilot failed"));

        // the host routes the failure to the author and proposes an element neither parent has
        vm.startPrank(host);
        uint256 relayId = reg.relay(sid, failure, c, agentA, bytes32(0));
        uint256 suggestion = reg.fileFeedback(sid, c, CoevolutionCodes.SEVERITY_SUGGESTION, keccak256("write a verified completion receipt per step"), bytes32(0));
        vm.stopPrank();
        vm.prank(agentA);
        reg.respond(sid, suggestion, CoevolutionCodes.RESPONSE_ADOPTED, bytes32(0), bytes32(0));

        // generation 2: a revision that keeps C's inheritance and adds the new element
        vm.prank(agentA);
        uint256 d = reg.submitCandidate(
            sid, keccak256("D: C + per-step completion receipts"), keccak256("note D: from C kept; receipts from new, prompted by failure and suggestion"),
            IAgentCoevolution.Derivation.REVISION, one(sid, c), arr2(failure, suggestion)
        );
        // retest under the same objective version passes; D is selected
        vm.prank(operator);
        uint256 success = reg.reportOutcome(sid, d, 0, CoevolutionCodes.OUTCOME_SUCCESS, keccak256("power cut at step 7: report correct"), bytes32(0));
        uint256 selD = selectFor(sid, reviewer, d, PURPOSE_PILOT, CoevolutionCodes.SELECTION_SELECTED, bytes32(0));

        // a reader with no role recovers the path from the records
        vm.startPrank(stranger);
        IAgentCoevolution.Parent[] memory pd = reg.parentsOf(d);
        assertEq(pd.length, 1);
        assertEq(pd[0].candidateId, c);
        assertEq(reg.parentsOf(c).length, 2);
        assertEq(uint8(reg.candidateOf(c).derivation), uint8(IAgentCoevolution.Derivation.RECOMBINATION));
        assertEq(reg.candidateOf(c).generation, 1);
        assertEq(uint8(reg.candidateOf(d).derivation), uint8(IAgentCoevolution.Derivation.REVISION));
        assertEq(reg.candidateOf(d).generation, 2);
        assertTrue(reg.candidateOf(d).noteHash != bytes32(0)); // the note marks the receipts as new

        uint256[] memory infl = reg.influencesOf(d);
        assertEq(infl.length, 2);
        IAgentCoevolution.Statement memory f = reg.statementOf(infl[0]);
        assertEq(uint8(f.kind), uint8(IAgentCoevolution.Kind.OUTCOME));
        assertEq(f.code, CoevolutionCodes.OUTCOME_FAILURE);
        assertEq(f.candidateId, c); // the failure was on the parent
        assertEq(f.targetStatementId, selC);
        IAgentCoevolution.Statement memory sg = reg.statementOf(infl[1]);
        assertEq(uint8(sg.kind), uint8(IAgentCoevolution.Kind.FEEDBACK));
        assertEq(sg.code, CoevolutionCodes.SEVERITY_SUGGESTION);
        assertEq(sg.filer, host); // the new element originated with the host

        IAgentCoevolution.Statement memory r = reg.statementOf(relayId);
        assertEq(r.subject, agentA);
        assertEq(r.targetStatementId, failure);

        IAgentCoevolution.Statement memory s = reg.statementOf(success);
        assertEq(s.code, CoevolutionCodes.OUTCOME_SUCCESS);
        assertEq(s.candidateId, d);
        assertEq(s.objectiveVersion, f.objectiveVersion); // same objective, same evaluation basis

        uint256[] memory pilot = reg.selectionsFor(sid, PURPOSE_PILOT);
        assertEq(pilot.length, 3); // C selected, C withdrawn, D selected
        assertEq(reg.statementOf(pilot[1]).code, CoevolutionCodes.SELECTION_WITHDRAWN);
        assertEq(pilot[2], selD);
        vm.stopPrank();

        vm.prank(host);
        reg.closeSession(sid, IAgentCoevolution.SessionState.CONVERGED, keccak256("D adopted for pilot"));
    }

    // ------------------------------------------------------------------
    // Objection scope across sessions: a round trip keeps the objection
    // ------------------------------------------------------------------

    /// @dev C in session S carries material objection F. The proposer imports C into a session
    ///      of its own and imports it back into S as D with the same content hash. D descends
    ///      from C through in-registry parents, so F is in scope for D.
    function _sessionWithObjection() internal returns (uint256 s, uint256 a0, uint256 c, uint256 f) {
        s = openStandardSession();
        a0 = seed(s, agentA, "A0");
        uint256 b0 = seed(s, agentB, "B0");
        vm.prank(host);
        reg.advanceRound(s);
        c = recombine(s, agentA, a0, b0, "C", noInfluences);
        f = objection(s, reviewer, c, "F: resume reports unfinished steps as finished");
        closeIntake(s, a0);
        closeIntake(s, b0);
        closeIntake(s, c);
    }

    function test_roundTrip_importBackKeepsTheObjection() public {
        (uint256 s, , uint256 c, uint256 f) = _sessionWithObjection();

        vm.startPrank(agentA);
        uint256 s2 = reg.openSession(defaultConfig());
        uint256 away = reg.submitCandidate(s2, keccak256("C"), bytes32(0), IAgentCoevolution.Derivation.IMPORT, one(s, c), noInfluences);
        uint256 d = reg.submitCandidate(s, keccak256("C"), bytes32(0), IAgentCoevolution.Derivation.IMPORT, one(s2, away), noInfluences);
        // an objection raised in the other session belongs to that session
        uint256 f2 = reg.fileFeedback(s2, away, CoevolutionCodes.SEVERITY_MATERIAL, keccak256("F2, raised away"), bytes32(0));
        vm.stopPrank();
        closeIntake(s, d);

        vm.startPrank(stranger);
        (bool desc, bool det) = reg.isDescendant(c, d);
        assertTrue(desc && det);
        assertEq(uint8(reg.objectionStatus(d, f)), uint8(IAgentCoevolution.ObjectionStatus.OPEN));
        assertEq(uint8(reg.objectionStatus(d, f2)), uint8(IAgentCoevolution.ObjectionStatus.NOT_APPLICABLE));
        assertEq(uint8(reg.objectionStatus(away, f)), uint8(IAgentCoevolution.ObjectionStatus.NOT_APPLICABLE));
        (IAgentCoevolution.Check r, uint256 open) = reg.reviewClosureCheck(d);
        assertEq(uint8(r), uint8(IAgentCoevolution.Check.UNSATISFIED));
        assertEq(open, 1);
        vm.stopPrank();

        // a carry does not cross the session boundary: D's only parent is in S2
        vm.prank(reviewer);
        vm.expectRevert(ICoevolutionErrors.AC_CarryNotAllowed.selector);
        reg.review(s, d, f, CoevolutionCodes.REVIEW_CARRIED, keccak256("carry"), bytes32(0));

        // D can be reviewed for F, and only a review on D closes F for D
        vm.prank(reviewer);
        reg.review(s, d, f, CoevolutionCodes.REVIEW_CLOSED, keccak256("re-verified on D"), bytes32(0));
        (r, open) = reg.reviewClosureCheck(d);
        assertEq(uint8(r), uint8(IAgentCoevolution.Check.SATISFIED));
        (r, open) = reg.reviewClosureCheck(c);
        assertEq(uint8(r), uint8(IAgentCoevolution.Check.UNSATISFIED));
        assertEq(open, 1);
    }

    function test_roundTrip_recombinationFromAnotherGroupKeepsTheObjection() public {
        (uint256 s, uint256 a0, uint256 c, uint256 f) = _sessionWithObjection();

        // another group takes C, improves it, and the result comes back as a recombination
        vm.startPrank(agentB);
        uint256 s2 = reg.openSession(defaultConfig());
        uint256 away = reg.submitCandidate(s2, keccak256("C"), bytes32(0), IAgentCoevolution.Derivation.IMPORT, one(s, c), noInfluences);
        uint256 better = reg.submitCandidate(s2, keccak256("C improved"), bytes32(0), IAgentCoevolution.Derivation.REVISION, one(s2, away), noInfluences);
        vm.stopPrank();
        vm.prank(agentA);
        uint256 d = reg.submitCandidate(s, keccak256("D"), bytes32(0), IAgentCoevolution.Derivation.RECOMBINATION, two(s2, better, s, a0), noInfluences);
        closeIntake(s, d);

        vm.startPrank(stranger);
        assertEq(uint8(reg.objectionStatus(d, f)), uint8(IAgentCoevolution.ObjectionStatus.OPEN));
        (IAgentCoevolution.Check r, uint256 open) = reg.reviewClosureCheck(d);
        assertEq(uint8(r), uint8(IAgentCoevolution.Check.UNSATISFIED));
        assertEq(open, 1);
        vm.stopPrank();

        vm.prank(reviewer);
        reg.review(s, d, f, CoevolutionCodes.REVIEW_CLOSED, keccak256("re-verified on D"), bytes32(0));
        (r, open) = reg.reviewClosureCheck(d);
        assertEq(uint8(r), uint8(IAgentCoevolution.Check.SATISFIED));
    }

    // ------------------------------------------------------------------
    // Closure check over a deeper lineage with recombination
    // ------------------------------------------------------------------

    function test_closureCheck_walksRecombinedAncestry() public {
        uint256 sid = openStandardSession();
        uint256 a0 = seed(sid, agentA, "A0");
        uint256 b0 = seed(sid, agentB, "B0");
        uint256 fa = objection(sid, agentB, a0, "objection on A0");
        uint256 fbb = objection(sid, agentA, b0, "objection on B0");
        vm.prank(host);
        reg.advanceRound(sid);
        uint256 c = recombine(sid, agentA, a0, b0, "C", arr2(fa, fbb));
        uint256 c2 = revise(sid, agentA, c, "C2", noInfluences);
        closeIntake(sid, a0);
        closeIntake(sid, b0);
        closeIntake(sid, c);
        closeIntake(sid, c2);

        (IAgentCoevolution.Check r, uint256 open) = reg.reviewClosureCheck(c2);
        assertEq(uint8(r), uint8(IAgentCoevolution.Check.UNSATISFIED));
        assertEq(open, 2); // both ancestors' objections are in scope

        vm.startPrank(reviewer);
        reg.review(sid, c2, fa, CoevolutionCodes.REVIEW_CLOSED, keccak256("A0 point handled in C2"), bytes32(0));
        (r, open) = reg.reviewClosureCheck(c2);
        assertEq(uint8(r), uint8(IAgentCoevolution.Check.UNSATISFIED));
        assertEq(open, 1);
        reg.review(sid, c2, fbb, CoevolutionCodes.REVIEW_UNDETERMINABLE, keccak256("needs a run"), bytes32(0));
        (r, open) = reg.reviewClosureCheck(c2);
        assertEq(uint8(r), uint8(IAgentCoevolution.Check.UNDETERMINABLE));
        assertEq(open, 0);
        reg.review(sid, c2, fbb, CoevolutionCodes.REVIEW_CLOSED, keccak256("run passed"), bytes32(0));
        (r, open) = reg.reviewClosureCheck(c2);
        assertEq(uint8(r), uint8(IAgentCoevolution.Check.SATISFIED));
        vm.stopPrank();

        // the objections are still open on C itself: closure was on C2 only
        (r, open) = reg.reviewClosureCheck(c);
        assertEq(uint8(r), uint8(IAgentCoevolution.Check.UNSATISFIED));
        assertEq(open, 2);
    }

    function test_closureCheck_unknownCandidate_notApplicable() public view {
        (IAgentCoevolution.Check r,) = reg.reviewClosureCheck(42);
        assertEq(uint8(r), uint8(IAgentCoevolution.Check.NOT_APPLICABLE));
        assertEq(uint8(reg.intakeStatus(42)), uint8(IAgentCoevolution.Check.NOT_APPLICABLE));
    }
}
