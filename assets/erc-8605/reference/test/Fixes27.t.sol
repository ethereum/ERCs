// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {PanelArbiter} from "../src/PanelArbiter.sol";
import {ITokyoWork as I, ITokyoWorkReputation} from "../src/ITokyoWork.sol";
import {MockToken, MockRegistry, MockTender} from "./Mocks.sol";
import {SplitWorker} from "../src/SplitWorker.sol";

/// @dev USDT style: approve, transfer and transferFrom return nothing.
contract NoReturnToken {
    mapping(address => uint256) public balanceOf; mapping(address => mapping(address => uint256)) public allowance;
    function mint(address to, uint256 a) external { balanceOf[to] += a; }
    function approve(address s, uint256 a) external { allowance[msg.sender][s] = a; }
    function transfer(address to, uint256 a) external { balanceOf[msg.sender] -= a; balanceOf[to] += a; }
    function transferFrom(address f, address t, uint256 a) external { allowance[f][msg.sender] -= a; balanceOf[f] -= a; balanceOf[t] += a; }
}

/// @dev A worker contract that claims everyone is a member.
contract LiarWorker {
    function isMember(address) external pure returns (bool) { return true; }
    function accept(TokyoWork m, bytes32 id) external { m.accept(id, 0); }
    function deliver(TokyoWork m, bytes32 id) external { m.deliver(id, keccak256("junk")); }
    function dispute(TokyoWork m, bytes32 id) external { m.dispute(id); }
}

/// @dev Honest on transferFrom; `transfer` says true and moves nothing.
contract LyingToken {
    mapping(address => uint256) public balanceOf; mapping(address => mapping(address => uint256)) public allowance;
    function mint(address to, uint256 a) external { balanceOf[to] += a; }
    function approve(address s, uint256 a) external returns (bool) { allowance[msg.sender][s] = a; return true; }
    function transferFrom(address f, address t, uint256 a) external returns (bool) { allowance[f][msg.sender] -= a; balanceOf[f] -= a; balanceOf[t] += a; return true; }
    function transfer(address, uint256) external pure returns (bool) { return true; }
}

/// @dev A token whose `transfer` first calls a hook (as an ERC-777 style token does), then moves the funds.
contract HookToken {
    mapping(address => uint256) public balanceOf; address public target; bool public hookRan; bool public hookReentered;
    function mint(address to, uint256 a) external { balanceOf[to] += a; }
    function arm(address t) external { target = t; }
    function transfer(address to, uint256 a) external returns (bool) {
        if (target != address(0)) { hookRan = true; (bool ok,) = target.call(abi.encodeWithSignature("distribute(address)", address(this))); hookReentered = ok; target = address(0); }
        balanceOf[msg.sender] -= a; balanceOf[to] += a; return true;
    }
}

