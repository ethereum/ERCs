// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.28;

import {CoevolutionBase} from "./Base.t.sol";
import {AgentCoevolutionRegistry} from "../contracts/AgentCoevolutionRegistry.sol";
import {IAgentCoevolution, CoevolutionRoles, CoevolutionCodes} from "../contracts/IAgentCoevolution.sol";

/// @dev Blind first round profile: round-0 seeds go through commit and reveal.
contract BlindFirstRoundTest is CoevolutionBase {
    uint48 internal commitDeadline;
    uint48 internal revealDeadline;

    function blindConfig() internal view returns (IAgentCoevolution.SessionConfig memory c) {
        c = defaultConfig();
        c.blindFirstRound = true;
        c.commitDeadline = uint48(vm.getBlockTimestamp() + 1 hours);
        c.revealDeadline = uint48(vm.getBlockTimestamp() + 2 hours);
    }

    function commitmentFor(uint256 sid, address who, bytes32 content, bytes32 salt) internal pure returns (bytes32) {
        return keccak256(abi.encode(sid, who, content, salt));
    }

    function test_config_validation() public {
        IAgentCoevolution.SessionConfig memory c = blindConfig();
        c.commitDeadline = uint48(vm.getBlockTimestamp()); // not in the future
        vm.expectRevert(AgentCoevolutionRegistry.AC_InvalidConfig.selector);
        reg.openSession(c);
        c = blindConfig();
        c.revealDeadline = c.commitDeadline; // reveal must follow commit
        vm.expectRevert(AgentCoevolutionRegistry.AC_InvalidConfig.selector);
        reg.openSession(c);
    }

    function test_blind_fullFlow() public {
        uint256 sid = openStandardSession(blindConfig());
        bytes32 contentA = keccak256("A0 blind draft");
        bytes32 contentB = keccak256("B0 blind draft");
        bytes32 saltA = keccak256("saltA");
        bytes32 saltB = keccak256("saltB");

        // plain seeds are blocked while the blind round is active
        vm.prank(agentA);
        vm.expectRevert(AgentCoevolutionRegistry.AC_BlindRoundActive.selector);
        reg.submitCandidate(sid, contentA, bytes32(0), IAgentCoevolution.Derivation.SEED, noParents, noInfluences);

        vm.prank(agentA);
        reg.commitSeed(sid, commitmentFor(sid, agentA, contentA, saltA));
        vm.prank(agentB);
        reg.commitSeed(sid, commitmentFor(sid, agentB, contentB, saltB));
        (bytes32 cm, IAgentCoevolution.CommitState st) = reg.commitmentOf(sid, agentA);
        assertEq(cm, commitmentFor(sid, agentA, contentA, saltA));
        assertEq(uint8(st), uint8(IAgentCoevolution.CommitState.COMMITTED));

        // one commitment per participant
        vm.prank(agentA);
        vm.expectRevert(AgentCoevolutionRegistry.AC_AlreadyCommitted.selector);
        reg.commitSeed(sid, keccak256("again"));

        // no reveal before the commit window closes; no round advance either
        vm.prank(agentA);
        vm.expectRevert(AgentCoevolutionRegistry.AC_CommitWindowClosed.selector);
        reg.revealSeed(sid, contentA, saltA, bytes32(0));
        vm.prank(host);
        vm.expectRevert(AgentCoevolutionRegistry.AC_RevealsPending.selector);
        reg.advanceRound(sid);

        vm.warp(vm.getBlockTimestamp() + 1 hours);
        // late commitments are refused
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(AgentCoevolutionRegistry.AC_NotAuthorised.selector, CoevolutionRoles.PROPOSE));
        reg.commitSeed(sid, keccak256("late"));
        vm.prank(host);
        reg.grantRoles(sid, stranger, CoevolutionRoles.PROPOSE);
        vm.prank(stranger);
        vm.expectRevert(AgentCoevolutionRegistry.AC_CommitWindowClosed.selector);
        reg.commitSeed(sid, keccak256("late"));

        // wrong salt / wrong content do not open the commitment
        vm.prank(agentA);
        vm.expectRevert(AgentCoevolutionRegistry.AC_CommitmentMismatch.selector);
        reg.revealSeed(sid, contentA, keccak256("wrong salt"), bytes32(0));
        vm.prank(agentA);
        vm.expectRevert(AgentCoevolutionRegistry.AC_CommitmentMismatch.selector);
        reg.revealSeed(sid, keccak256("edited after seeing B"), saltA, bytes32(0));

        vm.prank(agentA);
        uint256 a0 = reg.revealSeed(sid, contentA, saltA, keccak256("note"));
        assertEq(reg.candidateOf(a0).contentHash, contentA);
        assertEq(reg.candidateOf(a0).round, 0);
        assertEq(uint8(reg.candidateOf(a0).derivation), uint8(IAgentCoevolution.Derivation.SEED));
        (, st) = reg.commitmentOf(sid, agentA);
        assertEq(uint8(st), uint8(IAgentCoevolution.CommitState.REVEALED));

        vm.prank(agentA);
        vm.expectRevert(AgentCoevolutionRegistry.AC_NothingToReveal.selector);
        reg.revealSeed(sid, contentA, saltA, bytes32(0));

        // B has not revealed: the round cannot advance yet
        vm.prank(host);
        vm.expectRevert(AgentCoevolutionRegistry.AC_RevealsPending.selector);
        reg.advanceRound(sid);

        vm.prank(agentB);
        reg.revealSeed(sid, contentB, saltB, bytes32(0));
        vm.prank(host);
        reg.advanceRound(sid);
        assertEq(reg.sessionOf(sid).round, 1);

        // from round 1 the usual cross-review applies; seeds are allowed again for late joiners
        vm.prank(stranger);
        reg.submitCandidate(sid, keccak256("late joiner seed"), bytes32(0), IAgentCoevolution.Derivation.SEED, noParents, noInfluences);
        vm.prank(agentA);
        vm.expectRevert(AgentCoevolutionRegistry.AC_BlindRoundActive.selector);
        reg.commitSeed(sid, keccak256("x"));
    }

    function test_blind_forfeitUnlocksTheSession() public {
        uint256 sid = openStandardSession(blindConfig());
        bytes32 contentA = keccak256("A0");
        bytes32 saltA = keccak256("s");
        vm.prank(agentA);
        reg.commitSeed(sid, commitmentFor(sid, agentA, contentA, saltA));
        vm.prank(agentB);
        reg.commitSeed(sid, commitmentFor(sid, agentB, keccak256("B0"), keccak256("t")));

        vm.warp(vm.getBlockTimestamp() + 1 hours);
        vm.prank(agentA);
        reg.revealSeed(sid, contentA, saltA, bytes32(0));

        // B goes silent; before the reveal deadline nobody can forfeit it
        vm.expectRevert(AgentCoevolutionRegistry.AC_RevealWindowClosed.selector);
        reg.forfeitCommitment(sid, agentB);

        vm.warp(vm.getBlockTimestamp() + 1 hours);
        vm.prank(agentB);
        vm.expectRevert(AgentCoevolutionRegistry.AC_RevealWindowClosed.selector);
        reg.revealSeed(sid, keccak256("B0"), keccak256("t"), bytes32(0));

        vm.prank(stranger); // anyone may record the forfeiture
        reg.forfeitCommitment(sid, agentB);
        (, IAgentCoevolution.CommitState st) = reg.commitmentOf(sid, agentB);
        assertEq(uint8(st), uint8(IAgentCoevolution.CommitState.FORFEITED));
        vm.expectRevert(AgentCoevolutionRegistry.AC_NothingToReveal.selector);
        reg.forfeitCommitment(sid, agentB);

        vm.prank(host);
        reg.advanceRound(sid);
        assertEq(reg.sessionOf(sid).round, 1);
    }

    function test_blind_advanceAfterDeadlineWithoutCommitments() public {
        uint256 sid = openStandardSession(blindConfig());
        vm.prank(host);
        vm.expectRevert(AgentCoevolutionRegistry.AC_RevealsPending.selector);
        reg.advanceRound(sid);
        vm.warp(vm.getBlockTimestamp() + 1 hours);
        vm.prank(host);
        reg.advanceRound(sid); // nobody committed; the host moves on
        assertEq(reg.sessionOf(sid).round, 1);
    }

    function test_nonBlind_commitRefused() public {
        uint256 sid = openStandardSession();
        vm.prank(agentA);
        vm.expectRevert(AgentCoevolutionRegistry.AC_BlindRoundActive.selector);
        reg.commitSeed(sid, keccak256("c"));
    }

    /// @dev The commitment binds session, participant, content and salt: any change is a mismatch.
    function testFuzz_commitmentBinding(bytes32 content, bytes32 salt, bytes32 otherSalt) public {
        vm.assume(content != bytes32(0));
        vm.assume(salt != otherSalt);
        uint256 sid = openStandardSession(blindConfig());
        vm.prank(agentA);
        reg.commitSeed(sid, commitmentFor(sid, agentA, content, salt));
        vm.warp(vm.getBlockTimestamp() + 1 hours);
        vm.prank(agentA);
        vm.expectRevert(AgentCoevolutionRegistry.AC_CommitmentMismatch.selector);
        reg.revealSeed(sid, content, otherSalt, bytes32(0));
        vm.prank(agentB); // another participant cannot open A's commitment
        vm.expectRevert(AgentCoevolutionRegistry.AC_NothingToReveal.selector);
        reg.revealSeed(sid, content, salt, bytes32(0));
        vm.prank(agentA);
        uint256 id = reg.revealSeed(sid, content, salt, bytes32(0));
        assertEq(reg.candidateOf(id).contentHash, content);
    }
}
