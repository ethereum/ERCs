// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test, Vm} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {ValidationArbiter, IValidationRegistry} from "../src/ValidationArbiter.sol";
import {SplitWorker} from "../src/SplitWorker.sol";
import {AgentControl} from "../src/AgentControl.sol";
import {AgentSale} from "../src/AgentSale.sol";
import {ITokyoWork as I, ITokyoWorkBatch} from "../src/ITokyoWork.sol";
import {IAgentControl, IAgentSale} from "../src/IAgentHandover.sol";
import {MockToken, MockRegistry, OddReturnToken, FalseReturnToken, PermitToken} from "./Mocks.sol";
import {MockNFT, MockIdentity, MockBinding, GasHogBinding, OtherRevertBinding, DirtyOwnerNFT, RejectEth, ShortBinding, LongBinding, NoopIdentity} from "./AgentMocks.sol";
import {HandoverBase} from "./AgentHandover.t.sol";

contract MockValidation {
    struct V { address validator; uint256 agentId; uint8 response; uint256 last; bytes32 rh; }
    mapping(bytes32 => V) public v;
    function set(bytes32 h, address validator, uint256 agentId, uint8 response) external { v[h] = V(validator, agentId, response, block.timestamp, keccak256(abi.encode(response))); }
    /// a request made but not yet answered, as the ERC-8004 reference registry stores it: response 0, lastUpdate = request time, no response hash
    function setPending(bytes32 h, address validator, uint256 agentId) external { v[h] = V(validator, agentId, 0, block.timestamp, bytes32(0)); }
    function getValidationStatus(bytes32 h) external view returns (address, uint256, uint8, bytes32, string memory, uint256) { V memory x = v[h]; return (x.validator, x.agentId, x.response, x.rh, "", x.last); }
}

