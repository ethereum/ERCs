// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test, Vm} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {ITokyoWork as I} from "../src/ITokyoWork.sol";
import {JobStats} from "../src/JobStats.sol";
import {MockToken, MockRegistry} from "./Mocks.sol";

/// A silent poster pays the worker only the share the terms name (`silenceBps`), never less than half.
/// Reported from a live board: a delivery that cannot be read, left unanswered, paid in full.
contract SilenceBpsTest is Test {
    TokyoWork m; MockToken tok; MockRegistry reg;
    address poster = address(0xA11CE); address worker = address(0xB0B); address sink = address(0x51);

    function setUp() public {
        vm.warp(1_800_000_000);
        reg = new MockRegistry(); reg.setOwner(5, worker);
        m = new TokyoWork(0, address(0), sink, address(reg), address(reg), address(0));
        tok = new MockToken();
        address[2] memory who = [poster, worker];
        for (uint256 i; i < 2; i++) { tok.mint(who[i], 1_000_000e6); vm.prank(who[i]); tok.approve(address(m), type(uint256).max); }
    }

    function _terms(uint16 silence) internal view returns (I.Terms memory) {
        return I.Terms({token: address(tok), reward: 1000e6, bond: 100e6, deadline: uint64(block.timestamp + 30 days), reviewWindow: 72 hours, escalateWindow: 48 hours, rulingWindow: 7 days,
            rejectBps: 1000, rulingLapseBps: 10_000, forfeitToPosterBps: 5000, silenceBps: silence, arbiter: address(0), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: keccak256("t"), parent: bytes32(0)});
    }

    function _delivered(uint16 silence) internal returns (bytes32 id) {
        vm.prank(poster); id = m.post(_terms(silence));
        vm.prank(worker); m.accept(id, 5);
        vm.prank(worker); m.deliver(id, keccak256("w"));
    }

    function test_silence_pays_the_named_share_and_returns_the_rest() public {
        uint256 p0 = tok.balanceOf(poster); uint256 w0 = tok.balanceOf(worker);
        bytes32 id = _delivered(6000);
        vm.warp(block.timestamp + 72 hours);
        vm.prank(worker); m.claimAfterSilence(id);   // v0.7.1: below 10000 bps the worker alone may claim for the first grace period
        assertEq(tok.balanceOf(worker) - w0, 600e6, "worker: 60% of the reward, bond back");   // reward share 600 + bond 100 back, bond was locked: net +600
        assertEq(p0 - tok.balanceOf(poster), 600e6, "poster paid 600 net, 400 came back");
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Rejected), "a partial payment is not Paid");
        assertEq(uint8(m.outcomeOf(id)), uint8(I.Outcome.Silence));
        assertEq(m.workerBpsOf(id), 6000);
        assertEq(tok.balanceOf(address(m)), 0);
    }

    function test_silence_at_ten_thousand_still_pays_in_full() public {
        uint256 w0 = tok.balanceOf(worker);
        bytes32 id = _delivered(10_000);
        vm.warp(block.timestamp + 72 hours);
        vm.prank(worker); m.claimAfterSilence(id);   // v0.7.1: below 10000 bps the worker alone may claim for the first grace period
        assertEq(tok.balanceOf(worker) - w0, 1000e6);
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Paid));
        assertEq(m.workerBpsOf(id), 10_000);
    }

    function test_silence_below_half_or_above_all_is_refused_at_posting() public {
        I.Terms memory t = _terms(4999);
        vm.prank(poster); vm.expectRevert(abi.encodeWithSignature("BadTerms()")); m.post(t);
        t.silenceBps = 0;
        vm.prank(poster); vm.expectRevert(abi.encodeWithSignature("BadTerms()")); m.post(t);
        t.silenceBps = 10_001;
        vm.prank(poster); vm.expectRevert(abi.encodeWithSignature("BadTerms()")); m.post(t);
        t.silenceBps = 5000;
        vm.prank(poster); m.post(t);   // the floor itself is allowed
    }

    function test_the_poster_can_still_approve_in_full_before_the_window_ends() public {
        uint256 w0 = tok.balanceOf(worker);
        bytes32 id = _delivered(5000);
        vm.prank(poster); m.approve(id);
        assertEq(tok.balanceOf(worker) - w0, 1000e6, "approval is always in full");
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Paid));
    }

    function test_silence_cannot_be_claimed_early() public {
        bytes32 id = _delivered(5000);
        vm.warp(block.timestamp + 72 hours - 1);
        vm.expectRevert(abi.encodeWithSignature("TooEarly()")); m.claimAfterSilence(id);
    }

    function testFuzz_every_silence_split_adds_up(uint16 raw) public {
        uint16 s = uint16(bound(raw, 5000, 10_000));
        bytes32 id = _delivered(s);
        vm.warp(block.timestamp + 72 hours);
        vm.prank(worker); m.claimAfterSilence(id);   // v0.7.1: below 10000 bps the worker alone may claim for the first grace period
        assertEq(tok.balanceOf(address(m)), 0, "nothing stays in the market");
        assertEq(m.workerBpsOf(id), s);
    }

    function test_the_terms_event_carries_the_share() public {
        I.Terms memory t = _terms(7500);
        vm.recordLogs();
        vm.prank(poster); m.post(t);
        Vm.Log[] memory l = vm.getRecordedLogs();
        bool seen;
        for (uint256 i; i < l.length; i++) {
            if (l[i].topics[0] == keccak256("JobTerms(bytes32,address,address,address,uint64,uint32,uint32,uint32,uint16,uint16,uint16,uint16)")) {
                (,,,,,,,,,, uint16 sil) = abi.decode(l[i].data, (address, address, address, uint64, uint32, uint32, uint32, uint16, uint16, uint16, uint16));
                assertEq(sil, 7500); seen = true;
            }
        }
        assertTrue(seen);
    }

    function test_a_partial_silence_payment_counts_as_silence_not_as_a_ruling_split() public {
        JobStats st = new JobStats();
        bytes32 id = _delivered(6000);
        vm.warp(block.timestamp + 72 hours);
        vm.prank(worker); m.claimAfterSilence(id);   // v0.7.1: below 10000 bps the worker alone may claim for the first grace period
        st.record(m, id);
        JobStats.Stats memory x = st.statsOf(address(m), worker);
        assertEq(x.silence, 1, "counted as silence");
        assertEq(x.split, 0, "not a split");
        assertEq(x.paid, 0);
        assertEq(x.counterparties, 1, "the poster did pay part of it");
        assertEq(st.paidVolume(address(m), worker, address(tok)), 600e6, "volume is the share actually paid");
    }
}
