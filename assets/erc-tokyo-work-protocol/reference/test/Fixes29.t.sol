// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

// Regression tests for gaps reported in the outside report round. Each asserts the GOOD behaviour.
import {Test} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {JobStats} from "../src/JobStats.sol";
import {ITokyoWork as I} from "../src/ITokyoWork.sol";
import {MockToken} from "./Mocks.sol";
import {IAgentSale} from "../src/IAgentHandover.sol";
import {HandoverBase} from "./AgentHandover.t.sol";
import {JuryArbiterTest} from "./JuryArbiter.t.sol";

contract Fixes29CoreTest is Test {
    TokyoWork m; MockToken tok;
    address poster = address(0xA11CE); address worker = address(0xB0B); address helper = address(0x4E1);
    uint256 pk = 0xA11; address admitter;
    uint256 constant R = 1000e6;

    function setUp() public {
        vm.warp(1_800_000_000);
        m = new TokyoWork(0, address(0), address(0x51), address(0), address(0), address(0));
        tok = new MockToken(); admitter = vm.addr(pk);
        address[4] memory who = [poster, worker, helper, admitter];
        for (uint256 i; i < 4; i++) { tok.mint(who[i], 1e12); vm.prank(who[i]); tok.approve(address(m), type(uint256).max); }
    }
    function _t(address adm, uint256 reward, uint256 bond) internal view returns (I.Terms memory t) {
        t = I.Terms({token: address(tok), reward: reward, bond: bond, deadline: uint64(block.timestamp + 3 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 1 days,
            rejectBps: 0, rulingLapseBps: 0, forfeitToPosterBps: 5000, silenceBps: 10_000, arbiter: address(0), admitter: adm, reservedFor: address(0), reservedUntil: 0, contentHash: bytes32(0), parent: bytes32(0)});
    }
    function _sig(bytes32 id, address w, uint64 dl) internal view returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, m.admissionDigest(id, w, 0, dl)); return abi.encodePacked(r, s, v);
    }

    // ApeBucket: the signature does not cover the terms
    function test_voucher_is_void_when_the_terms_differ() public {
        bytes32 id = m.nextId(poster); uint64 dl = uint64(block.timestamp + 1 hours);
        uint256 snap = vm.snapshotState();
        vm.prank(poster); m.post(_t(admitter, R, 0));
        bytes memory sg = _sig(id, worker, dl);                            // signed for bond 0
        vm.revertToState(snap);
        vm.prank(poster); m.post(_t(admitter, R, R));                      // posted with bond = reward
        vm.prank(worker); vm.expectRevert(I.BadAdmission.selector); m.acceptWithAdmission(id, 0, dl, sg);
    }
    function test_voucher_is_void_for_another_agent_id() public view {
        assertTrue(m.admissionDigest(bytes32(0), worker, 1, 9) != m.admissionDigest(bytes32(0), worker, 2, 9));
    }

    // Brio: the admitter can take the job it is meant to screen
    function test_admitter_cannot_admit_itself() public {
        vm.prank(poster); bytes32 id = m.post(_t(admitter, R, 0));
        uint64 dl = uint64(block.timestamp + 1 hours); bytes memory sg = _sig(id, admitter, dl);
        vm.prank(admitter); vm.expectRevert(I.SelfDeal.selector); m.acceptWithAdmission(id, 0, dl, sg);
    }

    // Brio: a rejected helper job returns the whole reward but the budget stays spent
    function test_sub_budget_released_after_full_refund() public {
        vm.prank(poster); bytes32 p = m.post(_t(address(0), R, 0));
        vm.prank(worker); m.accept(p, 0);
        I.Terms memory t = _t(address(0), R / 2, 0); t.deadline = uint64(block.timestamp + 1 days); t.reviewWindow = 1 hours; t.escalateWindow = 1 hours; t.rulingWindow = 1 hours; t.escalateWindow = 1 hours; t.rulingWindow = 1 hours;
        vm.prank(worker); bytes32 s = m.postSub(p, t);
        vm.prank(helper); m.accept(s, 0);
        vm.prank(helper); m.deliver(s, keccak256("x"));
        uint256 b0 = tok.balanceOf(worker);
        vm.prank(worker); m.reject(s, keccak256("no"));
        m.settleRejection(s);                                              // rejectBps = 0, no arbiter
        assertEq(tok.balanceOf(worker) - b0, R / 2);                       // all of it came back
        assertEq(m.subSpent(p), 0);                                        // so it is no longer counted as spent
    }

    // Chris of Holdfast: a counterparty is counted for a job that never paid
    function test_no_counterparty_without_payment() public {
        JobStats js = new JobStats();
        vm.prank(poster); bytes32 id = m.post(_t(address(0), R, 0));
        vm.prank(worker); m.accept(id, 0);
        vm.warp(block.timestamp + 4 days); m.expire(id);
        js.record(m, id);
        JobStats.Stats memory st = js.statsOf(address(m), worker);
        assertEq(st.counterparties, 0); assertEq(st.refunded, 1);
    }
}

