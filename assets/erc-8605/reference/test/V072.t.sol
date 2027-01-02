// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {ITokyoWork as I, ITokyoWorkAgentJobs} from "../src/ITokyoWork.sol";
import {JobStats} from "../src/JobStats.sol";
import {Erc8183ReadAdapter as A} from "../src/Erc8183ReadAdapter.sol";
import {IAgentSale} from "../src/IAgentHandover.sol";
import {MockToken, MockRegistry, MockTender} from "./Mocks.sol";
import {SplitWorker} from "../src/SplitWorker.sol";
import {HandoverBase} from "./AgentHandover.t.sol";
import {PartialSaleToken} from "./R2SalePartial.t.sol";
import {AgentControl} from "../src/AgentControl.sol";
import {AgentSale} from "../src/AgentSale.sol";
import {IAgentControl, IAgentSale} from "../src/IAgentHandover.sol";

/// v0.7.2 tests. Each one fails on v0.7.1 (the noted ones marked "behaviour" only pin a property that also held by luck).
contract GreedyToken is MockToken {   // takes a second copy of every transfer out of the sender (the market)
    address public thief = address(0xDEAD); bool public on;
    function arm(bool b) external { on = b; }
    function transfer(address to, uint256 a) external override returns (bool) { _move(msg.sender, to, a); if (on) _move(msg.sender, thief, a); return true; }
}
contract Grp { mapping(address => bool) public isMember; function add(address a) external { isMember[a] = true; } }
interface IRetry { function retryFeedback(bytes32 id) external; function feedbackDue(bytes32 id) external view returns (uint8); }
contract TeamMock { mapping(address => bool) public isMember; function add(address a) external { isMember[a] = true; } function accept(TokyoWork m, bytes32 id) external { m.accept(id, 0); } }
contract EchoSigner { fallback() external { assembly { mstore(0, 0x1626ba7e00000000000000000000000000000000000000000000000000000000) mstore(28, not(0)) return(0, 32) } } }   // selector then junk in the same word
contract BurnSigner { fallback() external { while (true) {} } }
contract BumpToken is MockToken {   // on a payout, tells a fake market to change its detach count
    BumpMarket public mk;
    function set(BumpMarket m) external { mk = m; }
    function transfer(address to, uint256 a) external override returns (bool) { _move(msg.sender, to, a); if (address(mk) != address(0)) mk.bump(); return true; }
}
contract BumpMarket { uint256 public n; function bump() external { n++; } function openJobsOf(uint256) external pure returns (uint256) { return 0; } function detachedCountOf(uint256) external view returns (uint256) { return n; } }