/// @dev Tests for the 24 Dec v0.2 changes: interop-review fixes, the new extensions and the reference contracts.
contract V02Test is Test {
    TokyoWork m; MockToken tok; MockRegistry reg;
    address poster = address(0xA11CE); address worker = address(0xB0B); address arb = address(0xA2B); address feeTo = address(0xFEE); address sink = address(0x51);
    uint256 constant R = 1000e6;

    function setUp() public virtual {
        vm.warp(1_800_000_000);
        reg = new MockRegistry(); tok = new MockToken();
        m = new TokyoWork(0, address(0), sink, address(reg), address(reg), address(0));
        _fund(m, tok);
    }
    function _fund(TokyoWork mk, MockToken t) internal { address[3] memory who = [poster, worker, arb]; for (uint256 i; i < 3; i++) { t.mint(who[i], 1e12); vm.prank(who[i]); t.approve(address(mk), type(uint256).max); } }
    function _t(address token, address arbiter) internal view returns (I.Terms memory t) {
        t = I.Terms({token: token, reward: R, bond: 50e6, deadline: uint64(block.timestamp + 3 days), reviewWindow: 72 hours, escalateWindow: 48 hours, rulingWindow: 7 days,
            rejectBps: 1000, rulingLapseBps: 10_000, forfeitToPosterBps: 5000, silenceBps: 10_000, arbiter: arbiter, admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: bytes32(0), parent: bytes32(0)});
    }
    function _post(TokyoWork mk, address token, address arbiter) internal returns (bytes32 id) { vm.prank(poster); id = mk.post(_t(token, arbiter)); }
    function _paid(TokyoWork mk, bytes32 id) internal { vm.prank(worker); mk.accept(id, 0); vm.prank(worker); mk.deliver(id, keccak256("w")); vm.prank(poster); mk.approve(id); }

    // ---- TWP-15: a token whose transfer moves funds but returns odd bytes must not be paid AND credited
    function test_odd_return_token_is_paid_once_not_credited() public {
        OddReturnToken t = new OddReturnToken(); TokyoWork mk = new TokyoWork(0, address(0), sink, address(0), address(0), address(0)); _fund(mk, MockToken(address(t)));
        bytes32 id = _post(mk, address(t), address(0)); _paid(mk, id);
        assertEq(t.balanceOf(worker), 1e12 + R, "worker nets exactly the reward (bond out and back)");
        assertEq(mk.claimable(address(t), worker), 0, "funds that moved must not also be credited");
        assertEq(mk.owed(address(t)), t.balanceOf(address(mk)), "market must stay solvent against its own books");
        assertEq(mk.owed(address(t)), 0);
    }
    function test_false_return_token_moves_nothing_and_is_credited() public {
        FalseReturnToken t = new FalseReturnToken(); TokyoWork mk = new TokyoWork(0, address(0), sink, address(0), address(0), address(0)); _fund(mk, MockToken(address(t)));
        bytes32 id = _post(mk, address(t), address(0)); _paid(mk, id);
        assertEq(mk.claimable(address(t), worker), R + 50e6, "the unsent payout is a credit");
        assertEq(mk.owed(address(t)), t.balanceOf(address(mk)));
    }

    // ---- TWP-03: Credited names its job and follows JobPosted
    function test_credited_comes_after_jobposted_and_names_the_job() public {
        TokyoWork mk = new TokyoWork(500, feeTo, sink, address(0), address(0), address(0)); _fund(mk, tok);
        tok.setBlocked(feeTo, true);
        vm.recordLogs(); bytes32 id = _post(mk, address(tok), address(0));
        Vm.Log[] memory L = vm.getRecordedLogs(); int256 posted = -1; int256 credited = -1;
        for (uint256 i; i < L.length; i++) {
            if (L[i].topics[0] == I.JobPosted.selector) posted = int256(i);
            if (L[i].topics[0] == I.Credited.selector) { credited = int256(i); assertEq(L[i].topics[1], id); }
        }
        assertTrue(posted >= 0 && credited > posted, "Credited must follow JobPosted");
    }

    function test_nextId_is_the_id_post_returns() public {
        bytes32 want = m.nextId(poster); assertEq(_post(m, address(tok), address(0)), want); assertTrue(m.nextId(poster) != want);
    }

    // ---- batch and permit
    function test_postMany_posts_in_order_and_is_all_or_nothing() public {
        I.Terms[] memory ts = new I.Terms[](3); for (uint256 i; i < 3; i++) ts[i] = _t(address(tok), address(0));
        bytes32 n0 = m.nextId(poster);
        vm.prank(poster); bytes32[] memory ids = m.postMany(ts);
        assertEq(ids.length, 3); assertEq(ids[0], n0); assertEq(m.count(), 3); assertEq(m.owed(address(tok)), 3 * R);
        ts[2].reward = 0; uint256 before = tok.balanceOf(poster);
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.postMany(ts);
        assertEq(m.count(), 3); assertEq(tok.balanceOf(poster), before, "a bad entry must undo the whole batch");
    }
    function test_postMany_refuses_a_parent() public {
        I.Terms[] memory ts = new I.Terms[](1); ts[0] = _t(address(tok), address(0)); ts[0].parent = bytes32(uint256(1));
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.postMany(ts);
    }
    function test_postWithPermit_needs_no_prior_approval_and_survives_a_frontrun_permit() public {
        PermitToken pt = new PermitToken(); TokyoWork mk = new TokyoWork(500, feeTo, sink, address(0), address(0), address(0));
        address dave = address(0xDA7E); pt.mint(dave, 1e12);
        uint256 dl = block.timestamp + 1 hours; uint256 value = R + (R * 500) / 10_000;
        bytes32 r = keccak256(abi.encode(dave, address(mk), value, dl));
        vm.prank(dave); bytes32 id = mk.postWithPermit(_t(address(pt), address(0)), dl, 27, r, bytes32(0));
        assertEq(uint8(mk.statusOf(id)), uint8(I.Status.Open)); assertEq(pt.balanceOf(feeTo), (R * 500) / 10_000);
        // someone submits the same permit first: the post must still go through on the allowance it created
        uint256 dl2 = block.timestamp + 2 hours; bytes32 r2 = keccak256(abi.encode(dave, address(mk), value, dl2));
        pt.permit(dave, address(mk), value, dl2, 27, r2, bytes32(0));
        vm.prank(dave); mk.postWithPermit(_t(address(pt), address(0)), dl2, 27, r2, bytes32(0));
        assertEq(mk.count(), 2);
        vm.prank(dave); vm.expectRevert(); mk.postWithPermit(_t(address(pt), address(0)), dl2, 27, bytes32(uint256(1)), bytes32(0));   // bad permit and no allowance left: fails
    }

    // ---- annotate (emit-only content pointers)
    function test_annotate_only_the_right_author_and_kind() public {
        bytes32 id = _post(m, address(tok), arb);
        vm.prank(poster); vm.expectEmit(true, true, true, true); emit I.JobAnnotated(id, poster, 1, "ipfs://spec"); m.annotate(id, 1, "ipfs://spec");
        vm.prank(worker); vm.expectRevert(I.BadKind.selector); m.annotate(id, 1, "x");           // a stranger cannot attach a spec
        vm.prank(worker); vm.expectRevert(I.BadKind.selector); m.annotate(id, 2, "x");           // no worker yet
        vm.prank(worker); m.accept(id, 0);
        vm.prank(worker); vm.expectRevert(I.BadStatus.selector); m.annotate(id, 2, "x");        // nothing delivered yet: no commitment to point at
        vm.prank(worker); m.deliver(id, keccak256("w"));
        vm.prank(worker); m.annotate(id, 2, "ipfs://work");
        vm.prank(poster); vm.expectRevert(I.BadKind.selector); m.annotate(id, 2, "x");           // the poster cannot author a delivery
        vm.prank(poster); vm.expectRevert(I.BadStatus.selector); m.annotate(id, 3, "x");         // nothing rejected yet
        vm.prank(arb); vm.expectRevert(I.BadStatus.selector); m.annotate(id, 4, "x");            // no dispute yet
        vm.prank(poster); m.reject(id, keccak256("no")); vm.prank(poster); m.annotate(id, 3, "ipfs://why");
        vm.prank(worker); m.dispute(id);
        vm.prank(arb); m.annotate(id, 4, "ipfs://ruling");
        vm.prank(poster); vm.expectRevert(I.BadKind.selector); m.annotate(id, 9, "x");
        vm.prank(poster); vm.expectRevert(I.BadStatus.selector); m.annotate(bytes32(uint256(5)), 1, "x");
    }

    // ---- ValidationArbiter
    function test_a_squatted_validation_slot_can_be_passed_with_a_salt() public {
        MockValidation mv = new MockValidation(); ValidationArbiter va = new ValidationArbiter(m, IValidationRegistry(address(mv))); address validator = address(0xA11D);
        reg.setOwner(5, worker);
        bytes32 id = _post(m, address(tok), address(va));
        vm.prank(poster); va.bind(id, validator);
        vm.prank(worker); m.accept(id, 5);
        vm.prank(worker); m.deliver(id, keccak256("w"));
        vm.prank(poster); m.reject(id, keccak256("bad"));
        vm.prank(worker); m.dispute(id);
        bytes32 rh = m.receiptOf(id);
        mv.set(rh, address(0xBAD), 999, 0);                                                       // somebody else took the plain slot first
        bytes32 salt = keccak256("s"); mv.set(keccak256(abi.encode(rh, salt)), validator, 5, 70);
        vm.warp(vm.getBlockTimestamp() + 1 hours);
        vm.expectRevert(ValidationArbiter.NoResult.selector); va.rule(id);
        vm.expectRevert(ValidationArbiter.NotPinned.selector); va.ruleSalted(id, salt);          // no salt may count before one is pinned
        vm.prank(poster); va.pinSalt(id, salt);
        vm.expectRevert(ValidationArbiter.SaltAlreadyPinned.selector); va.rule(id);
        vm.expectRevert(ValidationArbiter.WrongSalt.selector); va.ruleSalted(id, keccak256("other"));
        va.ruleSalted(id, salt);
        assertEq(m.workerBpsOf(id), 7_000);
    }

    function test_validation_arbiter_full_flow() public {
        MockValidation mv = new MockValidation(); ValidationArbiter va = new ValidationArbiter(m, IValidationRegistry(address(mv))); address validator = address(0xA11D);
        reg.setOwner(5, worker);
        bytes32 id = _post(m, address(tok), address(va));
        vm.prank(worker); vm.expectRevert(ValidationArbiter.NotPoster.selector); va.bind(id, validator);
        vm.prank(poster); va.bind(id, validator);
        vm.prank(poster); vm.expectRevert(ValidationArbiter.AlreadyBound.selector); va.bind(id, address(0xBAD));
        vm.prank(worker); m.accept(id, 5);
        vm.prank(worker); m.deliver(id, keccak256("w"));
        vm.prank(poster); m.reject(id, keccak256("bad"));
        vm.prank(worker); m.dispute(id);
        vm.expectRevert(ValidationArbiter.NoResult.selector); va.rule(id);                          // no result yet
        bytes32 rh = m.receiptOf(id);
        mv.set(rh, address(0xBAD), 5, 100); vm.expectRevert(ValidationArbiter.NoResult.selector); va.rule(id);   // wrong validator
        mv.set(rh, validator, 6, 100);      vm.expectRevert(ValidationArbiter.NoResult.selector); va.rule(id);   // wrong agent
        mv.set(rh, validator, 5, 101);      vm.warp(vm.getBlockTimestamp() + 1 hours); vm.expectRevert(ValidationArbiter.BadResponse.selector); va.rule(id);
        uint256 w0 = tok.balanceOf(worker); uint256 p0 = tok.balanceOf(poster);
        mv.set(rh, validator, 5, 70); vm.expectRevert(ValidationArbiter.NoResult.selector); va.rule(id);   // a result must stand for the finality delay first
        vm.warp(vm.getBlockTimestamp() + 1 hours); va.rule(id);                                                  // anyone may call
        assertEq(tok.balanceOf(worker) - w0, (R * 70) / 100 + 50e6); assertEq(tok.balanceOf(poster) - p0, R - (R * 70) / 100);
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Rejected));
    }
    // ---- second-pass fixes: validator conflicts and agent-less accept
    function test_validation_arbiter_refuses_the_poster_or_the_worker_as_validator() public {
        MockValidation mv = new MockValidation(); ValidationArbiter va = new ValidationArbiter(m, IValidationRegistry(address(mv)));
        bytes32 id = _post(m, address(tok), address(va));
        vm.prank(poster); vm.expectRevert(ValidationArbiter.ConflictedValidator.selector); va.bind(id, poster);
        vm.prank(poster); va.bind(id, worker);                                                      // the worker is not known yet, so bind cannot refuse it
        vm.prank(worker); m.accept(id, 0); vm.prank(worker); m.deliver(id, keccak256("w"));
        vm.prank(poster); m.reject(id, keccak256("bad")); vm.prank(worker); m.dispute(id);
        mv.set(m.receiptOf(id), worker, 0, 100); vm.warp(block.timestamp + 1 hours);
        vm.expectRevert(ValidationArbiter.ConflictedValidator.selector); va.rule(id);               // but it cannot rule on its own work
    }
    function test_validation_arbiter_still_rules_when_the_worker_accepted_without_an_agent_id() public {
        MockValidation mv = new MockValidation(); ValidationArbiter va = new ValidationArbiter(m, IValidationRegistry(address(mv))); address validator = address(0xA11D);
        bytes32 id = _post(m, address(tok), address(va));
        vm.prank(poster); va.bind(id, validator);
        vm.prank(worker); m.accept(id, 0); vm.prank(worker); m.deliver(id, keccak256("w"));
        vm.prank(poster); m.reject(id, keccak256("bad")); vm.prank(worker); m.dispute(id);
        mv.set(m.receiptOf(id), validator, 0, 0); vm.warp(block.timestamp + 1 hours);
        va.rule(id);                                                                                // the validator said 0: the worker gets nothing, not the lapse share
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Rejected)); assertEq(m.workerBpsOf(id), 0);
    }
    function test_validation_arbiter_bind_only_while_open_and_only_for_its_own_jobs() public {
        MockValidation mv = new MockValidation(); ValidationArbiter va = new ValidationArbiter(m, IValidationRegistry(address(mv)));
        bytes32 other = _post(m, address(tok), arb); vm.prank(poster); vm.expectRevert(ValidationArbiter.NotMine.selector); va.bind(other, address(1));
        bytes32 id = _post(m, address(tok), address(va)); vm.prank(worker); m.accept(id, 0);
        vm.prank(poster); vm.expectRevert(ValidationArbiter.BadStatus.selector); va.bind(id, address(1));   // a worker has already committed a bond
        vm.expectRevert(ValidationArbiter.NotBound.selector); va.rule(id);
    }

    // ---- SplitWorker (a team as one worker)
    function test_split_worker_divides_the_payout_and_only_members_act() public {
        address a = address(0xA1); address b = address(0xB1); address c = address(0xC1);
        address[] memory mem = new address[](3); mem[0] = a; mem[1] = b; mem[2] = c;
        uint16[] memory sh = new uint16[](3); sh[0] = 5000; sh[1] = 3000; sh[2] = 2000;
        SplitWorker team = new SplitWorker(m, mem, sh);
        for (uint256 q; q < mem.length; q++) { vm.prank(mem[q]); team.join(); }
        bytes32 id = _post(m, address(tok), address(0));
        tok.mint(a, 50e6); vm.prank(a); tok.approve(address(team), 50e6);                             // the accepting member funds the bond from their own balance
        vm.prank(worker); vm.expectRevert(SplitWorker.NotMember.selector); team.accept(id, 0);
        vm.prank(a); team.accept(id, 0);
        vm.prank(b); team.deliver(id, keccak256("team work"));
        vm.prank(poster); m.approve(id);
        team.distribute(address(tok));                                                              // anyone
        assertEq(team.pending(a, address(tok)), (R + 50e6) * 5000 / 10_000);
        assertEq(team.pending(b, address(tok)), (R + 50e6) * 3000 / 10_000);
        assertEq(team.pending(c, address(tok)), (R + 50e6) - (R + 50e6) * 5000 / 10_000 - (R + 50e6) * 3000 / 10_000, "the last member takes the remainder");
        vm.prank(c); team.withdraw(address(tok), address(0xC0FFEE)); assertEq(tok.balanceOf(address(0xC0FFEE)), 210e6);
        vm.prank(c); vm.expectRevert(SplitWorker.NothingPending.selector); team.withdraw(address(tok), c);
        vm.expectRevert(SplitWorker.NothingPending.selector); team.distribute(address(tok));         // nothing new to assign
    }
    function test_split_worker_rejects_bad_shares() public {
        address[] memory mem = new address[](2); mem[0] = address(1); mem[1] = address(2);
        uint16[] memory sh = new uint16[](2); sh[0] = 5000; sh[1] = 4000;
        vm.expectRevert(SplitWorker.BadShares.selector); new SplitWorker(m, mem, sh);
        sh[1] = 5000; mem[1] = address(1);
        vm.expectRevert(SplitWorker.BadShares.selector); new SplitWorker(m, mem, sh);                  // duplicate member
    }
}