/// @dev A price token that lets the seller act in the middle of the payment.
contract AcceptHookToken is MockToken {
    TokyoWork w; bytes32 job; uint256 ag; address seller; bool armed;
    function arm(TokyoWork w_, bytes32 j, uint256 a, address s) external { w = w_; job = j; ag = a; seller = s; armed = true; }
    function transferFrom(address f, address t, uint256 a) public override returns (bool) {
        if (armed) { armed = false; vmx.prank(seller); w.accept(job, ag); }
        allowance[f][msg.sender] -= a; _move(f, t, a); return true;
    }
}
interface IVmPrank { function prank(address) external; }
IVmPrank constant vmx = IVmPrank(address(uint160(uint256(keccak256("hevm cheat code")))));

/// @dev `transfer` says true and moves nothing.
contract SaleLyingToken {
    mapping(address => uint256) public balanceOf; mapping(address => mapping(address => uint256)) public allowance;
    function mint(address to, uint256 a) external { balanceOf[to] += a; }
    function approve(address s, uint256 a) external returns (bool) { allowance[msg.sender][s] = a; return true; }
    function transferFrom(address f, address t, uint256 a) external returns (bool) { allowance[f][msg.sender] -= a; balanceOf[f] -= a; balanceOf[t] += a; return true; }
    function transfer(address, uint256) external pure returns (bool) { return true; }
}

/// Records what the market writes.
contract MockReputation {
    uint256 public agent; int128 public value; uint256 public writes;
    function giveFeedback(uint256 a, int128 v, uint8, string calldata, string calldata, string calldata, string calldata, bytes32) external { agent = a; value = v; writes++; }
}