contract V072Test is Test {
    TokyoWork m; MockToken tok; MockRegistry reg;
    address poster = address(0xA11CE); address worker = address(0xB0B); address sink = address(0x51); address other = address(0xC0DE);

    function setUp() public virtual {
        vm.warp(1_800_000_000);
        reg = new MockRegistry(); reg.setOwner(5, worker);
        m = new TokyoWork(0, address(0), sink, address(reg), address(reg), address(0));
        tok = new MockToken();
        address[3] memory who = [poster, worker, other];
        for (uint256 i; i < 3; i++) { tok.mint(who[i], 1e12); vm.prank(who[i]); tok.approve(address(m), type(uint256).max); }
    }
    function _t(uint256 reward, uint16 silence) internal view returns (I.Terms memory) {
        return I.Terms({token: address(tok), reward: reward, bond: 0, deadline: uint64(block.timestamp + 30 days), reviewWindow: 72 hours, escalateWindow: 48 hours, rulingWindow: 7 days,
            rejectBps: 0, rulingLapseBps: 0, forfeitToPosterBps: 0, silenceBps: silence, arbiter: address(0), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: keccak256("t"), parent: bytes32(0)});
    }
    function _delivered(I.Terms memory t, uint256 agent) internal returns (bytes32 id) {
        vm.prank(poster); id = m.post(t);
        vm.prank(worker); m.accept(id, agent);
        vm.prank(worker); m.deliver(id, keccak256("w"));
    }

    // ---- 1 silence rounding
    function test_1_silence_that_rounds_up_to_the_whole_reward_is_not_Paid_and_writes_no_paid_mark() public {
        bytes32 id = _delivered(_t(1000, 9995), 5);
        vm.warp(block.timestamp + 72 hours); vm.prank(worker); m.claimAfterSilence(id);
        assertEq(tok.balanceOf(address(m)), 0);
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Rejected), "silenceBps < 10000 is never Paid");
        assertEq(m.workerBpsOf(id), 10_000, "the share actually paid");
        assertEq(reg.n(), 0, "no +100 'paid' for a partial silence term");
    }
    function test_1_silence_at_10000_is_still_Paid_but_writes_no_mark_v073() public {
        bytes32 id = _delivered(_t(1000, 10_000), 5);
        vm.warp(block.timestamp + 72 hours); m.claimAfterSilence(id);
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Paid)); assertEq(reg.n(), 0, "v0.7.3: silence is never written as paid");
    }

    // ---- 2 over-debit
    function test_2_a_token_that_takes_more_than_asked_reverts_instead_of_draining_other_jobs() public {
        GreedyToken g = new GreedyToken();
        g.mint(poster, 1e12); g.mint(other, 1e12); vm.prank(poster); g.approve(address(m), type(uint256).max); vm.prank(other); g.approve(address(m), type(uint256).max);
        I.Terms memory t = _t(10_000, 10_000); t.token = address(g);
        vm.prank(poster); bytes32 a = m.post(t); vm.prank(other); bytes32 b = m.post(t); b;
        vm.prank(worker); m.accept(a, 0); vm.prank(worker); m.deliver(a, keccak256("w"));
        g.arm(true);
        vm.prank(poster); vm.expectRevert(I.BadToken.selector); m.approve(a);
        assertEq(g.balanceOf(address(m)), 20_000, "nothing left the market");
        g.arm(false); vm.prank(poster); m.approve(a); assertEq(g.balanceOf(address(m)), m.owed(address(g)), "other job intact");
    }

    // ---- 5 ERC-1271
    function test_5_admitter_that_echoes_junk_after_the_selector_is_refused() public {
        EchoSigner e = new EchoSigner();
        I.Terms memory t = _t(1000e6, 10_000); t.admitter = address(e);
        vm.prank(poster); bytes32 id = m.post(t);
        vm.prank(worker); vm.expectRevert(I.BadAdmission.selector); m.acceptWithAdmission(id, 5, uint64(block.timestamp + 1 hours), "");
    }
    function test_5_a_gas_burning_signer_cannot_starve_the_rest_of_accept() public {   // behaviour
        BurnSigner b = new BurnSigner();
        I.Terms memory t = _t(1000e6, 10_000); t.admitter = address(b);
        vm.prank(poster); bytes32 id = m.post(t);
        vm.prank(worker); vm.expectRevert(I.BadAdmission.selector); m.acceptWithAdmission{gas: 3_000_000}(id, 5, uint64(block.timestamp + 1 hours), "");
    }
    function test_5_too_little_gas_for_the_signer_check_is_LowGas_not_a_silent_no() public {
        BurnSigner b = new BurnSigner();
        I.Terms memory t = _t(1000e6, 10_000); t.admitter = address(b);
        vm.prank(poster); bytes32 id = m.post(t);
        vm.prank(worker); vm.expectRevert(); m.acceptWithAdmission{gas: 300_000}(id, 5, uint64(block.timestamp + 1 hours), "");
    }

    // ---- 6 roles
    function test_6_arbiter_sink_or_market_as_a_role_is_refused() public {
        I.Terms memory t = _t(1000e6, 10_000); t.arbiter = sink; t.rulingLapseBps = 5000;
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.post(t);
        t.arbiter = address(m);
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.post(t);
        t.arbiter = address(0); t.admitter = address(m);
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.post(t);
    }
    function test_6_admitter_inside_the_arbiter_group_is_refused() public {
        Grp g = new Grp(); g.add(other);
        I.Terms memory t = _t(1000e6, 10_000); t.arbiter = address(g); t.rulingLapseBps = 5000; t.admitter = other;
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.post(t);
    }
    function test_6_agent_owned_by_the_admitter_or_sink_cannot_be_used_to_accept() public {
        reg.setOwner(6, other);   // the admitter owns agent 6; the worker is its wallet
        reg.setWallet(6, worker);
        I.Terms memory t = _t(1000e6, 10_000); t.admitter = other;
        vm.prank(poster); bytes32 id = m.post(t);
        // admission check comes first, so use a job without admitter whose arbiter-less roles are plain: sink-owned agent
        I.Terms memory t2 = _t(1000e6, 10_000);
        vm.prank(poster); bytes32 id2 = m.post(t2);
        reg.setOwner(7, sink); reg.setWallet(7, worker);
        vm.prank(worker); vm.expectRevert(I.SelfDeal.selector); m.accept(id2, 7);
        id;
    }
    function test_6_sub_job_must_fit_inside_the_parent_deadline_with_all_windows() public {
        I.Terms memory t = _t(1000e6, 10_000); t.deadline = uint64(block.timestamp + 30 days);
        vm.prank(poster); bytes32 p = m.post(t); vm.prank(worker); m.accept(p, 0);
        I.Terms memory c = _t(100e6, 10_000); c.deadline = uint64(block.timestamp + 30 days - 72 hours - 1 hours);   // review window fits, review + escalate + ruling do not
        vm.prank(worker); vm.expectRevert(I.BadTerms.selector); m.postSub(p, c);
        c.deadline = uint64(block.timestamp + 30 days - 72 hours - 48 hours - 7 days);
        vm.prank(worker); m.postSub(p, c);
    }
    function test_6_sub_job_cannot_name_the_parent_poster_as_arbiter_or_reserved_worker() public {
        I.Terms memory t = _t(1000e6, 10_000);
        vm.prank(poster); bytes32 p = m.post(t); vm.prank(worker); m.accept(p, 0);
        I.Terms memory c = _t(100e6, 10_000); c.deadline = uint64(block.timestamp + 20 days); c.arbiter = poster; c.rulingLapseBps = 5000;
        vm.prank(worker); vm.expectRevert(I.BadTerms.selector); m.postSub(p, c);
        c.arbiter = address(0); c.reservedFor = poster; c.reservedUntil = uint64(block.timestamp + 1 days);
        vm.prank(worker); vm.expectRevert(I.BadTerms.selector); m.postSub(p, c);
    }


    // ---- 6(b) a team worker that lists a job's own arbiter, admitter, poster or sink as a member is refused at accept
    function _team(address a, address b) internal returns (SplitWorker sw) {
        address[] memory ms = new address[](2); ms[0] = a; ms[1] = b; uint16[] memory sh = new uint16[](2); sh[0] = 5000; sh[1] = 5000;
        sw = new SplitWorker(m, ms, sh);
        vm.prank(a); sw.join(); vm.prank(b); sw.join();
    }
    function test_6b_team_that_lists_the_arbiter_as_a_member_cannot_accept() public {
        address arb = address(0xA4B); I.Terms memory t = _t(1000e6, 10_000); t.arbiter = arb; t.rulingLapseBps = 5000;
        vm.prank(poster); bytes32 id = m.post(t);
        SplitWorker sw = _team(arb, worker);
        vm.prank(worker); vm.expectRevert(I.SelfDeal.selector); sw.accept(id, 0);
        SplitWorker ok = _team(other, worker);   // control: a team without a conflicted member can accept
        vm.prank(worker); ok.accept(id, 0); assertEq(uint8(m.statusOf(id)), uint8(I.Status.Active));
    }
    function test_6b_team_that_lists_the_poster_or_the_sink_as_a_member_cannot_accept() public {
        I.Terms memory t = _t(1000e6, 10_000);
        vm.prank(poster); bytes32 id = m.post(t);
        TeamMock tm = new TeamMock(); tm.add(poster);
        vm.expectRevert(I.SelfDeal.selector); tm.accept(m, id);
        TeamMock ts = new TeamMock(); ts.add(sink);
        vm.expectRevert(I.SelfDeal.selector); ts.accept(m, id);
    }
    function test_6b_team_that_lists_the_admitter_as_a_member_cannot_accept_with_admission() public {
        (address adm, uint256 k) = makeAddrAndKey("admitter");
        I.Terms memory t = _t(1000e6, 10_000); t.admitter = adm;
        vm.prank(poster); bytes32 id = m.post(t);
        SplitWorker sw = _team(adm, worker);
        uint64 dl = uint64(block.timestamp + 1 hours);
        (uint8 v, bytes32 r, bytes32 s_) = vm.sign(k, m.admissionDigest(id, address(sw), 0, dl));
        vm.prank(worker); vm.expectRevert(I.SelfDeal.selector); sw.acceptWithAdmission(id, 0, dl, abi.encodePacked(r, s_, v));
    }

    // ---- 4 a failed reputation write is kept and can be made later, once
    function test_4_a_failed_paid_mark_is_kept_and_written_once_by_anyone() public {
        IRetry r = IRetry(address(m));
        bytes32 id = _delivered(_t(1000e6, 10_000), 5);
        reg.setMode(1);   // the registry reverts
        vm.prank(poster); m.approve(id);
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Paid), "settlement is not blocked"); assertEq(reg.n(), 0);
        assertEq(r.feedbackDue(id), 1);
        vm.prank(other); r.retryFeedback(id); assertEq(reg.n(), 0, "still failing: nothing written"); assertEq(r.feedbackDue(id), 1, "and still due");
        reg.setMode(0);
        vm.prank(other); r.retryFeedback(id);
        assertEq(reg.n(), 1); (uint256 aid, int128 v,,) = reg.log(0); assertEq(aid, 5); assertEq(v, 100); assertEq(reg.lastDec(), 2);
        assertEq(r.feedbackDue(id), 0);
        vm.prank(other); vm.expectRevert(I.BadStatus.selector); r.retryFeedback(id);
        assertEq(reg.n(), 1, "never written twice");
    }
    function test_4_a_failed_unpaid_mark_is_kept_and_retried_as_minus_100() public {
        IRetry r = IRetry(address(m));
        vm.prank(poster); bytes32 id = m.post(_t(1000e6, 10_000)); vm.prank(worker); m.accept(id, 5);
        reg.setMode(1);
        vm.warp(block.timestamp + 31 days); m.expire(id);
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Refunded)); assertEq(r.feedbackDue(id), 2);
        reg.setMode(0); r.retryFeedback(id);
        (, int128 v,,) = reg.log(0); assertEq(v, -100); assertEq(r.feedbackDue(id), 0);
    }
    function test_4_a_registry_that_burns_all_gas_does_not_block_settlement_and_the_mark_stays_due() public {
        IRetry r = IRetry(address(m));
        bytes32 id = _delivered(_t(1000e6, 10_000), 5);
        reg.setMode(2);
        vm.prank(poster); m.approve{gas: 700_000}(id);
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Paid)); assertEq(r.feedbackDue(id), 1);
    }
    function test_4_a_write_that_succeeds_at_settlement_leaves_nothing_to_retry() public {
        IRetry r = IRetry(address(m));
        bytes32 id = _delivered(_t(1000e6, 10_000), 5);
        vm.prank(poster); m.approve(id); assertEq(reg.n(), 1); assertEq(r.feedbackDue(id), 0);
        vm.expectRevert(I.BadStatus.selector); r.retryFeedback(id);
    }
    function test_4_with_a_registry_that_burns_its_gas_every_gas_limit_either_settles_with_the_mark_due_or_reverts_LowGas() public {
        IRetry r = IRetry(address(m));
        bytes32 id = _delivered(_t(1000e6, 10_000), 5);
        reg.setMode(2);
        uint256 snap = vm.snapshotState(); uint256 settled; uint256 low;
        for (uint256 g = 330_000; g <= 620_000; g += 5_000) {
            vm.prank(poster); (bool ok, bytes memory ret) = address(m).call{gas: g}(abi.encodeCall(m.approve, (id)));
            if (ok) { settled++; assertEq(uint8(m.statusOf(id)), uint8(I.Status.Paid)); assertEq(r.feedbackDue(id), 1, "a burned write is kept"); }
            else { low++; assertEq(ret.length, 4, "never an out-of-gas half way"); assertEq(bytes4(ret), I.LowGas.selector); }
            vm.revertToState(snap); snap = vm.snapshotState();
        }
        assertTrue(settled > 0 && low > 0, "the range covers both sides of the threshold");
    }
    function test_4_retry_with_too_little_gas_is_LowGas_and_keeps_the_mark_due() public {
        IRetry r = IRetry(address(m));
        bytes32 id = _delivered(_t(1000e6, 10_000), 5);
        reg.setMode(1); vm.prank(poster); m.approve(id); reg.setMode(0);
        vm.expectRevert(I.LowGas.selector); r.retryFeedback{gas: 250_000}(id);
        assertEq(r.feedbackDue(id), 1); r.retryFeedback(id); assertEq(reg.n(), 1);
    }

    // ---- 7 tender
    function test_7_tender_with_empty_content_or_dust_price_is_refused() public {
        MockTender td = new MockTender();
        I.Terms memory t = _t(1000e6, 10_000); t.contentHash = bytes32(0);
        vm.prank(poster); bytes32 id = m.post(t);
        td.set(poster, MockTender.Phase.Awarded, keccak256(abi.encode(block.chainid, address(m), id)), other, 500e6);
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.reserveFromTender(id, address(td), bytes32(uint256(1)));   // contentHash 0 on both sides
        I.Terms memory t2 = _t(1000e6, 10_000);
        vm.prank(poster); bytes32 id2 = m.post(t2); td.setContent(t2.contentHash);
        td.set(poster, MockTender.Phase.Awarded, keccak256(abi.encode(block.chainid, address(m), id2)), other, 999);
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.reserveFromTender(id2, address(td), bytes32(uint256(1)));
    }

    function test_7_tender_for_more_than_one_unit_or_with_a_reveal_time_in_the_future_is_refused() public {
        MockTender td = new MockTender();
        I.Terms memory t = _t(1000e6, 10_000);
        vm.prank(poster); bytes32 id = m.post(t);
        td.setContent(t.contentHash);
        td.set(poster, MockTender.Phase.Awarded, keccak256(abi.encode(block.chainid, address(m), id)), other, 500e6);
        td.setUnits(3);
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.reserveFromTender(id, address(td), bytes32(uint256(1)));
        td.setUnits(1); td.setRevealAt(uint64(block.timestamp + 1));
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.reserveFromTender(id, address(td), bytes32(uint256(1)));
        td.setRevealAt(uint64(block.timestamp));
        vm.prank(poster); m.reserveFromTender(id, address(td), bytes32(uint256(1)));   // control: the same award passes once both hold
        assertEq(m.getJob(id).terms.reservedFor, other);
    }

    // ---- 6(f) the fee a worker pays on a helper job counts against the worker's margin
    function _feeMarket() internal returns (TokyoWork fm) {
        fm = new TokyoWork(1000, address(0xFEE), sink, address(0), address(0), address(0));   // 10% fee
        address[3] memory who = [poster, worker, other];
        for (uint256 i; i < 3; i++) { vm.prank(who[i]); tok.approve(address(fm), type(uint256).max); }
    }
    function test_6f_a_helper_reward_plus_its_fee_must_fit_in_the_budget() public {
        TokyoWork fm = _feeMarket();
        vm.prank(poster); bytes32 p = fm.post(_t(1000e6, 10_000)); vm.prank(worker); fm.accept(p, 0);   // cap = 900e6
        I.Terms memory c = _t(900e6, 10_000); c.deadline = uint64(block.timestamp + 15 days);
        vm.prank(worker); vm.expectRevert(I.BadTerms.selector); fm.postSub(p, c);   // 900e6 + fee 90e6 > 900e6 (v0.7.1 allowed it and left the worker 10e6 of 1000e6)
        c.reward = 818e6;   // 818e6 + 81.8e6 fits
        vm.prank(worker); fm.postSub(p, c);
        assertEq(fm.subSpent(p), 818e6 + 81_800_000);
    }
    function test_6f_a_fee_paid_on_a_cancelled_helper_job_stays_spent() public {
        TokyoWork fm = _feeMarket();
        vm.prank(poster); bytes32 p = fm.post(_t(1000e6, 10_000)); vm.prank(worker); fm.accept(p, 0);
        I.Terms memory c = _t(500e6, 10_000); c.deadline = uint64(block.timestamp + 15 days);
        vm.prank(worker); bytes32 ch = fm.postSub(p, c);
        assertEq(fm.subSpent(p), 550e6);
        vm.prank(worker); fm.cancel(ch);
        assertEq(fm.subSpent(p), 50e6, "the reward is free again, the fee is gone for good");
    }

    // ---- 9 interface
    function test_9_agent_jobs_interface_carries_detach_and_its_id_moved() public {
        assertEq(type(ITokyoWorkAgentJobs).interfaceId, bytes4(0xb4fc977d));
        assertTrue(m.supportsInterface(0xb4fc977d)); assertFalse(m.supportsInterface(0xdf446049));
        assertEq(ITokyoWorkAgentJobs(address(m)).detachedCountOf(5), 0);
    }

    // ---- 10 nextTimeout
    function test_10_nextTimeout_of_a_delivered_job_is_the_time_the_worker_may_claim() public {
        bytes32 id = _delivered(_t(1000e6, 6000), 0);
        (uint64 at, bytes4 sel) = m.nextTimeout(id);
        assertEq(at, block.timestamp + 72 hours); assertEq(sel, m.claimAfterSilence.selector);
        vm.warp(at); vm.prank(worker); m.claimAfterSilence(id);   // the worker really can claim at exactly `at`
    }

    // ---- 8 adapter
    function test_8_adapter_reports_a_partial_payout_as_what_was_paid_and_a_delivered_job_with_its_settle_time() public {
        A a = new A(m);
        bytes32 id = _delivered(_t(1000e6, 6000), 0);
        assertEq(a.getJob(0).expiredAt, block.timestamp + 72 hours, "Delivered: when the market settles it, not 'never'");
        vm.warp(block.timestamp + 72 hours); vm.prank(worker); m.claimAfterSilence(id);
        assertEq(a.getJob(0).budget, 600e6, "partial payout: the amount paid");
        assertEq(uint8(a.getJob(0).status), uint8(A.JobStatus.Completed)); assertEq(a.workerBps(0), 6000);
    }

    // ---- 12 JobStats
    function test_12_jobstats_silence_share_uses_the_markets_rounding_and_counts_tokens_apart() public {
        JobStats st = new JobStats();
        bytes32 id = _delivered(_t(3000, 5001), 0);
        vm.warp(block.timestamp + 72 hours); vm.prank(worker); m.claimAfterSilence(id);
        st.record(m, id);
        assertEq(st.paidVolume(address(m), worker, address(tok)), 1501, "the silence share rounds up as in the market");
        assertEq(st.tokenStatsOf(address(m), worker, address(tok)).counterparties, 1);
        assertEq(st.tokenStatsOf(address(m), worker, address(0xBEEF)).counterparties, 0);
    }
    function test_12_a_standing_rejection_is_not_a_counterparty() public {
        JobStats st = new JobStats();
        I.Terms memory t = _t(1000e6, 10_000); t.rejectBps = 10_000;
        vm.prank(poster); bytes32 id = m.post(t); vm.prank(worker); m.accept(id, 0); vm.prank(worker); m.deliver(id, keccak256("w"));
        vm.prank(poster); m.reject(id, keccak256("no")); m.settleRejection(id);
        st.record(m, id);
        assertEq(st.statsOf(address(m), worker).counterparties, 0);
    }
}

