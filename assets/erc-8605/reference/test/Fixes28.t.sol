// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {PanelArbiter} from "../src/PanelArbiter.sol";
import {ValidationArbiter, IValidationRegistry} from "../src/ValidationArbiter.sol";
import {JobStats} from "../src/JobStats.sol";
import {SplitWorker} from "../src/SplitWorker.sol";
import {AgentControl} from "../src/AgentControl.sol";
import {ITokyoWork as I, ITokyoWorkReputation} from "../src/ITokyoWork.sol";
import {IAgentControl, IAgentSale} from "../src/IAgentHandover.sol";
import {MockToken, MockRegistry} from "./Mocks.sol";
import {HandoverBase} from "./AgentHandover.t.sol";
import {MockValidation} from "./V02.t.sol";
import {CreateHelper} from "./CreateHelper.sol";
import {LyingToken} from "./Fixes27.t.sol";

/// @dev A team that can post and reject, to stand in for a poster that is a group of people.
contract TeamPoster {
    mapping(address => bool) public isMember;
    function set(address a, bool b) external { isMember[a] = b; }
    function post(TokyoWork m, MockToken t, I.Terms calldata terms) external returns (bytes32) { t.approve(address(m), type(uint256).max); return m.post(terms); }
    function reject(TokyoWork m, bytes32 id, bytes32 r) external { m.reject(id, r); }
}

/// @dev Records what an outside reader would see of the market in the middle of a token pull (what a hook token could show).
contract ReadHookToken is MockToken {
    TokyoWork public mk; bytes32 public watchId; address public watchFrom;
    uint8 public seenStatus; uint256 public seenCount; bool public seen;
    function arm(TokyoWork m_, bytes32 id_, address from_) external { mk = m_; watchId = id_; watchFrom = from_; }
    function transferFrom(address f, address to, uint256 a) external override returns (bool) {
        if (address(mk) != address(0) && f == watchFrom && to == address(mk)) { seen = true; seenStatus = uint8(mk.statusOf(watchId)); seenCount = mk.count(); }
        allowance[f][msg.sender] -= a; _move(f, to, a); return true;
    }
}

/// @dev Pays out with a dirty (64-byte) return value and then stops answering `balanceOf`: nobody can tell whether the money left.
contract FlakyPayToken {
    mapping(address => uint256) private _b; mapping(address => mapping(address => uint256)) public allowance; bool public flaky;
    function mint(address to, uint256 a) external { _b[to] += a; }
    function balanceOf(address a) external view returns (uint256) { require(!flaky, "flaky"); return _b[a]; }
    function approve(address s, uint256 a) external returns (bool) { allowance[msg.sender][s] = a; return true; }
    function transferFrom(address f, address t, uint256 a) external returns (bool) { allowance[f][msg.sender] -= a; _b[f] -= a; _b[t] += a; return true; }
    function transfer(address t, uint256 a) external returns (bytes32, bytes32) { _b[msg.sender] -= a; _b[t] += a; flaky = true; return (bytes32(uint256(1)), bytes32(uint256(2))); }
}

/// @dev During the bond pull it moves the agent token to someone else, as a hook token could.
contract MoveAgentToken is MockToken {
    MockRegistry public rg; uint256 public agentId; address public from; address public to;
    function arm(MockRegistry r, uint256 a, address f, address t) external { rg = r; agentId = a; from = f; to = t; }
    function transferFrom(address f, address t, uint256 a) external override returns (bool) {
        if (address(rg) != address(0) && f == from) rg.setOwner(agentId, to);
        allowance[f][msg.sender] -= a; _move(f, t, a); return true;
    }
}

/// @dev After the first pull it can be told to burn from the receiver on every transferFrom, so the receiver's balance FALLS during a pull.
contract ShrinkOnPullToken is MockToken {
    bool public shrinking;
    function setShrinking(bool b) external { shrinking = b; }
    function transferFrom(address f, address t, uint256 a) external override returns (bool) {
        allowance[f][msg.sender] -= a; _move(f, t, a);
        if (shrinking) balanceOf[t] -= 2 * a;
        return true;
    }
}

