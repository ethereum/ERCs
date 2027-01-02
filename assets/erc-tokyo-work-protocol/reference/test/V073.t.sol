// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {ITokyoWork as I} from "../src/ITokyoWork.sol";
import {Erc8183ReadAdapter as A} from "../src/Erc8183ReadAdapter.sol";
import {SplitWorker} from "../src/SplitWorker.sol";
import {IAgentSale} from "../src/IAgentHandover.sol";
import {V072Test, V072BindingTest, Grp, TeamMock} from "./V072.t.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {AgentControl} from "../src/AgentControl.sol";
import {MockToken, MockRegistry} from "./Mocks.sol";
import {MockIdentity, MockBinding, MockNFT} from "./AgentMocks.sol";
import {Test} from "forge-std/Test.sol";
/// a group that is also a signer: says yes to any signature, and lists its members
contract GrpSigner { mapping(address => bool) public isMember; function add(address a) external { isMember[a] = true; } function isValidSignature(bytes32, bytes calldata) external pure returns (bytes4) { return 0x1626ba7e; } }
interface IRetry3 { function retryFeedback(bytes32 id) external; function feedbackDue(bytes32 id) external view returns (uint8); }

/// v0.7.3 tests: each fails on v0.7.2. Findings from review round 3 and round 4 (see CHANGES-V0.7.3.md).
contract V073Test is V072Test {
    function _claim(uint256 reward, uint16 silence) internal returns (bytes32 id, uint256 paid) {
        id = _delivered(_t(reward, silence), 5);
        uint256 before = tok.balanceOf(worker);
        vm.warp(block.timestamp + 72 hours); vm.prank(worker); m.claimAfterSilence(id);
        paid = tok.balanceOf(worker) - before;
    }

    // ---- the ERC-8183 adapter's budget is the amount paid, also for a silence share that rounded up (round 4, five agents)
    function test_adapter_budget_is_the_amount_paid_for_silence_1001_at_5000() public {
        A a = new A(m); (, uint256 paid) = _claim(1001, 5000);
        assertEq(paid, 501); assertEq(a.getJob(0).budget, 501, "budget must equal the amount paid");
    }
    function test_adapter_budget_is_the_amount_paid_for_silence_3000_at_5001() public {
        A a = new A(m); (, uint256 paid) = _claim(3000, 5001);
        assertEq(paid, 1501); assertEq(a.getJob(0).budget, 1501);
    }
    function test_adapter_budget_is_the_amount_paid_for_silence_12345_at_5000() public {
        A a = new A(m); (, uint256 paid) = _claim(12345, 5000);
        assertEq(paid, 6173); assertEq(a.getJob(0).budget, 6173);
    }
    function test_adapter_budget_is_unchanged_for_a_non_silence_partial() public {
        A a = new A(m);
        I.Terms memory t = _t(1001, 10_000); t.rejectBps = 5000;
        vm.prank(poster); bytes32 id = m.post(t); vm.prank(worker); m.accept(id, 0); vm.prank(worker); m.deliver(id, keccak256("w"));
        vm.prank(poster); m.reject(id, keccak256("no")); m.settleRejection(id);
        uint256 paid = tok.balanceOf(worker) - (1e12);
        assertEq(a.getJob(0).budget, paid, "an approved partial is exact");
    }

    // ---- a silence settlement writes no reputation mark, not even at 10000 bps (round 3, Strider)
    function test_silence_writes_no_mark_even_at_full_pay() public {
        (bytes32 id,) = _claim(1000, 10_000);
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Paid)); assertEq(reg.n(), 0);
    }
    function test_an_approval_still_writes_the_paid_mark() public {
        vm.prank(poster); bytes32 id = m.post(_t(1000, 10_000));
        vm.prank(worker); m.accept(id, 5); vm.prank(worker); m.deliver(id, keccak256("w"));
        vm.prank(poster); m.approve(id);
        assertEq(reg.n(), 1);
    }

    // ---- a team that lists the parent poster cannot take the helper job (round 4, four agents)
    function test_team_listing_the_parent_poster_cannot_accept_the_helper_job() public {
        I.Terms memory t = _t(1000e6, 10_000);
        vm.prank(poster); bytes32 p = m.post(t); vm.prank(worker); m.accept(p, 0);
        I.Terms memory c = _t(100e6, 10_000); c.deadline = uint64(block.timestamp + 15 days);
        vm.prank(worker); bytes32 child = m.postSub(p, c);
        SplitWorker sw = _team(poster, other);
        vm.prank(other); vm.expectRevert(I.SelfDeal.selector); sw.accept(child, 0);
    }
    function test_a_team_without_the_parent_poster_still_accepts_the_helper_job() public {
        I.Terms memory t = _t(1000e6, 10_000);
        vm.prank(poster); bytes32 p = m.post(t); vm.prank(worker); m.accept(p, 0);
        I.Terms memory c = _t(100e6, 10_000); c.deadline = uint64(block.timestamp + 15 days);
        vm.prank(worker); bytes32 child = m.postSub(p, c);
        SplitWorker sw = _team(other, address(0xD00D));
        vm.prank(other); sw.accept(child, 0);
        assertEq(uint8(m.statusOf(child)), uint8(I.Status.Active));
    }

    // ---- a mark that failed to write counts as open for the agent until it is written (round 4, Tessera Desk): the sale refuses, and the snapshot shows it
    function test_a_parked_feedback_mark_counts_as_an_open_job_until_it_is_written() public {
        vm.prank(poster); bytes32 id = m.post(_t(1000, 10_000));
        vm.prank(worker); m.accept(id, 5);
        assertEq(m.openJobsOf(5), 1);
        reg.setMode(1);                                   // the registry refuses the market
        vm.warp(block.timestamp + 31 days); m.expire(id);   // the worker never delivered: an 'unpaid' mark is due
        assertEq(IRetry3(address(m)).feedbackDue(id), 2);
        assertEq(m.openJobsOf(5), 1, "a mark still due keeps the agent 'open'");
        reg.setMode(0); IRetry3(address(m)).retryFeedback(id);
        assertEq(reg.n(), 1); assertEq(m.openJobsOf(5), 0, "written: the agent is free to be sold");
        assertEq(IRetry3(address(m)).feedbackDue(id), 0);
    }
    function test_a_retry_that_fails_again_keeps_the_count() public {
        vm.prank(poster); bytes32 id = m.post(_t(1000, 10_000));
        vm.prank(worker); m.accept(id, 5);
        reg.setMode(1); vm.warp(block.timestamp + 31 days); m.expire(id);
        IRetry3(address(m)).retryFeedback(id);
        assertEq(m.openJobsOf(5), 1); assertEq(IRetry3(address(m)).feedbackDue(id), 2);
    }

    // ---- a group that is the poster, the admitter or the sink cannot hire, screen or collect for its own member (round 4, Nemo and Levi)
    function test_a_poster_group_cannot_hire_its_own_member() public {
        Grp g = new Grp(); vm.etch(poster, address(g).code); Grp(poster).add(worker);
        vm.prank(poster); bytes32 id = m.post(_t(1000e6, 10_000));
        vm.prank(worker); vm.expectRevert(I.SelfDeal.selector); m.accept(id, 0);
        vm.prank(other); m.accept(id, 0);   // control: anyone outside the group can
    }
    function test_a_sink_group_cannot_take_a_job_and_collect_its_own_forfeit() public {
        Grp g = new Grp(); TokyoWork m2 = new TokyoWork(0, address(0), address(g), address(reg), address(reg), address(0));
        g.add(worker); vm.prank(poster); tok.approve(address(m2), type(uint256).max); vm.prank(worker); tok.approve(address(m2), type(uint256).max);
        vm.prank(poster); bytes32 id = m2.post(_t(1000e6, 10_000));
        vm.prank(worker); vm.expectRevert(I.SelfDeal.selector); m2.accept(id, 0);
    }
    // ---- round 4, Nemo (30977): the admitter's group screens its own member in
    function test_an_admitter_group_cannot_screen_its_own_member_in() public {
        GrpSigner g = new GrpSigner(); g.add(worker);
        I.Terms memory t = _t(1000e6, 10_000); t.admitter = address(g);
        vm.prank(poster); bytes32 id = m.post(t);
        uint64 dl = uint64(block.timestamp + 1 hours);
        vm.prank(worker); vm.expectRevert(I.SelfDeal.selector); m.acceptWithAdmission(id, 0, dl, hex"00");
        vm.prank(other); m.acceptWithAdmission(id, 0, dl, hex"00");   // control: a worker outside the group is admitted
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Active));
    }
    function test_a_reservation_for_a_member_of_the_poster_group_is_refused() public {
        Grp g = new Grp(); vm.etch(poster, address(g).code); Grp(poster).add(worker);
        vm.prank(poster); bytes32 id = m.post(_t(1000e6, 10_000));
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.reserve(id, worker, uint64(block.timestamp + 1 days));
    }
}