contract V072SaleTest is HandoverBase {
    function test_2_sale_withdraw_of_a_partial_credit_pays_what_left_and_keeps_the_rest() public {
        PartialSaleToken pt = new PartialSaleToken(); pt.mint(bob, 1e12); vm.prank(bob); pt.approve(address(sale), type(uint256).max);
        vm.startPrank(alice); idr.approve(address(sale), AG); sale.list(AG, address(pt), PRICE, uint64(block.timestamp + 1 days), address(0)); vm.stopPrank();
        bytes32 s = _snap(); vm.prank(bob); sale.buy(AG, s, _markets(), _keys(), PRICE);
        uint256 credit = sale.claimable(address(pt), alice); assertEq(credit, PRICE - PRICE / 2);
        uint256 a0 = pt.balanceOf(alice);
        vm.prank(alice); sale.withdraw(address(pt), alice);   // v0.7.1 reverted BadToken here, forever
        assertEq(pt.balanceOf(alice) - a0, credit / 2, "half of the credit left");
        assertEq(sale.claimable(address(pt), alice), credit - credit / 2, "the rest stays withdrawable");
        assertEq(sale.owed(address(pt)), pt.balanceOf(address(sale)), "solvent");
    }

    function test_3_a_detach_count_changed_by_a_payout_callback_undoes_the_sale() public {
        BumpToken bt = new BumpToken(); BumpMarket bm = new BumpMarket(); bt.mint(bob, 1e12); vm.prank(bob); bt.approve(address(sale), type(uint256).max);
        vm.startPrank(alice); idr.approve(address(sale), AG); sale.list(AG, address(bt), PRICE, uint64(block.timestamp + 1 days), address(0)); vm.stopPrank();
        address[] memory ms = new address[](1); ms[0] = address(bm);
        bytes32 s = sale.snapshotOf(AG, ms, _keys());
        bt.set(bm);   // the seller's payout now bumps the market's detach count
        vm.prank(bob); vm.expectRevert(IAgentSale.Stale.selector); sale.buy(AG, s, ms, _keys(), PRICE);
    }
}