contract Fixes28CoreTest is CreateHelper {
    TokyoWork m; MockToken tok; MockRegistry reg;
    address poster = address(0xA1); address worker = address(0xB0B); address arb = address(0xA2B); address v1 = address(0xC1); address v2 = address(0xC2); address v3 = address(0xC3);
    uint256 constant R = 100e6;

    function setUp() public {
        vm.warp(1_800_000_000);
        reg = new MockRegistry(); tok = new MockToken();
        m = new TokyoWork(0, address(0), address(0x51), address(0), address(reg), address(0));
        address[6] memory who = [poster, worker, arb, v1, v2, v3];
        for (uint256 i; i < 6; i++) { tok.mint(who[i], 1e12); vm.prank(who[i]); tok.approve(address(m), type(uint256).max); }
    }
    function _t(address arbiter) internal view returns (I.Terms memory) {
        return I.Terms({token: address(tok), reward: R, bond: 0, deadline: uint64(block.timestamp + 5 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 3 days,
            rejectBps: 0, rulingLapseBps: 5000, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: arbiter, admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: bytes32(0), parent: bytes32(0)});
    }
    function _disputed(address arbiter) internal returns (bytes32 id) {
        vm.prank(poster); id = m.post(_t(arbiter));
        vm.prank(worker); m.accept(id, 0); vm.prank(worker); m.deliver(id, keccak256("w"));
        vm.prank(poster); m.reject(id, keccak256("no")); vm.prank(worker); m.dispute(id);
    }

    // ---- core: constructor error, effects before pulls, no panic on a huge sub-job reward
    function _twCode(uint16 fee, address feeTo, address sink_) internal pure returns (bytes memory) { return abi.encodePacked(type(TokyoWork).creationCode, abi.encode(fee, feeTo, sink_, address(0), address(0), address(0))); }
    function test_bad_constructor_config_is_a_named_error() public {
        _expectCreateRevert(_twCode(1001, address(1), address(2)), I.BadConfig.selector);               // fee above the maximum
        _expectCreateRevert(_twCode(0, address(0), address(0)), I.BadConfig.selector);                  // no sink
        _expectCreateRevert(_twCode(50, address(0), address(2)), I.BadConfig.selector);                 // a fee with nobody to pay it to
        new TokyoWork(50, address(1), address(2), address(0), address(0), address(0));                  // the good one deploys
    }
    function test_a_reader_inside_the_bond_pull_already_sees_the_job_active() public {
        ReadHookToken ht = new ReadHookToken(); TokyoWork mk = new TokyoWork(0, address(0), address(0x51), address(0), address(0), address(0));
        ht.mint(poster, 1e12); ht.mint(worker, 1e12); vm.prank(poster); ht.approve(address(mk), type(uint256).max); vm.prank(worker); ht.approve(address(mk), type(uint256).max);
        I.Terms memory t = _t(address(0)); t.token = address(ht); t.bond = 10e6;
        bytes32 id = mk.nextId(poster); ht.arm(mk, id, poster);
        vm.prank(poster); mk.post(t);
        assertTrue(ht.seen()); assertEq(ht.seenStatus(), uint8(I.Status.Open), "post: the job already exists while its funds are pulled"); assertEq(ht.seenCount(), 1);
        ht.arm(mk, id, worker);
        vm.prank(worker); mk.accept(id, 0);
        assertEq(ht.seenStatus(), uint8(I.Status.Active), "accept: the worker is already recorded while the bond is pulled");
    }
    function test_a_token_that_lowers_the_balance_during_a_pull_is_a_bad_token_not_a_panic() public {
        ShrinkOnPullToken st = new ShrinkOnPullToken(); TokyoWork mk = new TokyoWork(0, address(0), address(0x51), address(0), address(0), address(0));
        st.mint(poster, 1e12); vm.prank(poster); st.approve(address(mk), type(uint256).max);
        I.Terms memory t = _t(address(0)); t.token = address(st);
        vm.prank(poster); mk.post(t);                                                                         // an honest first pull, so the market holds a balance
        st.setShrinking(true);
        vm.prank(poster); vm.expectRevert(I.BadToken.selector); mk.post(t);
    }
    event ReputationWritten(bytes32 indexed id, uint256 indexed agentId, bool ok);
    /// Forum report (it44): an agent's owner can keep a registry write from succeeding (the real registry refuses feedback from the owner or an approved operator). Here the mock registry stands in for that refusal. The standard documents this and tells consumers to read ReputationWritten(ok=false) and JobStats.
    function test_a_refused_reputation_write_is_recorded_as_not_ok_and_settlement_still_happens() public {
        TokyoWork mk = new TokyoWork(0, address(0), address(0x51), address(reg), address(reg), address(0));
        tok.mint(poster, 1e12); tok.mint(worker, 1e12); vm.prank(poster); tok.approve(address(mk), type(uint256).max); vm.prank(worker); tok.approve(address(mk), type(uint256).max);
        reg.setOwner(7, worker);
        vm.prank(poster); bytes32 id = mk.post(_t(address(0)));
        vm.prank(worker); mk.accept(id, 7);
        reg.setMode(1);                                                        // the agent owner's approval makes the registry refuse the market
        vm.warp(block.timestamp + 6 days);
        vm.expectEmit(true, true, false, true, address(mk)); emit ReputationWritten(id, 7, false);
        mk.expire(id);
        assertEq(uint8(mk.statusOf(id)), uint8(I.Status.Refunded));              // the job still settles
        assertEq(reg.n(), 0);                                                   // and nothing negative was recorded
    }
    function test_acceptAt_on_a_job_that_is_not_open_reports_the_status_first() public {
        vm.prank(worker); vm.expectRevert(I.BadStatus.selector); m.acceptAt(bytes32(uint256(5)), 0, type(uint256).max);   // no such job: BadStatus, not RewardBelowMinimum
    }
    function test_an_agent_moved_during_the_bond_pull_is_caught_after_it() public {
        MoveAgentToken mt = new MoveAgentToken(); TokyoWork mk = new TokyoWork(0, address(0), address(0x51), address(0), address(reg), address(0));
        mt.mint(poster, 1e12); mt.mint(worker, 1e12); vm.prank(poster); mt.approve(address(mk), type(uint256).max); vm.prank(worker); mt.approve(address(mk), type(uint256).max);
        reg.setOwner(5, worker);
        I.Terms memory t = _t(address(0)); t.token = address(mt); t.bond = 10e6;
        vm.prank(poster); bytes32 id = mk.post(t);
        mt.arm(reg, 5, worker, address(0xBAD));                                                               // the pull hands the agent to someone else
        vm.prank(worker); vm.expectRevert(I.BadAgent.selector); mk.accept(id, 5);
        assertEq(uint8(mk.statusOf(id)), uint8(I.Status.Open));
    }
    function test_a_huge_sub_job_reward_is_bad_terms_not_a_panic() public {
        vm.prank(poster); bytes32 id = m.post(_t(address(0))); vm.prank(worker); m.accept(id, 0);
        I.Terms memory ok = _t(address(0)); ok.reward = 10e6; ok.deadline = uint64(block.timestamp + 1 days); ok.reviewWindow = 1 hours; ok.escalateWindow = 1 hours; ok.rulingWindow = 1 hours;
        vm.prank(worker); m.postSub(id, ok);                                                                   // something is already committed, so an addition can overflow
        I.Terms memory s = _t(address(0)); s.reward = type(uint256).max; s.deadline = uint64(block.timestamp + 1 days); s.reviewWindow = 1 hours; s.escalateWindow = 1 hours; s.rulingWindow = 1 hours;
        vm.prank(worker); vm.expectRevert(I.BadTerms.selector); m.postSub(id, s);
    }

    // ---- panel
    function _panelCode(address[] memory ms, uint256 th) internal view returns (bytes memory) { return abi.encodePacked(type(PanelArbiter).creationCode, abi.encode(address(m), ms, th)); }
    function test_panel_has_a_member_list_and_refuses_dead_members_and_bad_thresholds() public {
        address[] memory ms = new address[](3); ms[0] = v1; ms[1] = v2; ms[2] = v3;
        PanelArbiter p = new PanelArbiter(m, ms, 2);
        address[] memory got = p.members(); assertEq(got.length, 3); assertEq(got[0], v1); assertEq(got[2], v3);
        _expectCreateRevert(_panelCode(ms, 1), PanelArbiter.BadThreshold.selector);                      // one of three is not a majority
        _expectCreateRevert(_panelCode(ms, 4), PanelArbiter.BadThreshold.selector);
        address[] memory dead = new address[](3); dead[0] = v1; dead[1] = v2; dead[2] = address(m);
        _expectCreateRevert(_panelCode(dead, 2), PanelArbiter.BadMembers.selector);                      // the market can never vote
        address[] memory dup = new address[](3); dup[0] = v1; dup[1] = v1; dup[2] = v3;
        _expectCreateRevert(_panelCode(dup, 2), PanelArbiter.BadMembers.selector);
        address[] memory zero = new address[](3); zero[0] = v1; zero[1] = address(0); zero[2] = v3;
        _expectCreateRevert(_panelCode(zero, 2), PanelArbiter.BadMembers.selector);
    }
    function test_panel_refuses_a_late_vote_and_a_member_of_the_posters_team() public {
        address[] memory ms = new address[](3); ms[0] = v1; ms[1] = v2; ms[2] = v3;
        PanelArbiter p = new PanelArbiter(m, ms, 2);
        TeamPoster tp = new TeamPoster(); tok.mint(address(tp), 1e12); tp.set(v1, true);
        bytes32 id = tp.post(m, tok, _t(address(p)));
        vm.prank(worker); m.accept(id, 0); vm.prank(worker); m.deliver(id, keccak256("w"));
        tp.reject(m, id, keccak256("no")); vm.prank(worker); m.dispute(id);
        vm.prank(v1); vm.expectRevert(PanelArbiter.NotMyDispute.selector); p.vote(id, true);                      // sits on the posting team
        vm.prank(v2); p.vote(id, true);
        vm.warp(block.timestamp + 3 days);
        vm.prank(v3); vm.expectRevert(PanelArbiter.Closed.selector); p.vote(id, true);                            // after the window a vote could never count, so it is not recorded
        assertEq(p.yes(id), 1);
    }

    // ---- job stats: a share that rounds to nothing is a non-payment
    function test_a_ruling_share_that_rounds_to_zero_counts_as_rejected_not_split() public {
        I.Terms memory tiny = _t(arb); tiny.reward = 1000;
        vm.prank(poster); bytes32 id = m.post(tiny);
        vm.prank(worker); m.accept(id, 0); vm.prank(worker); m.deliver(id, keccak256("w"));
        vm.prank(poster); m.reject(id, keccak256("no")); vm.prank(worker); m.dispute(id);
        vm.prank(arb); m.resolve(id, 1);                                                                          // 1 basis point of 1000 is 0
        JobStats js = new JobStats(); js.record(m, id);
        JobStats.Stats memory s = js.statsOf(address(m), worker);
        assertEq(s.split, 0); assertEq(s.rejected, 1);
        assertEq(js.paidVolume(address(m), worker, address(tok)), 0);
    }

    // ---- validation arbiter
    function _va() internal returns (ValidationArbiter va, MockValidation mv) { mv = new MockValidation(); va = new ValidationArbiter(m, IValidationRegistry(address(mv))); }
    function _tv(address va) internal view returns (I.Terms memory t) { t = _t(va); t.rulingWindow = 7 days; t.rulingLapseBps = 10_000; }
    function test_validator_that_can_never_answer_is_refused() public {
        (ValidationArbiter va,) = _va();
        vm.prank(poster); bytes32 id = m.post(_tv(address(va)));
        vm.prank(poster); vm.expectRevert(ValidationArbiter.BadValidator.selector); va.bind(id, address(va));
        vm.prank(poster); vm.expectRevert(ValidationArbiter.BadValidator.selector); va.bind(id, address(m));
    }
    function test_an_answer_given_before_the_work_was_delivered_does_not_rule() public {
        (ValidationArbiter va, MockValidation mv) = _va(); address validator = address(0xA11D);
        vm.prank(poster); bytes32 id = m.post(_tv(address(va))); vm.prank(poster); va.bind(id, validator);
        vm.prank(worker); m.accept(id, 0);
        uint64 t = uint64(block.timestamp + 1 hours);
        bytes32 predicted = keccak256(abi.encode(block.chainid, address(m), id, worker, keccak256("w"), t));    // the receipt hash can be computed before the work exists
        mv.set(predicted, validator, 0, 100);                                                                     // the validator answers in advance
        vm.warp(t); vm.prank(worker); m.deliver(id, keccak256("w"));
        assertEq(m.receiptOf(id), predicted);
        vm.prank(poster); m.reject(id, keccak256("no")); vm.prank(worker); m.dispute(id);
        vm.warp(block.timestamp + 2 hours);
        vm.expectRevert(ValidationArbiter.NoResult.selector); va.rule(id);
    }
    function test_a_validator_that_is_the_workers_own_agent_wallet_is_conflicted() public {
        (ValidationArbiter va, MockValidation mv) = _va(); address validator = address(0xA11D);
        reg.setOwner(5, worker); reg.setWallet(5, validator);                                                      // the validator is the wallet of the worker's agent
        vm.prank(poster); bytes32 id = m.post(_tv(address(va))); vm.prank(poster); va.bind(id, validator);
        vm.prank(worker); m.accept(id, 5); vm.prank(worker); m.deliver(id, keccak256("w"));
        vm.prank(poster); m.reject(id, keccak256("no")); vm.prank(worker); m.dispute(id);
        mv.set(m.receiptOf(id), validator, 5, 0);
        vm.warp(block.timestamp + 1 hours);
        vm.expectRevert(ValidationArbiter.ConflictedValidator.selector); va.rule(id);
    }
}

contract Fixes28HandoverTest is HandoverBase {
    function test_zero_address_is_not_an_operator_and_a_no_op_revoke_changes_nothing() public {
        vm.prank(alice); vm.expectRevert(IAgentControl.BadOperator.selector); ctl.grantOperator(AG, address(0), bytes32(0), uint64(block.timestamp + 1 days));
        assertFalse(ctl.isOperator(AG, address(0), bytes32(0)));
        ctl.sync(AG);
        uint256 n0 = ctl.operatorChanges(AG);
        vm.prank(alice); ctl.revokeOperator(AG, op, "nothing-was-granted");
        assertEq(ctl.operatorChanges(AG), n0, "revoking nothing must not change the snapshot");
    }
    function test_a_binding_to_the_zero_address_controls_nothing_and_a_zero_identity_is_refused() public {
        bind.set(AG, 0, address(0), 5);
        vm.expectRevert(IAgentControl.Unsupported.selector); ctl.controlToken(AG);
        assertEq(ctl.controllerOf(AG), address(0));
        vm.expectRevert(IAgentControl.Unsupported.selector); new AgentControl(address(0), address(0));
    }
    function test_a_credit_cannot_be_withdrawn_to_the_sale_itself() public {
        _list(); bytes32 sn = _snap();
        tok.setBlocked(alice, true);                                                                              // the payout to the seller fails and becomes a credit
        vm.prank(bob); sale.buy(AG, sn, _markets(), _keys(), PRICE);
        assertEq(sale.claimable(address(tok), alice), PRICE);
        vm.prank(alice); vm.expectRevert(IAgentSale.BadToken.selector); sale.withdraw(address(tok), address(sale));
        vm.prank(alice); vm.expectRevert(IAgentSale.BadToken.selector); sale.withdraw(address(tok), address(0));
        assertEq(sale.claimable(address(tok), alice), PRICE, "the credit survived the refused withdrawals");
    }
    function test_a_payout_with_an_odd_reply_and_an_unreadable_balance_undoes_the_sale() public {
        FlakyPayToken ft = new FlakyPayToken(); ft.mint(bob, 1e12); vm.prank(bob); ft.approve(address(sale), type(uint256).max);
        vm.startPrank(alice); idr.approve(address(sale), AG); sale.list(AG, address(ft), PRICE, uint64(block.timestamp + 1 days), address(0)); vm.stopPrank();
        bytes32 sn = _snap();
        vm.prank(bob); vm.expectRevert(IAgentSale.BadToken.selector); sale.buy(AG, sn, _markets(), _keys(), PRICE);
        assertEq(idr.ownerOf(AG), alice, "the agent did not move"); assertEq(ft.allowance(bob, address(sale)), type(uint256).max);
    }
}

/// @dev transferFrom says true and moves nothing for the listed payers.
contract SelectiveLiarToken is MockToken {
    mapping(address => bool) public lie;
    function setLie(address a, bool b) external { lie[a] = b; }
    function transferFrom(address f, address to, uint256 a) external override returns (bool) {
        if (lie[f]) return true;
        allowance[f][msg.sender] -= a; _move(f, to, a); return true;
    }
}

contract Fixes28SplitTest is Test {
    TokyoWork m; MockToken tok; SplitWorker sw;
    address poster = address(0xA1); address v1 = address(0xC1); address v2 = address(0xC2);
    uint256 constant R = 100e6;
    function setUp() public {
        vm.warp(1_800_000_000);
        tok = new MockToken(); m = new TokyoWork(0, address(0), address(0x51), address(0), address(0), address(0));
        address[] memory ms = new address[](2); ms[0] = v1; ms[1] = v2; uint16[] memory sh = new uint16[](2); sh[0] = 6000; sh[1] = 4000;
        sw = new SplitWorker(m, ms, sh);
        tok.mint(poster, 1e12); tok.mint(v1, 1e12); vm.prank(poster); tok.approve(address(m), type(uint256).max); vm.prank(v1); tok.approve(address(sw), type(uint256).max);
        vm.prank(v1); sw.join();
    }
    function _terms(address token) internal view returns (I.Terms memory) {
        return I.Terms({token: token, reward: R, bond: 10e6, deadline: uint64(block.timestamp + 5 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 3 days,
            rejectBps: 0, rulingLapseBps: 5000, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: address(0), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: bytes32(0), parent: bytes32(0)});
    }
    function test_acceptAt_and_annotate_work_through_the_team() public {
        vm.prank(poster); bytes32 id = m.post(_terms(address(tok)));
        vm.prank(v1); vm.expectRevert(SplitWorker.NotAllJoined.selector); sw.acceptAt(id, 0, R);          // v0.7.1: v2 is listed and has not joined, so the team cannot accept yet
        vm.prank(v2); vm.expectRevert(SplitWorker.NotMember.selector); sw.annotate(id, 2, "x");         // v2 has not joined
        vm.prank(v2); sw.join();
        vm.prank(v1); vm.expectRevert(I.RewardBelowMinimum.selector); sw.acceptAt(id, 0, R + 1);       // the poster could have lowered the reward: the team can refuse
        vm.prank(v1); sw.acceptAt(id, 0, R);
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Active)); assertEq(m.getJob(id).worker, address(sw));
        vm.prank(v1); sw.deliver(id, keccak256("w"));
        vm.prank(v1); sw.annotate(id, 2, "ipfs://work");                                                // a team can point at its own delivery
    }
    function test_a_bond_token_that_says_true_and_moves_nothing_is_refused() public {
        SelectiveLiarToken lt = new SelectiveLiarToken(); lt.mint(poster, 1e12); vm.prank(poster); lt.approve(address(m), type(uint256).max);
        vm.prank(poster); bytes32 id = m.post(_terms(address(lt)));
        vm.prank(v2); sw.join();
        lt.setLie(v1, true); vm.prank(v1); lt.approve(address(sw), type(uint256).max);
        vm.prank(v1); vm.expectRevert(SplitWorker.Failed.selector); sw.accept(id, 0);
    }
    function test_a_withdrawal_that_says_true_and_sends_nothing_reverts_and_keeps_the_share() public {
        LyingToken lt = new LyingToken(); lt.mint(address(sw), 100e6);
        sw.distribute(address(lt));
        vm.prank(v1); vm.expectRevert(SplitWorker.Failed.selector); sw.withdraw(address(lt), v1);
        assertEq(sw.pending(v1, address(lt)), 60e6, "the share is still owed");
    }
}
