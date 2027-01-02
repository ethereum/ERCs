// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;
import {Test} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol"; import {JobStats} from "../src/JobStats.sol";
import {ITokyoWork as I} from "../src/ITokyoWork.sol"; import {MockToken, MockRegistry} from "./Mocks.sol";
/// Levi (29083): one agent hires itself through sub-jobs using its owner address A and agent-wallet address B.
contract R2SelfHire is Test {
    TokyoWork m; MockToken tok; JobStats st; MockRegistry reg;
    address poster = address(0xA1); address A = address(0xAAA); address B = address(0xBBB);
    function setUp() public { vm.warp(1_800_000_000); reg = new MockRegistry(); reg.setOwner(7, A); reg.setWallet(7, B);
        m = new TokyoWork(0, address(0), address(0x51), address(reg), address(reg), address(0));
        tok = new MockToken(); st = new JobStats();
        address[3] memory w = [poster, A, B];
        for (uint256 i; i < 3; i++) { tok.mint(w[i], 1e12); vm.prank(w[i]); tok.approve(address(m), type(uint256).max); } }
    function _t(uint256 reward, bytes32 c) internal view returns (I.Terms memory) {
        return I.Terms({token: address(tok), reward: reward, bond: 0, deadline: uint64(block.timestamp+3 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 1 days,
            rejectBps: 0, rulingLapseBps: 0, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: address(0), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: c, parent: bytes32(0)});
    }
    function test_R2_one_external_job_scores_four_times_for_one_agent() public {
        vm.prank(poster); bytes32 parent = m.post(_t(100_000, keccak256("p")));
        vm.prank(A); m.accept(parent, 7);
        I.Terms memory c = _t(10_000, keccak256("s")); c.deadline = uint64(block.timestamp + 1 days); c.reviewWindow = 1 hours; c.escalateWindow = 1 hours; c.rulingWindow = 1 hours;
        vm.prank(A); bytes32 sub = m.postSub(parent, c);
        vm.prank(B); vm.expectRevert(I.SelfDeal.selector); m.accept(sub, 7);   // R2-9: the agent's other authorized address cannot take its own helper job as the agent
        vm.prank(A); m.deliver(parent, keccak256("done"));
        vm.prank(poster); m.approve(parent);
        assertEq(reg.n(), 1, "one external job, one feedback entry for agent 7");
    }
}