/// @dev Regression tests for three text-against-code differences reported by a reader of v0.6. Each asserts the GOOD behaviour.
contract Fixes27Test is Test {
    TokyoWork m; MockToken tok; MockRegistry reg;
    address poster = address(0xA1); address worker = address(0xB0B); address arb = address(0xA2B);
    address v1 = address(0xC1); address v2 = address(0xC2); address v3 = address(0xC3);
    uint256 constant R = 100e6;

    function setUp() public {
        vm.warp(1_800_000_000);
        reg = new MockRegistry(); tok = new MockToken();
        m = new TokyoWork(0, address(0), address(0x51), address(0), address(reg), address(0));
        address[4] memory who = [poster, worker, v1, v2];
        for (uint256 i; i < 4; i++) { tok.mint(who[i], 1e12); vm.prank(who[i]); tok.approve(address(m), type(uint256).max); }
    }
    function _post(address arbiter) internal returns (bytes32 id) {
        I.Terms memory t = I.Terms({token: address(tok), reward: R, bond: 0, deadline: uint64(block.timestamp + 3 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 1 days,
            rejectBps: 0, rulingLapseBps: 5_000, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: arbiter, admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: keccak256("c"), parent: bytes32(0)});
        vm.prank(poster); id = m.post(t);
    }
    function _delivered(address arbiter) internal returns (bytes32 id) {
        id = _post(arbiter);
        vm.prank(worker); m.accept(id, 0);
        vm.prank(worker); m.deliver(id, keccak256("w"));
    }

    // a ruling pointer needs a real dispute
    function test_ruling_pointer_refused_on_a_job_that_never_went_to_dispute() public {
        bytes32 c = _post(arb); vm.prank(poster); m.cancel(c);                                   // cancelled
        vm.prank(arb); vm.expectRevert(I.BadStatus.selector); m.annotate(c, 4, "x");
        bytes32 a = _delivered(arb); vm.prank(poster); m.approve(a);                              // approved
        vm.prank(arb); vm.expectRevert(I.BadStatus.selector); m.annotate(a, 4, "x");
        bytes32 s = _delivered(arb); vm.warp(vm.getBlockTimestamp() + 1 days); m.claimAfterSilence(s);   // paid by silence
        vm.prank(arb); vm.expectRevert(I.BadStatus.selector); m.annotate(s, 4, "x");
        bytes32 r = _delivered(arb); vm.prank(poster); m.reject(r, keccak256("no"));
        vm.warp(vm.getBlockTimestamp() + 1 days); m.settleRejection(r);                                  // rejection nobody disputed
        vm.prank(arb); vm.expectRevert(I.BadStatus.selector); m.annotate(r, 4, "x");
        bytes32 e = _post(arb); vm.warp(vm.getBlockTimestamp() + 4 days); m.expire(e);                   // expired
        vm.prank(arb); vm.expectRevert(I.BadStatus.selector); m.annotate(e, 4, "x");
    }
    function test_ruling_pointer_allowed_while_disputed_and_after_a_ruling_or_a_lapsed_ruling() public {
        bytes32 id = _delivered(arb); vm.prank(poster); m.reject(id, keccak256("no")); vm.prank(worker); m.dispute(id);
        vm.prank(arb); m.annotate(id, 4, "while disputed");
        vm.prank(arb); m.resolve(id, 7_000);
        vm.prank(arb); m.annotate(id, 4, "after ruling");
        bytes32 l = _delivered(arb); vm.prank(poster); m.reject(l, keccak256("no")); vm.prank(worker); m.dispute(l);
        vm.warp(block.timestamp + 1 days); m.settleLapsedRuling(l);
        vm.prank(arb); m.annotate(l, 4, "after lapse");
    }

    // a panel member cannot be the worker a job is reserved for
    function test_reserve_refuses_a_member_of_the_panel_arbiter() public {
        address[] memory pm = new address[](3); pm[0] = v1; pm[1] = v2; pm[2] = v3;
        PanelArbiter pan = new PanelArbiter(m, pm, 2);
        bytes32 id = _post(address(pan));
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.reserve(id, v1, uint64(block.timestamp + 1 days));
        vm.prank(poster); m.reserve(id, worker, uint64(block.timestamp + 1 days));              // an outsider is fine
    }
    function test_reserveFromTender_refuses_the_arbiter_and_a_panel_member_as_winner() public {
        address[] memory pm = new address[](3); pm[0] = v1; pm[1] = v2; pm[2] = v3;
        PanelArbiter pan = new PanelArbiter(m, pm, 2);
        bytes32 id = _post(address(pan));
        MockTender td = new MockTender();
        bytes32 ref = keccak256(abi.encode(block.chainid, address(m), id));
        td.set(poster, MockTender.Phase.Awarded, ref, v1, 90e6);
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.reserveFromTender(id, address(td), bytes32(uint256(1)));
        td.set(poster, MockTender.Phase.Awarded, ref, worker, 90e6);
        vm.prank(poster); m.reserveFromTender(id, address(td), bytes32(uint256(1)));
    }

    // a token that says true and moves nothing: the payout becomes a credit, and withdraw refuses without burning it
    function test_a_lying_payout_token_is_credited_not_paid_and_withdraw_keeps_the_credit() public {
        LyingToken lt = new LyingToken();
        lt.mint(poster, 1e12); vm.prank(poster); lt.approve(address(m), type(uint256).max);
        I.Terms memory t = I.Terms({token: address(lt), reward: R, bond: 0, deadline: uint64(block.timestamp + 3 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 1 days,
            rejectBps: 0, rulingLapseBps: 5_000, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: address(0), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: keccak256("c"), parent: bytes32(0)});
        vm.prank(poster); bytes32 id = m.post(t);
        vm.prank(worker); m.accept(id, 0); vm.prank(worker); m.deliver(id, keccak256("w"));
        vm.prank(poster); m.approve(id);
        assertEq(m.claimable(address(lt), worker), R, "credited, not silently burned");
        vm.prank(worker); vm.expectRevert(); m.withdraw(address(lt), worker);
        assertEq(m.claimable(address(lt), worker), R, "the failed withdraw did not burn the credit");
    }

    // a hook token cannot re-enter distribute while a team withdrawal is in flight
    function test_split_worker_blocks_reentry_through_a_token_hook() public {
        HookToken ht = new HookToken();
        address a = address(0xA1A); address b = address(0xB1B);
        address[] memory mem = new address[](2); mem[0] = a; mem[1] = b;
        uint16[] memory sh = new uint16[](2); sh[0] = 5000; sh[1] = 5000;
        SplitWorker team = new SplitWorker(m, mem, sh);
        ht.mint(address(team), 1000);
        team.distribute(address(ht));
        ht.arm(address(team));
        vm.prank(a); team.withdraw(address(ht), a);
        assertTrue(ht.hookRan()); assertFalse(ht.hookReentered(), "distribute must revert while a withdrawal is running");
        assertEq(team.pending(b, address(ht)), 500);
        vm.prank(b); team.withdraw(address(ht), b);                                               // the other member is not robbed
        assertEq(ht.balanceOf(b), 500);
    }

    // L1: the sink can neither post nor take a job
    function test_the_sink_can_neither_post_nor_accept() public {
        address sinkAddr = address(0x51); tok.mint(sinkAddr, 1e12); vm.prank(sinkAddr); tok.approve(address(m), type(uint256).max);
        I.Terms memory t = I.Terms({token: address(tok), reward: R, bond: 0, deadline: uint64(block.timestamp + 3 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 1 days,
            rejectBps: 0, rulingLapseBps: 5_000, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: address(0), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: keccak256("c"), parent: bytes32(0)});
        vm.prank(sinkAddr); vm.expectRevert(I.BadTerms.selector); m.post(t);
        bytes32 id = _post(address(0));
        vm.prank(sinkAddr); vm.expectRevert(I.SelfDeal.selector); m.accept(id, 0);
    }
    // a credit sent to the market itself could never come out
    function test_withdraw_to_the_market_itself_is_refused() public {
        LyingToken lt = new LyingToken(); lt.mint(address(m), 0);
        vm.prank(worker); vm.expectRevert(); m.withdraw(address(tok), address(m));
    }
    // state clock starts at post
    function test_stateAt_is_set_at_post() public {
        bytes32 id = _post(address(0)); assertEq(m.getJob(id).stateAt, uint64(block.timestamp));
    }

    function _team() internal returns (SplitWorker team) {
        address a = address(0xA1A); address b = address(0xB1B);
        address[] memory mem = new address[](2); mem[0] = a; mem[1] = b;
        uint16[] memory sh = new uint16[](2); sh[0] = 5000; sh[1] = 5000;
        team = new SplitWorker(m, mem, sh);
    }
    // A1: nobody becomes a team member without saying so
    function test_split_worker_membership_needs_consent() public {
        SplitWorker team = _team();
        assertFalse(team.isMember(address(0xA1A)), "listed is not a member yet");
        vm.prank(address(0xDEAD)); vm.expectRevert(SplitWorker.NotMember.selector); team.join();   // not listed
        vm.prank(address(0xA1A)); team.join();
        assertTrue(team.isMember(address(0xA1A))); assertFalse(team.isMember(address(0xB1B)));
    }
    // C3: a USDT style token that returns nothing from approve can still be used for a bonded job
    function test_split_worker_accepts_a_bonded_job_in_a_no_return_token() public {
        NoReturnToken nt = new NoReturnToken();
        address a = address(0xA1A);
        nt.mint(poster, 1e12); nt.mint(a, 1e12);
        vm.prank(poster); nt.approve(address(m), type(uint256).max);
        SplitWorker team = _team(); vm.prank(a); team.join(); vm.prank(address(0xB1B)); team.join();   // v0.7.1: every listed member joins before the team accepts
        I.Terms memory t = I.Terms({token: address(nt), reward: R, bond: 10e6, deadline: uint64(block.timestamp + 3 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 1 days,
            rejectBps: 0, rulingLapseBps: 5_000, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: address(0), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: keccak256("c"), parent: bytes32(0)});
        vm.prank(poster); bytes32 id = m.post(t);
        vm.prank(a); nt.approve(address(team), 10e6);
        vm.prank(a); team.accept(id, 0);
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Active));
    }
    // C2: team credit goes elsewhere only if every member agrees
    function test_split_worker_rescue_needs_every_member() public {
        SplitWorker team = _team();
        vm.prank(address(0xA1A)); team.join(); vm.prank(address(0xB1B)); team.join();
        address clean = address(0xC1EA);
        vm.prank(address(0xA1A)); team.approveRescue(clean);
        vm.expectRevert(SplitWorker.NotMember.selector); team.claimCredit(address(tok), clean);
        vm.prank(address(0xB1B)); team.approveRescue(clean);
        assertEq(team.rescueVotes(clean), 2);
        vm.expectRevert(); team.claimCredit(address(tok), clean);                                  // allowed now, but there is no credit to move
    }
    // F-P1: a worker contract that claims everyone is a member cannot lock the panel out
    function test_a_worker_that_claims_every_voter_cannot_disable_the_panel() public {
        LiarWorker lw = new LiarWorker(); address v3b = address(0xC3);
        tok.mint(address(lw), 1e12); vm.prank(address(lw)); tok.approve(address(m), type(uint256).max);
        address[] memory pm = new address[](3); pm[0] = v1; pm[1] = v2; pm[2] = v3b; PanelArbiter pan = new PanelArbiter(m, pm, 2);
        bytes32 id = _post(address(pan));
        lw.accept(m, id); lw.deliver(m, id);
        vm.prank(poster); m.reject(id, keccak256("bad")); lw.dispute(m, id);
        vm.prank(v1); pan.vote(id, false); vm.prank(v2); pan.vote(id, false);                       // both votes land and the panel rules
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Rejected));
    }
    // EE3: the reputation interface is claimed only with both registries
    function test_reputation_interface_needs_both_registries() public {
        TokyoWork n = new TokyoWork(0, address(0), address(0x51), address(0xBEEF), address(0), address(0));
        assertFalse(n.supportsInterface(type(ITokyoWorkReputation).interfaceId));
    }
}