/// the agent-binding record and the sale's reserved key
contract V073BindingTest is V072BindingTest {
    function test_the_token_owner_cannot_switch_off_a_bound_controller_with_a_one_byte_record() public {
        master.mint(bob, 99); bind.set(AG, 0, address(master), 99);
        assertEq(ctl.controllerOf(AG), bob);
        vm.prank(alice); idr.setMetadata(AG, "agent-binding", hex"00");
        assertEq(ctl.controllerOf(AG), bob, "the singleton decides");
    }
    function test_listing_the_reserved_agentWallet_key_is_refused() public {
        string[] memory ks = new string[](1); ks[0] = "agentWallet";
        vm.prank(alice); idr.approve(address(sale), AG);
        vm.prank(alice); sale.list(AG, address(tok), PRICE, uint64(block.timestamp + 1 days), address(0));
        vm.expectRevert(IAgentSale.BadListing.selector); sale.snapshotOf(AG, _markets(), ks);
    }

    // ---- the latch (v0.7.3): once the record was seen naming another contract, erasing it does not make the agent look unbound
    function test_an_erased_record_still_reads_unbound_until_someone_observes_it() public {
        _record(address(0xBEEF));
        assertEq(ctl.controllerOf(AG), address(0), "bound elsewhere: unsupported");
        vm.prank(alice); idr.setMetadata(AG, "agent-binding", "");
        assertEq(ctl.controllerOf(AG), alice, "the documented limit: nobody looked while the record stood");
    }
    function test_observe_makes_an_erased_record_stay_unsupported() public {
        _record(address(0xBEEF));
        assertTrue(ctl.observe(AG));
        vm.prank(alice); idr.setMetadata(AG, "agent-binding", "");
        assertEq(ctl.controllerOf(AG), address(0), "latched: erasing gains nothing");
        assertTrue(ctl.observe(AG));
    }
    function test_observe_does_nothing_for_an_unbound_agent_or_a_record_naming_the_singleton() public {
        assertFalse(ctl.observe(AG));                    // no record
        _record(address(bind)); assertFalse(ctl.observe(AG));   // names this singleton
        vm.prank(alice); idr.setMetadata(AG, "agent-binding", hex"00"); assertFalse(ctl.observe(AG));   // malformed: may be transient, never latched
        vm.prank(alice); idr.setMetadata(AG, "agent-binding", ""); assertEq(ctl.controllerOf(AG), alice);
    }
}

