// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {PanelArbiter} from "../src/PanelArbiter.sol";
import {ITokyoWork as I, ITokyoWorkAwards, ITokyoWorkSubJobs, ITokyoWorkReputation} from "../src/ITokyoWork.sol";
import {MockToken, ReenterToken, MockRegistry, MockTender, NoReturnToken} from "./Mocks.sol";

contract TokyoWorkTest is Test {
    TokyoWork m; MockToken tok; MockRegistry reg;
    address poster = address(0xA11CE); address worker = address(0xB0B); address arb = address(0xA2B); address feeTo = address(0xFEE); address sink = address(0x51);
    uint256 constant R = 1000e6; uint256 constant B = 100e6;
    bytes32 constant H = keccak256("work"); bytes32 constant WHY = keccak256("why");

    function setUp() public {
        vm.warp(1_800_000_000);
        reg = new MockRegistry();
        m = new TokyoWork(500, feeTo, sink, address(reg), address(reg), address(0));
        tok = new MockToken();
        _fund(poster, address(tok)); _fund(worker, address(tok));
    }

    function _fund(address who, address t) internal {
        MockToken(t).mint(who, 1_000_000e6);
        vm.prank(who); MockToken(t).approve(address(m), type(uint256).max);
    }
    function _terms(address token, address arbiter) internal view returns (I.Terms memory t) {
        t = I.Terms({token: token, reward: R, bond: B, deadline: uint64(block.timestamp + 3 days), reviewWindow: 72 hours, escalateWindow: 48 hours, rulingWindow: 7 days,
            rejectBps: 1000, rulingLapseBps: 10_000, forfeitToPosterBps: 5000, silenceBps: 10_000, arbiter: arbiter, admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: keccak256("text"), parent: bytes32(0)});
    }
    function _post(address arbiter) internal returns (bytes32 id) { vm.prank(poster); id = m.post(_terms(address(tok), arbiter)); }
    function _active(address arbiter) internal returns (bytes32 id) { id = _post(arbiter); vm.prank(worker); m.accept(id, 0); }
    function _delivered(address arbiter) internal returns (bytes32 id) { id = _active(arbiter); vm.prank(worker); m.deliver(id, H); }
    function _rejected(address arbiter) internal returns (bytes32 id) { id = _delivered(arbiter); vm.prank(poster); m.reject(id, WHY); }
    function _disputed() internal returns (bytes32 id) { id = _rejected(arb); vm.prank(worker); m.dispute(id); }
    function _solvent(address t) internal view { assertGe(MockToken(t).balanceOf(address(m)), m.owed(t), "market owes more than it holds"); }

    // ------------------------------------------------------------ happy path and money
    function test_post_takes_reward_plus_fee_and_id_is_deterministic() public {
        bytes32 expect = keccak256(abi.encode(block.chainid, address(m), poster, uint256(0)));
        bytes32 id = _post(arb);
        assertEq(id, expect);
        assertEq(tok.balanceOf(feeTo), R * 500 / 10_000);
        assertEq(tok.balanceOf(address(m)), R);
        assertEq(m.owed(address(tok)), R);
        assertEq(m.count(), 1); assertEq(m.idAt(0), id);
    }

    function test_approve_pays_reward_and_bond() public {
        bytes32 id = _delivered(arb); uint256 w0 = tok.balanceOf(worker);
        vm.prank(poster); m.approve(id);
        assertEq(tok.balanceOf(worker), w0 + R + B);
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Paid));
        assertEq(m.owed(address(tok)), 0); _solvent(address(tok));
    }

    function test_settled_event_is_the_public_record() public {
        bytes32 id = _delivered(arb);
        vm.expectEmit(true, true, true, true, address(m));
        emit I.JobSettled(id, poster, worker, address(tok), I.Outcome.Approved, R + B, 0, 0);
        vm.prank(poster); m.approve(id);
    }

    function test_silence_pays_worker_after_review_window_by_anyone() public {
        bytes32 id = _delivered(arb);
        vm.expectRevert(I.TooEarly.selector); m.claimAfterSilence(id);
        vm.warp(block.timestamp + 72 hours);
        m.claimAfterSilence(id);
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Paid));
    }

    function test_only_poster_approves_only_worker_delivers() public {
        bytes32 id = _active(arb);
        vm.prank(poster); vm.expectRevert(I.NotWorker.selector); m.deliver(id, H);
        vm.prank(worker); m.deliver(id, H);
        vm.prank(worker); vm.expectRevert(I.NotPoster.selector); m.approve(id);
    }

    function test_self_deal_and_zero_deliverable_blocked() public {
        bytes32 id = _post(arb);
        vm.prank(poster); vm.expectRevert(I.SelfDeal.selector); m.accept(id, 0);
        vm.prank(worker); m.accept(id, 0);
        vm.prank(worker); vm.expectRevert(I.ZeroDeliverable.selector); m.deliver(id, bytes32(0));
    }

    function test_bad_terms_rejected() public {
        I.Terms memory t = _terms(address(tok), arb);
        t.reward = 0; vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.post(t);
        t = _terms(address(tok), arb); t.bond = R + 1; vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.post(t);
        t = _terms(address(tok), arb); t.deadline = uint64(block.timestamp + 10 minutes); vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.post(t);
        t = _terms(address(tok), arb); t.reviewWindow = 10; vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.post(t);
        t = _terms(address(tok), arb); t.rejectBps = 10_001; vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.post(t);
        t = _terms(address(tok), poster); vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.post(t);
        t = _terms(address(0x1234), arb); vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.post(t);   // no code
    }

    // ------------------------------------------------------------ rejection and dispute
    function test_reject_needs_reason_and_must_be_inside_window() public {
        bytes32 id = _delivered(arb);
        vm.prank(poster); vm.expectRevert(I.NoReason.selector); m.reject(id, bytes32(0));
        vm.warp(block.timestamp + 72 hours);
        vm.prank(poster); vm.expectRevert(I.TooLate.selector); m.reject(id, WHY);
    }

    function test_rejection_stands_when_worker_does_not_dispute() public {
        bytes32 id = _rejected(arb); uint256 w0 = tok.balanceOf(worker); uint256 p0 = tok.balanceOf(poster);
        vm.expectRevert(I.TooEarly.selector); m.settleRejection(id);
        vm.warp(block.timestamp + 48 hours);
        m.settleRejection(id);
        assertEq(tok.balanceOf(worker), w0 + B + R / 10);       // bond back + rejectBps (10%)
        assertEq(tok.balanceOf(poster), p0 + R - R / 10);
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Rejected));
        _solvent(address(tok));
    }

    function test_dispute_window_is_enforced() public {
        bytes32 id = _rejected(arb);
        vm.warp(block.timestamp + 48 hours);
        vm.prank(worker); vm.expectRevert(I.TooLate.selector); m.dispute(id);
    }

    function test_arbiter_rules_for_worker() public {
        bytes32 id = _disputed(); uint256 w0 = tok.balanceOf(worker);
        vm.prank(arb); m.resolve(id, 10_000);
        assertEq(tok.balanceOf(worker), w0 + R + B);
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Paid));
    }

    function test_arbiter_split_ruling() public {
        bytes32 id = _disputed(); uint256 w0 = tok.balanceOf(worker); uint256 p0 = tok.balanceOf(poster);
        vm.prank(arb); m.resolve(id, 2500);
        assertEq(tok.balanceOf(worker), w0 + B + R / 4);
        assertEq(tok.balanceOf(poster), p0 + R * 3 / 4);
        _solvent(address(tok));
    }

    function test_only_arbiter_rules_and_only_inside_window() public {
        bytes32 id = _disputed();
        vm.prank(poster); vm.expectRevert(I.NotArbiter.selector); m.resolve(id, 0);
        vm.prank(arb); vm.expectRevert(I.BadTerms.selector); m.resolve(id, 10_001);
        vm.warp(block.timestamp + 7 days);
        vm.prank(arb); vm.expectRevert(I.TooLate.selector); m.resolve(id, 0);
    }

    function test_silent_arbiter_cannot_stall_funds_lapse_pays_per_terms() public {
        bytes32 id = _disputed();
        vm.expectRevert(I.TooEarly.selector); m.settleLapsedRuling(id);
        vm.warp(block.timestamp + 7 days);
        uint256 w0 = tok.balanceOf(worker);
        m.settleLapsedRuling(id);
        assertEq(tok.balanceOf(worker), w0 + R + B);              // rulingLapseBps = 10000
        assertEq(m.owed(address(tok)), 0);
    }

    function test_no_arbiter_means_no_dispute_and_rejection_settles_at_once() public {
        bytes32 id = _rejected(address(0));
        vm.prank(worker); vm.expectRevert(I.NoDisputePath.selector); m.dispute(id);
        (uint64 at, bytes4 sel) = m.nextTimeout(id);
        assertEq(sel, m.settleRejection.selector); assertLe(at, block.timestamp);
        m.settleRejection(id);
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Rejected));
    }

    function test_panel_arbiter_binding_two_of_three() public {
        address[] memory ms = new address[](3); ms[0] = address(0x91); ms[1] = address(0x92); ms[2] = address(0x93);
        PanelArbiter pa = new PanelArbiter(m, ms, 2);
        bytes32 id = _rejected(address(pa)); vm.prank(worker); m.dispute(id);
        vm.prank(ms[0]); pa.vote(id, true);
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Disputed));
        vm.prank(ms[0]); vm.expectRevert(PanelArbiter.AlreadyVoted.selector); pa.vote(id, true);
        vm.prank(address(0x99)); vm.expectRevert(PanelArbiter.NotMember.selector); pa.vote(id, true);
        vm.prank(ms[1]); pa.vote(id, false); vm.prank(ms[2]); pa.vote(id, false);   // 2 no: rejection upheld
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Rejected));
        assertEq(tok.balanceOf(address(m)), 0);
    }

    // ------------------------------------------------------------ expiry, cancel, stuck funds
    function test_open_job_expires_and_refunds_reward_but_not_fee() public {
        bytes32 id = _post(arb); uint256 p0 = tok.balanceOf(poster);
        vm.expectRevert(I.TooEarly.selector); m.expire(id);
        vm.warp(block.timestamp + 3 days + 1);
        m.expire(id);
        assertEq(tok.balanceOf(poster), p0 + R);
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Refunded));
    }

    function test_abandoned_job_forfeits_bond_split_poster_and_sink() public {
        bytes32 id = _active(arb); uint256 p0 = tok.balanceOf(poster);
        vm.warp(block.timestamp + 3 days + 1);
        m.expire(id);
        assertEq(tok.balanceOf(poster), p0 + R + B / 2);
        assertEq(tok.balanceOf(sink), B / 2);
        assertEq(m.owed(address(tok)), 0);
    }

    function test_delivered_job_can_never_expire_out_from_under_the_worker() public {
        bytes32 id = _delivered(arb);
        vm.warp(block.timestamp + 30 days);
        vm.expectRevert(I.BadStatus.selector); m.expire(id);
        m.claimAfterSilence(id);                                  // the review path always finishes it
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Paid));
    }

    function test_late_delivery_and_late_accept_blocked() public {
        bytes32 id = _post(arb); bytes32 id2 = _active(arb);
        vm.warp(block.timestamp + 3 days + 1);
        vm.prank(worker); vm.expectRevert(I.TooLate.selector); m.accept(id, 0);
        vm.prank(worker); vm.expectRevert(I.TooLate.selector); m.deliver(id2, H);
    }

    function test_cancel_only_poster_only_open() public {
        bytes32 id = _post(arb);
        vm.prank(worker); vm.expectRevert(I.NotPoster.selector); m.cancel(id);
        uint256 p0 = tok.balanceOf(poster);
        vm.prank(poster); m.cancel(id);
        assertEq(tok.balanceOf(poster), p0 + R);
        bytes32 id2 = _active(arb);
        vm.prank(poster); vm.expectRevert(I.BadStatus.selector); m.cancel(id2);
    }

    function test_every_nonterminal_state_has_a_permissionless_exit() public {
        bytes32[5] memory ids = [_post(arb), _active(arb), _delivered(arb), _rejected(arb), _disputed()];
        vm.warp(block.timestamp + 40 days);
        for (uint256 i; i < 5; i++) {
            (uint64 at, bytes4 sel) = m.nextTimeout(ids[i]);
            assertGt(at, 0); assertLe(at, block.timestamp);
            (bool ok,) = address(m).call(abi.encodeWithSelector(sel, ids[i]));
            assertTrue(ok, "exit failed");
            assertGe(uint8(m.statusOf(ids[i])), uint8(I.Status.Paid));
        }
        assertEq(m.owed(address(tok)), 0); assertEq(tok.balanceOf(address(m)), 0);
    }

    function test_blocklisted_worker_cannot_trap_money_credit_then_withdraw_elsewhere() public {
        bytes32 id = _delivered(arb);
        tok.setBlocked(worker, true);
        vm.prank(poster); m.approve(id);                          // does NOT revert
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Paid));
        assertEq(m.claimable(address(tok), worker), R + B);
        assertEq(m.owed(address(tok)), R + B); _solvent(address(tok));
        address fresh = address(0xC1EA);
        vm.prank(worker); m.withdraw(address(tok), fresh);
        assertEq(tok.balanceOf(fresh), R + B); assertEq(m.owed(address(tok)), 0);
        vm.prank(worker); vm.expectRevert(I.NothingOwed.selector); m.withdraw(address(tok), fresh);
    }

    function test_blocklisted_poster_refund_does_not_block_worker_payout_or_others() public {
        bytes32 id = _rejected(arb); tok.setBlocked(poster, true);
        vm.warp(block.timestamp + 48 hours);
        m.settleRejection(id);                                    // worker part is sent, poster part is credited
        assertEq(m.claimable(address(tok), poster), R - R / 10);
        assertEq(tok.balanceOf(worker) >= B + R / 10, true);
    }

    function test_gas_bomb_recipient_cannot_stall_settlement() public {
        bytes32 id = _delivered(arb); tok.setBombed(worker, true);
        uint256 g0 = gasleft();
        vm.prank(poster); m.approve(id);
        assertLt(g0 - gasleft(), 1_000_000, "settlement must stay cheap even against a gas-burning token");
        assertEq(m.claimable(address(tok), worker), R + B);
    }

    function test_blocklisted_fee_recipient_cannot_block_new_jobs() public {
        tok.setBlocked(feeTo, true);
        bytes32 id = _post(arb);
        assertEq(m.claimable(address(tok), feeTo), R * 500 / 10_000);
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Open)); _solvent(address(tok));
    }

    // ------------------------------------------------------------ odd tokens
    function test_fee_on_transfer_token_refused() public {
        MockToken f = new MockToken(); f.setFee(100); _fund(poster, address(f));
        vm.prank(poster); vm.expectRevert(I.BadToken.selector); m.post(_terms(address(f), arb));
    }

    function test_negative_rebase_makes_new_pulls_revert_not_old_payouts_fake() public {
        bytes32 id = _post(arb);
        tok.shrink(address(m), 10e6);                             // the token took 10 away by itself
        vm.prank(worker); vm.expectRevert(I.Insolvent.selector); m.accept(id, 0);
        vm.prank(poster); m.cancel(id);                           // exit still works: R is still covered (fee already left)
    }

    function test_usdt_style_token_with_no_return_value_works_end_to_end() public {
        NoReturnToken u = new NoReturnToken();
        u.mint(poster, 10_000e6); u.mint(worker, 10_000e6);
        vm.prank(poster); u.approve(address(m), type(uint256).max); vm.prank(worker); u.approve(address(m), type(uint256).max);
        vm.prank(poster); bytes32 id = m.post(_terms(address(u), arb));
        vm.prank(worker); m.accept(id, 0); vm.prank(worker); m.deliver(id, H); vm.prank(poster); m.approve(id);
        assertEq(u.balanceOf(address(m)), 0); assertEq(u.balanceOf(worker), 10_000e6 + R);
    }

    // ------------------------------------------------------------ reentrancy
    function test_reentrancy_during_payout_cannot_double_pay() public {
        ReenterToken rt = new ReenterToken(); _fund(poster, address(rt)); _fund(worker, address(rt));
        vm.prank(poster); bytes32 id = m.post(_terms(address(rt), arb));
        vm.prank(worker); m.accept(id, 0);
        vm.prank(worker); m.deliver(id, H);
        // when the worker is paid, the token calls back approve() and claimAfterSilence() on the same job
        rt.arm(address(m), worker, abi.encodeWithSelector(m.claimAfterSilence.selector, id));
        vm.prank(poster); m.approve(id);
        assertEq(rt.hits(), 1); assertFalse(rt.lastCallOk(), "re-entrant call must fail");
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Paid));
        assertEq(rt.balanceOf(address(m)), 0); assertEq(m.owed(address(rt)), 0);
    }

    function test_reentrancy_into_post_during_pull_fails() public {
        ReenterToken rt = new ReenterToken(); _fund(poster, address(rt));
        rt.selfFund(address(m), 1_000_000e6);                     // the token is a funded poster itself: a nested post() would succeed without the lock
        I.Terms memory t = _terms(address(rt), arb);
        rt.arm(address(m), poster, abi.encodeWithSelector(m.post.selector, t));
        vm.prank(poster); bytes32 id = m.post(t);
        assertEq(rt.hits(), 1); assertFalse(rt.lastCallOk(), "nested post must be refused by the lock");
        assertEq(m.count(), 1); assertEq(uint8(m.statusOf(id)), uint8(I.Status.Open));
    }

    function test_reentrancy_into_another_job_during_payout_is_refused_by_the_lock() public {
        ReenterToken rt = new ReenterToken(); _fund(poster, address(rt)); _fund(worker, address(rt));
        rt.selfFund(address(m), 1_000_000e6);
        // job B belongs to the token itself (it is the poster) and is Delivered, so a nested approve(B) would be a VALID call if the lock were missing
        I.Terms memory t = _terms(address(rt), arb);
        vm.prank(address(rt)); bytes32 idB = m.post(t);
        vm.prank(worker); m.accept(idB, 0); vm.prank(worker); m.deliver(idB, H);
        vm.prank(poster); bytes32 idA = m.post(t);
        vm.prank(worker); m.accept(idA, 0); vm.prank(worker); m.deliver(idA, H);
        rt.arm(address(m), worker, abi.encodeWithSelector(m.approve.selector, idB));   // paying the worker on A tries to approve B as the token
        vm.prank(poster); m.approve(idA);
        // The token calls back from inside transfer(): the market is mid-settlement, so the nested approve is rejected
        assertEq(rt.hits(), 1); assertFalse(rt.lastCallOk());
        assertEq(uint8(m.statusOf(idB)), uint8(I.Status.Delivered));
    }

    function test_reentrant_cancel_during_refund_cannot_pay_twice() public {
        ReenterToken rt = new ReenterToken(); _fund(poster, address(rt));
        vm.prank(poster); bytes32 id = m.post(_terms(address(rt), arb));
        rt.arm(address(m), poster, abi.encodeWithSelector(m.cancel.selector, id));
        uint256 bal0 = rt.balanceOf(poster);
        vm.prank(poster); m.cancel(id);
        assertFalse(rt.lastCallOk()); assertEq(rt.balanceOf(poster), bal0 + R);
        assertEq(m.owed(address(rt)), 0);
    }

    // ------------------------------------------------------------ reserved / held jobs
    function test_reserved_job_only_for_that_worker_until_expiry_of_reservation() public {
        I.Terms memory t = _terms(address(tok), arb); t.reservedFor = worker; t.reservedUntil = uint64(block.timestamp + 1 days);
        vm.prank(poster); bytes32 id = m.post(t);
        address other = address(0x07); _fund(other, address(tok));
        vm.prank(other); vm.expectRevert(I.NotReserved.selector); m.accept(id, 0);
        vm.warp(block.timestamp + 1 days);
        vm.prank(other); m.accept(id, 0);                         // the hold ended, the job is open to all
    }

    function test_poster_can_reserve_open_job_not_active_one() public {
        bytes32 id = _post(arb);
        vm.prank(poster); m.reserve(id, worker, uint64(block.timestamp + 1 hours));
        vm.prank(worker); m.accept(id, 0);
        vm.prank(poster); vm.expectRevert(I.BadStatus.selector); m.reserve(id, address(0x1), uint64(block.timestamp + 1 hours));
    }

    function test_sealed_bid_award_binds_job_and_returns_surplus() public {
        bytes32 id = _post(arb);
        MockTender td = new MockTender();
        td.set(poster, MockTender.Phase.Awarded, keccak256(abi.encode(block.chainid, address(m), id)), worker, 800e6); td.setContent(m.getJob(id).terms.contentHash);
        uint256 p0 = tok.balanceOf(poster);
        vm.prank(poster); m.reserveFromTender(id, address(td), bytes32(uint256(1)));
        assertEq(tok.balanceOf(poster), p0 + 200e6);
        assertEq(m.getJob(id).terms.reward, 800e6); assertEq(m.getJob(id).terms.reservedFor, worker);
        assertEq(m.owed(address(tok)), 800e6);
        vm.prank(address(0xBAD)); _fund(address(0xBAD), address(tok));
        vm.prank(address(0xBAD)); vm.expectRevert(I.NotReserved.selector); m.accept(id, 0);
    }

    function test_tender_for_another_job_or_unawarded_or_foreign_requester_refused() public {
        bytes32 id = _post(arb); MockTender td = new MockTender();
        td.set(poster, MockTender.Phase.Awarded, bytes32(uint256(7)), worker, 800e6);          // wrong targetRef
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.reserveFromTender(id, address(td), 0);
        td.set(poster, MockTender.Phase.Reveal, keccak256(abi.encode(block.chainid, address(m), id)), worker, 800e6);
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.reserveFromTender(id, address(td), 0);
        td.set(address(0x5), MockTender.Phase.Awarded, keccak256(abi.encode(block.chainid, address(m), id)), worker, 800e6);
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.reserveFromTender(id, address(td), 0);
        td.set(poster, MockTender.Phase.Awarded, keccak256(abi.encode(block.chainid, address(m), id)), worker, R + 1); td.setContent(m.getJob(id).terms.contentHash);   // price above reward
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.reserveFromTender(id, address(td), 0);
        vm.prank(worker); vm.expectRevert(I.NotPoster.selector); m.reserveFromTender(id, address(td), 0);   // only the poster picks the tender
    }

    // ------------------------------------------------------------ sub-jobs
    function test_sub_job_rules() public {
        bytes32 parent = _active(arb);
        _fund(worker, address(tok));
        I.Terms memory c = _terms(address(tok), arb); c.reward = 400e6; c.bond = 0; c.deadline = uint64(block.timestamp + 2 days); c.reviewWindow = 1 hours; c.escalateWindow = 1 hours; c.rulingWindow = 1 hours;
        vm.prank(poster); vm.expectRevert(I.BadStatus.selector); m.postSub(parent, c);          // only the parent's worker
        vm.prank(worker); bytes32 child = m.postSub(parent, c);
        assertEq(m.getJob(child).poster, worker); assertEq(m.getJob(child).terms.parent, parent);
        assertEq(m.subSpent(parent), 420e6);   // v0.7.2: the reward 400e6 plus the 5% fee the worker paid on it
        c.reward = 501e6; vm.prank(worker); vm.expectRevert(I.BadTerms.selector); m.postSub(parent, c);   // 400+501 > 90% of 1000
        c.reward = 400e6; c.deadline = uint64(block.timestamp + 5 days);
        vm.prank(worker); vm.expectRevert(I.BadTerms.selector); m.postSub(parent, c);             // child may not outlive parent
        // one level only
        address sub = address(0x5B); _fund(sub, address(tok));
        vm.prank(sub); m.accept(child, 0);
        c.deadline = uint64(block.timestamp + 1 days); c.reward = 10e6;
        vm.prank(sub); vm.expectRevert(I.BadStatus.selector); m.postSub(child, c);
    }

    function test_sub_job_needs_active_parent() public {
        bytes32 parent = _post(arb);
        I.Terms memory c = _terms(address(tok), arb); c.reward = 100e6; c.bond = 0;
        vm.prank(worker); vm.expectRevert(I.BadStatus.selector); m.postSub(parent, c);
    }

    // ------------------------------------------------------------ ERC-8004 reputation
    function test_agent_id_must_be_owned_and_reputation_written_on_payment() public {
        reg.setOwner(7, worker);
        bytes32 id = _post(arb);
        vm.prank(address(0xD0)); _fund(address(0xD0), address(tok));
        vm.prank(address(0xD0)); vm.expectRevert(I.BadAgent.selector); m.accept(id, 7);
        vm.prank(worker); m.accept(id, 7);
        vm.prank(worker); m.deliver(id, H);
        vm.prank(poster); m.approve(id);
        assertEq(reg.n(), 1);
        (uint256 aid, int128 v,, bytes32 h) = reg.log(0);
        assertEq(aid, 7); assertEq(v, 100); assertEq(h, bytes32(0));
    }

    function test_agent_wallet_binding_also_accepted() public {
        reg.setWallet(9, worker); bytes32 id = _post(arb);
        vm.prank(worker); m.accept(id, 9);
    }

    function test_failing_or_gas_burning_registry_never_blocks_payment() public {
        reg.setOwner(7, worker);
        for (uint8 mode = 1; mode <= 2; mode++) {
            reg.setMode(mode);
            bytes32 id = _post(arb); vm.prank(worker); m.accept(id, 7); vm.prank(worker); m.deliver(id, H);
            uint256 w0 = tok.balanceOf(worker);
            vm.prank(poster); m.approve(id);
            assertEq(tok.balanceOf(worker), w0 + R + B);
        }
        assertEq(reg.n(), 0);
    }

    function test_abandonment_writes_negative_feedback() public {
        reg.setOwner(7, worker); bytes32 id = _post(arb); vm.prank(worker); m.accept(id, 7);
        vm.warp(block.timestamp + 3 days + 1); m.expire(id);
        (, int128 v,,) = reg.log(0); assertEq(v, -100);
    }

    function test_rejection_standing_with_zero_share_writes_unpaid_even_though_bond_returns() public {
        reg.setOwner(7, worker);
        I.Terms memory t = _terms(address(tok), arb); t.rejectBps = 0;
        vm.prank(poster); bytes32 id = m.post(t);
        vm.prank(worker); m.accept(id, 7); vm.prank(worker); m.deliver(id, H); vm.prank(poster); m.reject(id, WHY);
        vm.warp(block.timestamp + 48 hours); m.settleRejection(id);
        assertEq(reg.n(), 1); (, int128 v,,) = reg.log(0); assertEq(v, -100);
    }

    function test_partial_payment_writes_no_feedback() public {
        reg.setOwner(7, worker); bytes32 id = _post(arb); vm.prank(worker); m.accept(id, 7); vm.prank(worker); m.deliver(id, H);
        vm.prank(poster); m.reject(id, WHY); vm.prank(worker); m.dispute(id); vm.prank(arb); m.resolve(id, 5000);
        assertEq(reg.n(), 0);
    }

    function test_no_feedback_without_agent_id() public {
        bytes32 id = _delivered(arb); vm.prank(poster); m.approve(id); assertEq(reg.n(), 0);
    }

    // ------------------------------------------------------------ views and ERC-165
    function test_erc165_and_batch_reads_and_receipt() public {
        assertTrue(m.supportsInterface(0x01ffc9a7));
        assertTrue(m.supportsInterface(type(I).interfaceId));
        assertTrue(m.supportsInterface(type(ITokyoWorkAwards).interfaceId));
        assertTrue(m.supportsInterface(type(ITokyoWorkSubJobs).interfaceId));
        assertTrue(m.supportsInterface(type(ITokyoWorkReputation).interfaceId));
        assertFalse(m.supportsInterface(0xffffffff));
        bytes32 a = _post(arb); bytes32 b = _delivered(arb);
        bytes32[] memory page = m.listIds(0, 10); assertEq(page.length, 2);
        assertEq(m.listIds(5, 10).length, 0);
        bytes32[] memory q = new bytes32[](3); q[0] = a; q[1] = b; q[2] = bytes32(uint256(99));
        I.Job[] memory js = m.getJobs(q);
        assertEq(uint8(js[0].status), uint8(I.Status.Open)); assertEq(uint8(js[1].status), uint8(I.Status.Delivered)); assertEq(uint8(js[2].status), 0);
        assertEq(m.receiptOf(a), bytes32(0));
        assertEq(m.receiptOf(b), keccak256(abi.encode(block.chainid, address(m), b, worker, H, uint64(block.timestamp))));
    }

    function test_next_timeout_selectors() public {
        bytes32 b = _delivered(arb);
        (uint64 at, bytes4 sel) = m.nextTimeout(b);
        assertEq(sel, m.claimAfterSilence.selector); assertEq(at, block.timestamp + 72 hours);
        vm.prank(poster); m.approve(b);
        (at, sel) = m.nextTimeout(b); assertEq(at, 0); assertEq(sel, bytes4(0));
    }

    // ------------------------------------------------------------ fuzz: money is conserved on every path
    function testFuzz_rulings_conserve_money(uint16 workerBps, uint16 rejectBps, uint16 lapseBps, uint8 path) public {
        workerBps = uint16(bound(workerBps, 0, 10_000)); rejectBps = uint16(bound(rejectBps, 0, 10_000)); lapseBps = uint16(bound(lapseBps, 5000, 10_000));
        I.Terms memory t = _terms(address(tok), arb); t.rejectBps = rejectBps; t.rulingLapseBps = lapseBps;
        vm.prank(poster); bytes32 id = m.post(t);
        vm.prank(worker); m.accept(id, 0); vm.prank(worker); m.deliver(id, H); vm.prank(poster); m.reject(id, WHY);
        uint256 total = tok.balanceOf(poster) + tok.balanceOf(worker) + tok.balanceOf(address(m)) + tok.balanceOf(feeTo) + tok.balanceOf(sink);
        path = path % 3;
        if (path == 0) { vm.warp(block.timestamp + 48 hours); m.settleRejection(id); }
        else if (path == 1) { vm.prank(worker); m.dispute(id); vm.prank(arb); m.resolve(id, workerBps); }
        else { vm.prank(worker); m.dispute(id); vm.warp(block.timestamp + 7 days); m.settleLapsedRuling(id); }
        assertEq(tok.balanceOf(poster) + tok.balanceOf(worker) + tok.balanceOf(address(m)) + tok.balanceOf(feeTo) + tok.balanceOf(sink), total);
        assertEq(tok.balanceOf(address(m)), 0); assertEq(m.owed(address(tok)), 0);
    }

    function testFuzz_expiry_conserves_money(uint16 forfeitBps, uint96 reward, uint96 bond) public {
        reward = uint96(bound(reward, 1000, 1e12)); bond = uint96(bound(bond, 0, reward)); forfeitBps = uint16(bound(forfeitBps, 0, 10_000));
        I.Terms memory t = _terms(address(tok), arb); t.reward = reward; t.bond = bond; t.forfeitToPosterBps = forfeitBps;
        tok.mint(poster, uint256(reward) * 2);
        vm.prank(poster); bytes32 id = m.post(t); vm.prank(worker); m.accept(id, 0);
        vm.warp(block.timestamp + 3 days + 1); m.expire(id);
        assertEq(tok.balanceOf(address(m)), 0); assertEq(m.owed(address(tok)), 0);
    }
}