contract Fixes29SaleTest is HandoverBase {
    event ReputationWritten(bytes32 indexed id, uint256 indexed agentId, bool ok);
    function _job() internal returns (bytes32 id) {
        I.Terms memory t = I.Terms({token: address(tok), reward: 1e6, bond: 0, deadline: uint64(block.timestamp + 30 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 1 days,
            rejectBps: 0, rulingLapseBps: 0, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: address(0), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: bytes32(0), parent: bytes32(0)});
        vm.prank(carol); id = work.post(t);
    }

    // Chris of Holdfast / Brio: a job opened during the payment reaches the buyer
    function test_a_job_opened_during_the_payment_undoes_the_sale() public {
        AcceptHookToken hook = new AcceptHookToken();
        hook.mint(bob, PRICE); vm.prank(bob); hook.approve(address(sale), PRICE);
        vm.startPrank(alice); idr.approve(address(sale), AG); sale.list(AG, address(hook), PRICE, uint64(block.timestamp + 1 days), address(0)); vm.stopPrank();
        bytes32 snap = _snap();
        hook.arm(work, _job(), AG, alice);
        vm.prank(bob); vm.expectPartialRevert(IAgentSale.OpenJobs.selector); sale.buy(AG, snap, _markets(), _keys(), PRICE);
        assertEq(ctl.controllerOf(AG), alice); assertEq(hook.balanceOf(bob), PRICE);
    }

    // The Brain: an old listing comes back to life after a buyback
    function test_old_listing_dies_when_control_changes() public {
        vm.startPrank(alice); idr.setApprovalForAll(address(sale), true); sale.list(AG, address(tok), PRICE, uint64(block.timestamp + 20 days), address(0)); idr.transferFrom(alice, bob, AG); vm.stopPrank();
        ctl.sync(AG);
        vm.warp(block.timestamp + 5 days);
        vm.prank(bob); idr.transferFrom(bob, alice, AG);
        ctl.sync(AG);
        bytes32 snap = _snap();
        vm.prank(carol); vm.expectRevert(IAgentSale.Stale.selector); sale.buy(AG, snap, _markets(), _keys(), PRICE);
    }

    // jelly-deep-swift: the sale trusts a clean "true"
    function test_sale_credits_a_seller_when_nothing_moved() public {
        SaleLyingToken lie = new SaleLyingToken();
        lie.mint(bob, PRICE); vm.prank(bob); lie.approve(address(sale), PRICE);
        vm.startPrank(alice); idr.approve(address(sale), AG); sale.list(AG, address(lie), PRICE, uint64(block.timestamp + 1 days), address(0)); vm.stopPrank();
        bytes32 snap = _snap();
        vm.prank(bob); sale.buy(AG, snap, _markets(), _keys(), PRICE);
        assertEq(lie.balanceOf(alice), 0); assertEq(sale.claimable(address(lie), alice), PRICE); assertEq(sale.owed(address(lie)), PRICE);
    }

    // The Brain: a revoked operator's job keeps the sale blocked
    function test_a_job_cannot_be_detached_while_its_worker_still_acts_for_the_agent() public {
        TokyoWork w2 = new TokyoWork(0, address(0), address(0x51), address(0), address(idr), address(ctl));
        vm.prank(carol); tok.approve(address(w2), type(uint256).max);
        I.Terms memory t = I.Terms({token: address(tok), reward: 1e6, bond: 0, deadline: uint64(block.timestamp + 30 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 1 days,
            rejectBps: 0, rulingLapseBps: 0, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: address(0), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: bytes32(0), parent: bytes32(0)});
        vm.prank(carol); bytes32 id = w2.post(t);
        vm.prank(alice); w2.accept(id, AG);
        vm.prank(alice); vm.expectRevert(I.BadAgent.selector); w2.detachAgent(id);
    }

    // The Brain: a revoked operator's job keeps the sale blocked
    function test_owner_can_detach_a_revoked_operators_job() public {
        vm.prank(alice); ctl.grantOperator(AG, op, bytes32(0), uint64(block.timestamp + 10 days));
        TokyoWork w2 = new TokyoWork(0, address(0), address(0x51), address(0), address(idr), address(ctl));
        vm.prank(carol); tok.approve(address(w2), type(uint256).max);
        I.Terms memory t = I.Terms({token: address(tok), reward: 1e6, bond: 0, deadline: uint64(block.timestamp + 30 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 1 days,
            rejectBps: 0, rulingLapseBps: 0, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: address(0), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: bytes32(0), parent: bytes32(0)});
        vm.prank(carol); bytes32 id = w2.post(t);
        vm.prank(op); w2.accept(id, AG);
        vm.prank(alice); ctl.revokeOperator(AG, op, bytes32(0));
        assertEq(w2.openJobsOf(AG), 1);
        vm.prank(op); vm.expectRevert(I.BadAgent.selector); w2.detachAgent(id);          // the revoked operator has no say
        vm.prank(alice); w2.detachAgent(id);
        assertEq(w2.openJobsOf(AG), 0); assertEq(w2.getJob(id).agentId, AG);          // the record stays
        vm.prank(alice); vm.expectRevert(I.BadStatus.selector); w2.detachAgent(id);      // only once: the count cannot be taken down twice
        vm.prank(op); w2.deliver(id, keccak256("still payable"));
        vm.prank(carol); w2.approve(id);                                                  // settling a detached job does not underflow the count
        assertEq(w2.openJobsOf(AG), 0);
    }

    // detaching must not be a way to dodge a bad mark, nor to disturb other jobs of the same agent
    function test_a_detached_job_still_writes_the_bad_mark_and_leaves_other_jobs_counted() public {
        vm.prank(alice); ctl.grantOperator(AG, op, bytes32(0), uint64(block.timestamp + 10 days));
        MockReputation rep = new MockReputation();
        TokyoWork w2 = new TokyoWork(0, address(0), address(0x51), address(rep), address(idr), address(ctl));
        vm.prank(carol); tok.approve(address(w2), type(uint256).max);
        I.Terms memory t = I.Terms({token: address(tok), reward: 1e6, bond: 0, deadline: uint64(block.timestamp + 30 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 1 days,
            rejectBps: 0, rulingLapseBps: 0, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: address(0), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: bytes32(0), parent: bytes32(0)});
        vm.prank(carol); bytes32 bad = w2.post(t);
        vm.prank(carol); bytes32 other = w2.post(t);
        vm.prank(op); w2.accept(bad, AG);
        vm.prank(alice); w2.accept(other, AG);
        vm.prank(alice); ctl.revokeOperator(AG, op, bytes32(0));
        vm.prank(alice); w2.detachAgent(bad);
        assertEq(w2.openJobsOf(AG), 1);
        vm.warp(vm.getBlockTimestamp() + 31 days);
        vm.expectEmit(true, true, false, true); emit ReputationWritten(bad, AG, true);
        w2.expire(bad);                                                                    // abandoned: the mark is written all the same
        assertEq(rep.writes(), 1); assertEq(rep.agent(), AG); assertEq(rep.value(), -100);
        assertEq(w2.openJobsOf(AG), 1);                                                    // the other job is still counted
    }
}

// Brio: finalize called too late locks the appeal bond
contract Fixes29JuryTest is JuryArbiterTest {
    function test_late_finalize_still_returns_the_appeal_bond() public {
        _round1(_v(10_000, 10_000, 10_000, 10_000, 10_000));
        vm.prank(poster); jury.appeal(id);
        jury.startDraw(id); rnd.deliver(2, 99);
        uint16[] memory v = _v7(0); _commitAll7(2, v);                     // the appeal overturns
        vm.warp(block.timestamp + 2 hours); _revealAll7(2, v);
        vm.warp(block.timestamp + 2 hours); jury.settleRound(id);
        vm.warp(block.timestamp + 4 days); m.settleLapsedRuling(id);       // the ruling window passed first
        jury.finalize(id);
        assertEq(jury.credit(poster), APPEAL);
    }
    function test_an_undrawn_appeal_can_be_closed_after_the_job_lapsed() public {
        _round1(_v(10_000, 10_000, 10_000, 10_000, 10_000));
        vm.prank(poster); jury.appeal(id);
        vm.warp(block.timestamp + 4 days); m.settleLapsedRuling(id);
        jury.closeStuckCase(id);
        assertEq(jury.credit(poster), APPEAL);
    }
}