/// round 4, Tessera Desk (30985), item 3: the ERC-8004 token owner writes one byte to the record, then tries to detach the controller's live job
contract V073DetachTest is Test {
    function test_a_one_byte_record_does_not_let_the_token_owner_detach_the_controllers_job() public {
        vm.warp(1_800_000_000);
        address alice = address(0xA11CE); address bob = address(0xB0B); address carol = address(0xCA201);
        MockIdentity idr = new MockIdentity(); MockBinding bind = new MockBinding(); MockNFT master = new MockNFT();
        AgentControl ctl = new AgentControl(address(idr), address(bind));
        MockToken tok = new MockToken(); MockRegistry rep = new MockRegistry();
        TokyoWork work = new TokyoWork(0, address(0), address(0x51), address(rep), address(idr), address(ctl));
        idr.mint(alice, 7); master.mint(bob, 99); bind.set(7, 0, address(master), 99);   // bound to an NFT bob holds; alice holds only the ERC-8004 token
        tok.mint(carol, 1e12); vm.prank(carol); tok.approve(address(work), type(uint256).max);
        I.Terms memory t = I.Terms({token: address(tok), reward: 1e6, bond: 0, deadline: uint64(block.timestamp + 30 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 1 days, rejectBps: 1000, rulingLapseBps: 10_000, forfeitToPosterBps: 5000, silenceBps: 10_000, arbiter: address(0xA2B), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: bytes32(0), parent: bytes32(0)});
        vm.prank(carol); bytes32 job = work.post(t);
        vm.prank(bob); work.accept(job, 7);
        vm.prank(alice); idr.setMetadata(7, "agent-binding", hex"00");
        assertEq(ctl.controllerOf(7), bob, "the singleton decides");
        vm.prank(alice); vm.expectRevert(I.BadAgent.selector); work.detachAgent(job);
        assertEq(work.openJobsOf(7), 1);
    }
}