/// @dev Handover-side v0.2 tests, built on the same fixtures as the v0.1 handover tests.
contract V02HandoverTest is HandoverBase {
    function _bound() internal { master.mint(alice, 99); bind.set(AG, 0, address(master), 99); }

    // ---- control: fail closed instead of recording a change that was not really read
    function test_sync_refuses_to_record_when_the_binding_call_fails_for_any_reason_but_unknown_agent() public {
        ctl.sync(AG); uint64 e = ctl.epochOf(AG);
        address[3] memory bad = [address(new GasHogBinding()), address(new OtherRevertBinding()), address(new ShortBinding())];
        for (uint256 i; i < 3; i++) {
            AgentControl c2 = new AgentControl(address(idr), bad[i]);
            assertEq(c2.controllerOf(AG), address(0), "unsupported, never silently the agent token");
            assertFalse(c2.isOperator(AG, op, 0));
            vm.expectRevert(IAgentControl.Unreadable.selector); c2.sync(AG);
        }
        assertEq(ctl.epochOf(AG), e);
    }
    function test_dirty_owner_word_is_unreadable_and_never_reverts_a_view() public {
        AgentControl c2 = new AgentControl(address(new DirtyOwnerNFT()), address(0));
        assertEq(c2.controllerOf(AG), address(0)); assertFalse(c2.isStale(AG)); c2.epochOf(AG);
        vm.expectRevert(IAgentControl.Unreadable.selector); c2.sync(AG);
    }
    function test_starving_gas_cannot_manufacture_an_epoch_change() public {
        ctl.sync(AG); uint64 e = ctl.epochOf(AG);
        (bool ok,) = address(ctl).call{gas: 60_000}(abi.encodeWithSelector(IAgentControl.sync.selector, AG));   // may revert or succeed, but must not record a different controller
        ok; assertEq(ctl.controllerOf(AG), alice); assertEq(ctl.epochOf(AG), e);
        assertEq(ctl.sync(AG), e);
    }

    // ---- the sale
    function test_a_listed_agent_can_be_sold_for_eth() public {
        vm.startPrank(alice); idr.approve(address(sale), AG); sale.list(AG, address(0), 1 ether, uint64(block.timestamp + 1 days), address(0)); vm.stopPrank();
        bytes32 sn = _snap(); vm.deal(bob, 5 ether); uint256 a0 = alice.balance;
        vm.prank(bob); vm.expectRevert(IAgentSale.BadToken.selector); sale.buy{value: 0.5 ether}(AG, sn, _markets(), _keys(), 1 ether);   // exact amount only
        vm.prank(bob); sale.buy{value: 1 ether}(AG, sn, _markets(), _keys(), 1 ether);
        assertEq(alice.balance - a0, 1 ether); assertEq(idr.ownerOf(AG), bob); assertEq(sale.owed(address(0)), 0); assertEq(address(sale).balance, 0);
    }
    function test_eth_sent_with_a_token_sale_is_refused() public {
        _list(); bytes32 sn = _snap(); vm.deal(bob, 1 ether);
        vm.prank(bob); vm.expectRevert(IAgentSale.BadToken.selector); sale.buy{value: 1}(AG, sn, _markets(), _keys(), PRICE);
    }
    function test_a_seller_that_cannot_receive_eth_is_credited_and_can_withdraw_elsewhere() public {
        RejectEth re = new RejectEth(); idr.mint(address(re), 8);
        re.approveAll(address(idr), address(sale));
        re.callSale(address(sale), abi.encodeCall(sale.list, (8, address(0), 1 ether, uint64(block.timestamp + 1 days), address(0))));
        bytes32 sn = sale.snapshotOf(8, _markets(), _keys()); vm.deal(bob, 2 ether);
        vm.prank(bob); sale.buy{value: 1 ether}(8, sn, _markets(), _keys(), 1 ether);
        assertEq(idr.ownerOf(8), bob, "the sale itself must not fail because the seller cannot receive");
        assertEq(sale.claimable(address(0), address(re)), 1 ether);
        re.withdrawEth(address(sale), carol); assertEq(carol.balance, 1 ether); assertEq(sale.owed(address(0)), 0);
    }

    // ---- cross-draft fix (interop review X-01): the NFT that controls a bound agent can work as that agent
    function test_controller_and_epoch_bound_operator_can_accept_as_the_agent() public {
        _bound();                                                                          // agent token 7 stays with alice (the registrant); the bound NFT 99 is alice's too
        vm.prank(alice); master.transferFrom(alice, bob, 99);                              // bob now controls the agent
        TokyoWork mk = new TokyoWork(0, address(0), address(0x51), address(0), address(idr), address(ctl));
        address[3] memory who = [alice, bob, carol]; for (uint256 i; i < 3; i++) { vm.prank(who[i]); tok.approve(address(mk), type(uint256).max); }
        I.Terms memory t = I.Terms({token: address(tok), reward: 100e6, bond: 0, deadline: uint64(block.timestamp + 3 days), reviewWindow: 72 hours, escalateWindow: 48 hours, rulingWindow: 7 days,
            rejectBps: 1000, rulingLapseBps: 10_000, forfeitToPosterBps: 5000, silenceBps: 10_000, arbiter: address(0), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: bytes32(0), parent: bytes32(0)});
        address pst = address(0xD0D0); tok.mint(pst, 1e12); vm.prank(pst); tok.approve(address(mk), type(uint256).max);   // v0.7.1: the poster must not be an address of the agent it hires
        vm.prank(pst); bytes32 j1 = mk.post(t); vm.prank(pst); bytes32 j2 = mk.post(t); vm.prank(pst); bytes32 j3 = mk.post(t); vm.prank(pst); bytes32 j4 = mk.post(t);
        vm.prank(carol); vm.expectRevert(I.BadAgent.selector); mk.accept(j1, AG);                       // a stranger cannot
        vm.prank(bob); mk.accept(j1, AG);                                                                // the controller can
        assertEq(mk.openJobsOf(AG), 1);
        bytes32 scope = mk.ACCEPT_SCOPE();
        vm.prank(bob); ctl.grantOperator(AG, op, scope, uint64(block.timestamp + 5 days));
        vm.prank(op); mk.accept(j2, AG);                                                                 // an operator with the accept scope can
        vm.prank(bob); ctl.grantOperator(AG, address(0x77), "other", uint64(block.timestamp + 5 days));
        vm.prank(address(0x77)); vm.expectRevert(I.BadAgent.selector); mk.accept(j3, AG);                // another scope cannot
        vm.prank(bob); master.transferFrom(bob, carol, 99); ctl.sync(AG);                                // control changes hands
        vm.prank(op); vm.expectRevert(I.BadAgent.selector); mk.accept(j3, AG);                           // the old operator is dead
        vm.prank(bob); vm.expectRevert(I.BadAgent.selector); mk.accept(j3, AG);                          // and so is the old controller
        vm.prank(carol); mk.accept(j4, AG);                                                              // the new controller works
        vm.prank(bob); bytes32 j5 = mk.post(t);
        vm.prank(alice); mk.accept(j5, AG);                                                              // the ERC-8004 token's owner still can, as in v0.1
    }

    function test_binding_reply_longer_than_96_bytes_is_unsupported() public {
        master.mint(alice, 99);
        AgentControl c2 = new AgentControl(address(idr), address(new LongBinding(address(master))));
        assertEq(c2.controllerOf(AG), address(0), "only an exact 96-byte struct is a binding");
        vm.expectRevert(IAgentControl.Unreadable.selector); c2.sync(AG);
    }
    function test_agent_token_transfer_that_moves_nothing_reverts_the_whole_sale() public {
        NoopIdentity nid = new NoopIdentity(); nid.mint(alice, AG); master.mint(alice, 99); bind.set(AG, 0, address(master), 99);
        AgentControl c2 = new AgentControl(address(nid), address(bind)); AgentSale s2 = new AgentSale(c2, address(nid));
        vm.prank(bob); tok.approve(address(s2), type(uint256).max);
        vm.startPrank(alice); master.setApprovalForAll(address(s2), true); nid.setApprovalForAll(address(s2), true); s2.list(AG, address(tok), PRICE, uint64(block.timestamp + 1 days), address(0)); vm.stopPrank();
        bytes32 sn = s2.snapshotOf(AG, _markets(), _keys()); uint256 b0 = tok.balanceOf(bob);
        vm.prank(bob); vm.expectRevert(IAgentSale.Stale.selector); s2.buy(AG, sn, _markets(), _keys(), PRICE);
        assertEq(tok.balanceOf(bob), b0, "the buyer keeps the money"); assertEq(master.ownerOf(99), alice);
    }
}