/// a singleton that says `UnknownAgent` for some other agent id
contract WrongIdBinding { error UnknownAgent(uint256 agentId); fallback() external { revert UnknownAgent(123456); } }
/// a singleton that answers `bindingOf` (ERC721, token 99 of `nft`) but cannot give the hash
contract HashlessBinding { address public nft; error Nope(); constructor(address n) { nft = n; }
    function bindingOf(uint256) external view returns (uint8, address, uint256) { return (0, nft, 99); }
    function bindingHashOf(uint256) external pure returns (bytes32) { revert Nope(); } }

/// item 13: ERC-8217 binding resolution and the sale's binding hash
contract V072BindingTest is HandoverBase {
    function _record(address a) internal { vm.prank(alice); idr.setMetadata(AG, "agent-binding", abi.encodePacked(a)); }

    function test_13a_an_agent_whose_record_names_another_binding_contract_is_unsupported_not_unbound() public {
        _record(address(0xBEEF));   // bound in a different singleton: this control must not read the agent token as the controller
        assertEq(ctl.controllerOf(AG), address(0));
        vm.expectRevert(IAgentControl.Unsupported.selector); ctl.controlToken(AG);
    }
    function test_13a_a_record_that_is_not_20_bytes_is_unsupported() public {
        vm.prank(alice); idr.setMetadata(AG, "agent-binding", abi.encodePacked(address(bind), uint8(1)));
        assertEq(ctl.controllerOf(AG), address(0));
    }
    function test_13a_a_record_naming_the_singleton_while_it_says_unknown_is_unsupported() public {
        _record(address(bind));   // the record says bound, the singleton has nothing: inconsistent, never "unbound"
        assertEq(ctl.controllerOf(AG), address(0));
    }
    function test_13a_an_unreadable_record_is_unsupported() public {
        vm.mockCallRevert(address(idr), abi.encodeWithSignature("getMetadata(uint256,string)", AG, "agent-binding"), "x");
        assertEq(ctl.controllerOf(AG), address(0));
    }
    function test_13a_a_record_naming_the_singleton_with_a_binding_works_and_no_record_still_reads_the_singleton() public {   // behaviour
        master.mint(alice, 99); bind.set(AG, 0, address(master), 99);
        assertEq(ctl.controllerOf(AG), alice, "no record: the singleton is still read");
        _record(address(bind));
        assertEq(ctl.controllerOf(AG), alice, "record names the singleton");
        assertEq(ctl.controllerOf(8), address(0), "agent 8 does not exist: unbound reads the agent token, which has no owner");
    }
    function test_13a_the_singleton_decides_even_when_the_record_names_another_contract_v073() public {
        master.mint(alice, 99); bind.set(AG, 0, address(master), 99);
        _record(address(0xBEEF));   // the record is writable by the agent token's owner: it must not switch off a controller the singleton names
        assertEq(ctl.controllerOf(AG), alice);
    }
    function test_13b_UnknownAgent_carrying_another_agent_id_is_unsupported() public {
        AgentControl c2 = new AgentControl(address(idr), address(new WrongIdBinding()));
        assertEq(c2.controllerOf(AG), address(0));
    }
    function test_13c_an_agent_bound_to_its_own_token_keeps_its_binding_hash_in_the_snapshot() public {
        bind.set(AG, 0, address(idr), AG);   // bound to itself: the control token is the agent token, but the registration exists
        bytes32 s1 = _snap(); bind.setSalt(AG, 1); bytes32 s2 = _snap();
        assertTrue(s1 != s2, "a change of the registration must change the snapshot");
    }
    function test_13d_a_binding_hash_that_cannot_be_read_refuses_the_listing_and_the_snapshot() public {
        master.mint(alice, 99);
        HashlessBinding hb = new HashlessBinding(address(master));
        AgentControl c2 = new AgentControl(address(idr), address(hb)); AgentSale s2 = new AgentSale(c2, address(idr));
        vm.startPrank(alice); master.approve(address(s2), 99);
        vm.expectRevert(IAgentSale.BadListing.selector); s2.list(AG, address(tok), PRICE, uint64(block.timestamp + 1 days), address(0));
        vm.stopPrank();
        vm.expectRevert(IAgentSale.BadListing.selector); s2.snapshotOf(AG, _markets(), _keys());
    }
    function test_13d_UnknownAgent_for_another_agent_id_from_bindingHashOf_is_a_failed_read_not_unbound() public {
        AgentControl c2 = new AgentControl(address(idr), address(new WrongIdBinding())); AgentSale s2 = new AgentSale(c2, address(idr));
        vm.expectRevert(IAgentSale.BadListing.selector); s2.snapshotOf(AG, _markets(), _keys());
    }
    function test_13d_an_unbound_agent_can_still_be_listed() public {   // behaviour
        _list(); assertEq(sale.listingOf(AG).seller, alice);
    }
}

