// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;
import {Test} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {ITokyoWork as I} from "../src/ITokyoWork.sol";
import {SplitWorker} from "../src/SplitWorker.sol";
import {PanelArbiter} from "../src/PanelArbiter.sol";
import {MockToken} from "./Mocks.sol";

contract V7CTest is Test {
    function test_V7C1_unjoined_listed_member_rules_on_team_job_and_is_paid_share() public {
        vm.warp(1_800_000_000);
        MockToken tok = new MockToken();
        TokyoWork m = new TokyoWork(0, address(0), address(0x51), address(0), address(0), address(0));
        address poster = address(0xA1);
        address workerA = address(0xB1);
        address panelist = address(0xC1); // listed in the team, never joins
        address v2 = address(0xC2);
        address v3 = address(0xC3);

        address[] memory pm = new address[](3); pm[0] = panelist; pm[1] = v2; pm[2] = v3;
        PanelArbiter pan = new PanelArbiter(m, pm, 2);

        address[] memory mem = new address[](2); mem[0] = workerA; mem[1] = panelist;
        uint16[] memory sh = new uint16[](2); sh[0] = 5000; sh[1] = 5000;
        SplitWorker team = new SplitWorker(m, mem, sh);
        vm.prank(workerA); team.join();
        assertTrue(team.isListed(panelist));
        assertFalse(team.isMember(panelist), "panelist never consented / joined");

        tok.mint(poster, 1e12);
        vm.prank(poster); tok.approve(address(m), type(uint256).max);
        I.Terms memory t = I.Terms({token: address(tok), reward: 100e6, bond: 0,
            deadline: uint64(block.timestamp + 5 days), reviewWindow: 1 days, escalateWindow: 1 days,
            rulingWindow: 3 days, rejectBps: 0, rulingLapseBps: 5000, forfeitToPosterBps: 0,
            silenceBps: 10_000, arbiter: address(pan), admitter: address(0), reservedFor: address(0),
            reservedUntil: 0, contentHash: bytes32(0), parent: bytes32(0)});
        vm.prank(poster); bytes32 id = m.post(t);
        // v0.7.1 fix: the team cannot accept while a listed member has not joined.
        vm.prank(workerA); vm.expectRevert(SplitWorker.NotAllJoined.selector); team.accept(id, 0);
        vm.prank(panelist); team.join();
        assertTrue(team.isMember(panelist));
        vm.prank(workerA); team.accept(id, 0);
        vm.prank(workerA); team.deliver(id, keccak256("w"));
        vm.prank(poster); m.reject(id, keccak256("no"));
        vm.prank(workerA); team.dispute(id);

        // Every person with a share is a member, so the conflicted panelist is excluded from ruling on their own team.
        vm.prank(panelist); vm.expectRevert(); pan.vote(id, true);
        assertEq(pan.yes(id), 0, "conflicted vote must not count");
        vm.prank(v2); pan.vote(id, true);
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Disputed), "one clean vote is below the 2-of-3 threshold");
        vm.prank(v3); pan.vote(id, true);
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Paid), "two clean votes pay the worker");
    }
}
