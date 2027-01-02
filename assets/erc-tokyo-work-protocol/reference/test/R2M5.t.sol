// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;
import {TokyoWork} from "../src/TokyoWork.sol";
import {JobStats} from "../src/JobStats.sol";
import {ITokyoWork as I} from "../src/ITokyoWork.sol";
import {MockToken, MockRegistry} from "./Mocks.sol";
import {Test} from "forge-std/Test.sol";

/// ApeBucket (medium report, M5): a job the poster rejected, where the terms still paid the worker in full (rejectBps 10000, or a lapsed ruling at 10000),
/// was counted as `paid` in JobStats and written to ERC-8004 as +100 'paid'. Now it is `split` in JobStats and writes no feedback.
contract R2M5Test is Test {
    TokyoWork m; MockToken tok; MockRegistry reg; JobStats st;
    address P = address(0xA1); address W = address(0xB0B); address sink = address(0x51);
    function setUp() public {
        vm.warp(1_800_000_000); reg = new MockRegistry(); st = new JobStats();
        m = new TokyoWork(0, address(0), sink, address(reg), address(reg), address(0));
        tok = new MockToken(); reg.setOwner(1, W);
        tok.mint(P, 1e12); tok.mint(W, 1e12);
        vm.prank(P); tok.approve(address(m), type(uint256).max); vm.prank(W); tok.approve(address(m), type(uint256).max);
    }
    function _terms(uint16 rejectBps, uint16 lapseBps, address arb) internal view returns (I.Terms memory) {
        return I.Terms({token: address(tok), reward: 500e6, bond: 0, deadline: uint64(block.timestamp + 3 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 1 days,
            rejectBps: rejectBps, rulingLapseBps: lapseBps, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: arb, admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: bytes32(0), parent: bytes32(0)});
    }
    function _deliver(I.Terms memory t) internal returns (bytes32 id) {
        vm.prank(P); id = m.post(t); vm.prank(W); m.accept(id, 1); vm.prank(W); m.deliver(id, keccak256("junk"));
    }
    function test_standing_rejection_paid_in_full_is_split_and_writes_no_reputation() public {
        bytes32 id = _deliver(_terms(10_000, 0, address(0)));
        vm.prank(P); m.reject(id, keccak256("junk")); m.settleRejection(id);
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Paid));
        assertEq(reg.n(), 0, "no reputation is written for a rejection that stood");
        st.record(m, id);
        JobStats.Stats memory s = st.statsOf(address(m), W);
        assertEq(s.paid, 0); assertEq(s.split, 1); assertEq(s.counterparties, 0);   // v0.7.2: a rejection that stood is not a counterparty
    }
    function test_lapsed_ruling_paid_in_full_is_split_and_writes_no_reputation() public {
        bytes32 id = _deliver(_terms(0, 10_000, address(0xA2B)));
        vm.prank(P); m.reject(id, keccak256("r")); vm.prank(W); m.dispute(id); vm.warp(block.timestamp + 1 days); m.settleLapsedRuling(id);
        assertEq(reg.n(), 0);
        st.record(m, id);
        assertEq(st.statsOf(address(m), W).paid, 0); assertEq(st.statsOf(address(m), W).split, 1);
    }
    function test_approved_job_still_counts_paid_and_writes_plus_100() public {
        bytes32 id = _deliver(_terms(0, 0, address(0)));
        vm.prank(P); m.approve(id);
        assertEq(reg.n(), 1); (, int128 v, string memory tag,) = reg.log(0);
        assertEq(int256(v), 100); assertEq(tag, "paid");
        st.record(m, id);
        assertEq(st.statsOf(address(m), W).paid, 1);
    }
}