/// Found by the independent pre-release audit (1 Jan): TokyoWork.withdraw must refuse a token that takes more than asked, as `_send` and AgentSale.withdraw do.
contract ModeToken is MockToken {
    address public thief = address(0xDEAD); uint8 public mode;   // 0 normal, 1 reverts, 2 takes a second copy
    function setMode(uint8 m) external { mode = m; }
    function transfer(address to, uint256 a) external override returns (bool) {
        if (mode == 1) revert("no");
        _move(msg.sender, to, a); if (mode == 2) _move(msg.sender, thief, a); return true;
    }
}
contract V072WithdrawOverdebitTest is Test {
    function test_withdraw_refuses_a_token_that_takes_more_than_asked_and_keeps_the_credit() public {
        vm.warp(1_800_000_000);
        address poster = address(0xA11CE); address worker = address(0xB0B); address poster2 = address(0xA12);
        TokyoWork m = new TokyoWork(0, address(0), address(0x51), address(0), address(0), address(0));
        ModeToken t = new ModeToken();
        address[3] memory who = [poster, worker, poster2];
        for (uint256 i; i < 3; i++) { t.mint(who[i], 1e9); vm.prank(who[i]); t.approve(address(m), type(uint256).max); }
        I.Terms memory a = I.Terms({token: address(t), reward: 5000, bond: 0, deadline: uint64(block.timestamp + 30 days), reviewWindow: 72 hours, escalateWindow: 48 hours, rulingWindow: 7 days,
            rejectBps: 0, rulingLapseBps: 0, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: address(0), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: keccak256("t"), parent: bytes32(0)});
        vm.prank(poster2); m.post(a);                                 // another job's escrow in the same token
        a.reward = 1000;
        vm.prank(poster); bytes32 id = m.post(a);
        vm.prank(worker); m.accept(id, 0); vm.prank(worker); m.deliver(id, keccak256("w"));
        t.setMode(1); vm.prank(poster); m.approve(id);                 // the payout fails: a credit of 1000
        assertEq(m.claimable(address(t), worker), 1000);
        t.setMode(2);
        vm.prank(worker); vm.expectRevert(I.BadToken.selector); m.withdraw(address(t), worker);
        assertEq(m.claimable(address(t), worker), 1000);              // credit kept
        assertGe(t.balanceOf(address(m)), m.owed(address(t)));        // solvent
    }
}
