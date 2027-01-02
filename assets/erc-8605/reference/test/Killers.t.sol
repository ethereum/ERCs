// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {PanelArbiter} from "../src/PanelArbiter.sol";
import {AgentControl} from "../src/AgentControl.sol";
import {AgentSale} from "../src/AgentSale.sol";
import {ITokyoWork as I} from "../src/ITokyoWork.sol";
import {IAgentSale, IAgentControl} from "../src/IAgentHandover.sol";
import {MockToken, MockRegistry, MockTender} from "./Mocks.sol";
import {MockIdentity, MockBinding, MockNFT} from "./AgentMocks.sol";

/// @dev Burns ~60k gas inside every payout transfer (like a proxy token with hooks): fine within the 200k allowance, impossible with a starved call.
contract GasHungryToken is MockToken {
    function transfer(address to, uint256 a) external override returns (bool) {
        uint256 g0 = gasleft(); while (g0 - gasleft() < 60_000) {}
        _move(msg.sender, to, a); return true;
    }
}

/// @dev A reputation registry that, during the feedback call, tries to settle ANOTHER job (claimAfterSilence is open to any caller, so only the lock stops it).
contract ReenteringRegistry {
    mapping(uint256 => address) public ownerOf; mapping(uint256 => address) public getAgentWallet;
    address public market; bytes32 public victim; bool public tried; bool public lastOk;
    function setOwner(uint256 id, address o) external { ownerOf[id] = o; }
    function arm(address m, bytes32 v) external { market = m; victim = v; }
    function giveFeedback(uint256, int128, uint8, string calldata, string calldata, string calldata, string calldata, bytes32) external {
        tried = true; (lastOk,) = market.call(abi.encodeWithSelector(TokyoWork.claimAfterSilence.selector, victim));
    }
}

contract KillersWork is Test {
    TokyoWork m; MockToken tok; MockRegistry reg; MockToken tok2;
    address poster = address(0xA11CE); address worker = address(0xB0B); address arb = address(0xA2B); address feeTo = address(0xFEE); address sink = address(0x51);
    uint256 constant R = 1000e6; uint256 constant B = 100e6;

    function setUp() public {
        vm.warp(1_800_000_000);
        reg = new MockRegistry(); m = new TokyoWork(500, feeTo, sink, address(reg), address(reg), address(0));
        tok = new MockToken(); tok2 = new MockToken();
        _fund(poster, tok); _fund(worker, tok); _fund(worker, tok2); _fund(poster, tok2);
    }
    function _fund(address who, MockToken t) internal { t.mint(who, 1e15); vm.prank(who); t.approve(address(m), type(uint256).max); }
    function _terms(address token, address arbiter, uint256 reward, uint256 bond) internal view returns (I.Terms memory t) {
        t = I.Terms({token: token, reward: reward, bond: bond, deadline: uint64(block.timestamp + 3 days), reviewWindow: 72 hours, escalateWindow: 48 hours, rulingWindow: 7 days,
            rejectBps: 1000, rulingLapseBps: 10_000, forfeitToPosterBps: 5000, silenceBps: 10_000, arbiter: arbiter, admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: keccak256("c"), parent: bytes32(0)});
    }
    function _post(I.Terms memory t) internal returns (bytes32 id) { vm.prank(poster); id = m.post(t); }

    // ---- boundaries (M01, M21, M09-like): accept needs now < deadline; deliver now <= deadline; expire needs now > deadline
    function test_deadline_boundary_accept_deliver_expire() public {
        bytes32 a = _post(_terms(address(tok), arb, R, B)); bytes32 b = _post(_terms(address(tok), arb, R, B)); bytes32 c = _post(_terms(address(tok), arb, R, B)); bytes32 d = _post(_terms(address(tok), arb, R, B));
        uint64 dl = m.getJob(a).terms.deadline;
        vm.prank(worker); m.accept(a, 0); vm.prank(worker); m.accept(c, 0);
        vm.warp(dl - 1); vm.prank(worker); m.accept(b, 0);                                  // one second before: allowed
        vm.warp(dl);
        vm.prank(worker); vm.expectRevert(I.TooLate.selector); m.accept(d, 0);              // at the deadline second: refused
        vm.prank(worker); m.deliver(a, keccak256("x"));                                    // but delivery is still allowed at the deadline second
        vm.expectRevert(I.TooEarly.selector); m.expire(c);                                  // so expiry is NOT allowed at the deadline second
        vm.warp(dl + 1); m.expire(c);
        assertEq(uint8(m.statusOf(c)), uint8(I.Status.Refunded));
    }

    // ---- rounding directions (M02, M06, M07)
    function testFuzz_fee_rounds_down(uint96 reward) public {
        reward = uint96(bound(reward, 1000, 1e12)); uint256 f0 = tok.balanceOf(feeTo);
        _post(_terms(address(tok), arb, reward, 0));
        assertEq(tok.balanceOf(feeTo) - f0, uint256(reward) * 500 / 10_000);
    }
    function test_fee_odd_reward_is_floor() public { _post(_terms(address(tok), arb, 1999, 0)); assertEq(tok.balanceOf(feeTo), 99); }
    function test_rejection_share_rounds_down_in_favor_of_poster() public {
        I.Terms memory t = _terms(address(tok), address(0), 1001, 0); t.rejectBps = 3333;
        bytes32 id = _post(t); vm.prank(worker); m.accept(id, 0); vm.prank(worker); m.deliver(id, keccak256("w")); vm.prank(poster); m.reject(id, keccak256("r"));
        uint256 w0 = tok.balanceOf(worker); uint256 p0 = tok.balanceOf(poster);
        m.settleRejection(id);
        assertEq(tok.balanceOf(worker) - w0, 333); assertEq(tok.balanceOf(poster) - p0, 668);
    }
    function test_forfeit_split_uses_the_poster_share_not_its_complement() public {
        I.Terms memory t = _terms(address(tok), address(0), R, 1000); t.forfeitToPosterBps = 3000;
        bytes32 id = _post(t); vm.prank(worker); m.accept(id, 0); vm.warp(block.timestamp + 3 days + 1);
        uint256 p0 = tok.balanceOf(poster); uint256 s0 = tok.balanceOf(sink);
        m.expire(id);
        assertEq(tok.balanceOf(poster) - p0, R + 300); assertEq(tok.balanceOf(sink) - s0, 700);
    }

    // ---- LowGas (M14): over every gas limit, a settlement either reverts or writes the feedback
    function test_no_gas_limit_settles_an_agent_job_without_the_feedback() public {
        reg.setOwner(7, worker);
        bytes32 id = _post(_terms(address(tok), arb, R, B)); vm.prank(worker); m.accept(id, 7); vm.warp(block.timestamp + 3 days + 1);
        uint256 snap = vm.snapshotState(); uint256 settledAt; uint256 revertedAt;
        for (uint256 g = 120_000; g <= 700_000; g += 3_000) {
            (bool ok,) = address(m).call{gas: g}(abi.encodeWithSelector(m.expire.selector, id));
            if (ok) { assertEq(reg.n(), 1, "settled without feedback"); if (settledAt == 0) settledAt = g; } else { assertEq(reg.n(), 0); revertedAt = g; }
            vm.revertToState(snap);
        }
        assertGt(settledAt, revertedAt, "sweep must see both a failing and a passing region");
    }

    // ---- starving the payout transfer: the caller cannot turn a payable transfer into a credit (the 1/64 left after a starved call cannot finish the credit write, so the whole call reverts)
    function test_caller_cannot_force_a_credit_by_starving_the_transfer() public {
        GasHungryToken g = new GasHungryToken(); _fund(poster, g); _fund(worker, g);
        bytes32 id = _post(_terms(address(g), address(0), R, 0)); vm.prank(worker); m.accept(id, 0); vm.prank(worker); m.deliver(id, keccak256("w")); vm.warp(block.timestamp + 72 hours);
        uint256 snap = vm.snapshotState(); uint256 okCount; uint256 failCount;
        for (uint256 gas = 60_000; gas <= 400_000; gas += 1_000) {
            (bool ok,) = address(m).call{gas: gas}(abi.encodeWithSelector(m.claimAfterSilence.selector, id));
            if (ok) { okCount++; assertEq(m.claimable(address(g), worker), 0, "forced credit"); assertEq(g.balanceOf(worker) >= R, true); } else failCount++;
            vm.revertToState(snap);
        }
        assertGt(okCount, 0); assertGt(failCount, 0);
    }

    // ---- tender: the bond is clamped to the awarded price (M18); surplus returns to the poster
    function test_awarded_price_below_bond_clamps_the_bond() public {
        MockTender td = new MockTender(); bytes32 id = _post(_terms(address(tok), arb, R, 800e6));
        td.set(poster, MockTender.Phase.Awarded, keccak256(abi.encode(block.chainid, address(m), id)), worker, 300e6);
        vm.prank(poster); m.reserveFromTender(id, address(td), 0);
        assertEq(m.getJob(id).terms.bond, 300e6); assertEq(m.getJob(id).terms.reward, 300e6);
        uint256 w0 = tok.balanceOf(worker); vm.prank(worker); m.accept(id, 0);
        assertEq(w0 - tok.balanceOf(worker), 300e6, "bond pulled is the clamped bond");
        assertEq(m.owed(address(tok)), 600e6);
    }

    // ---- sub-jobs must pay in the parent's token (M50): the budget is counted in one unit
    function test_sub_job_in_another_token_is_refused() public {
        bytes32 parent = _post(_terms(address(tok), arb, R, B)); vm.prank(worker); m.accept(parent, 0);
        I.Terms memory c = _terms(address(tok2), arb, 100e6, 0); c.deadline = m.getJob(parent).terms.deadline;
        vm.prank(worker); vm.expectRevert(I.BadTerms.selector); m.postSub(parent, c);
    }

    // ---- panel threshold (M22, M23)
    function test_panel_needs_a_strict_majority_and_resolves_at_exactly_the_threshold() public {
        address[] memory four = new address[](4); for (uint256 i; i < 4; i++) four[i] = address(uint160(0x90 + i));
        try new PanelArbiter(m, four, 2) { fail("2-of-4 is not a strict majority and must be refused"); } catch {}
        address[] memory three = new address[](3); for (uint256 i; i < 3; i++) three[i] = address(uint160(0x90 + i));
        PanelArbiter pa = new PanelArbiter(m, three, 2);
        bytes32 id = _post(_terms(address(tok), address(pa), R, B)); vm.prank(worker); m.accept(id, 0); vm.prank(worker); m.deliver(id, keccak256("w"));
        vm.prank(poster); m.reject(id, keccak256("r")); vm.prank(worker); m.dispute(id);
        vm.prank(three[0]); pa.vote(id, true); assertEq(uint8(m.statusOf(id)), uint8(I.Status.Disputed));
        vm.prank(three[1]); pa.vote(id, true);
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Paid), "second yes of three (threshold 2) must resolve");
    }

    // ---- the registry callback is a call with gas: it must not be able to settle other jobs (lock holds)
    function test_registry_callback_cannot_reenter_the_market() public {
        ReenteringRegistry rr = new ReenteringRegistry(); TokyoWork m2 = new TokyoWork(0, address(0), sink, address(rr), address(rr), address(0));
        MockToken t = new MockToken(); t.mint(poster, 1e12); t.mint(worker, 1e12);
        vm.prank(poster); t.approve(address(m2), type(uint256).max); vm.prank(worker); t.approve(address(m2), type(uint256).max);
        rr.setOwner(7, worker);
        I.Terms memory tm = _terms(address(t), address(0), 1000e6, 0);
        vm.startPrank(poster); bytes32 a = m2.post(tm); bytes32 b = m2.post(tm); vm.stopPrank();
        vm.startPrank(worker); m2.accept(a, 7); m2.accept(b, 0); m2.deliver(a, keccak256("a")); m2.deliver(b, keccak256("b")); vm.stopPrank();
        rr.arm(address(m2), b);
        vm.prank(poster); m2.approve(a);   // v0.7.3: a silence settlement writes no mark, so the callback is reached through an approval
        assertTrue(rr.tried(), "callback happened"); assertFalse(rr.lastOk(), "re-entrant settle must fail");
        assertEq(uint8(m2.statusOf(b)), uint8(I.Status.Delivered));
    }

    // ---- view hygiene (finding F2): listIds with a huge limit overflows
    function test_listIds_with_max_limit_does_not_overflow() public {
        _post(_terms(address(tok), arb, R, B)); _post(_terms(address(tok), arb, R, B));
        assertEq(m.listIds(0, type(uint256).max).length, 2);
        assertEq(m.listIds(1, type(uint256).max).length, 1, "offset 1 + max limit must clamp, not panic");
    }
}

// ============================================================ handover

contract NoopNFT {
    mapping(uint256 => address) public ownerOf; function mint(address to, uint256 id) external { ownerOf[id] = to; }
    function getApproved(uint256) external view returns (address) { return msg.sender; }   // always "approved" for the asker
    function isApprovedForAll(address, address) external pure returns (bool) { return true; }
    function transferFrom(address, address, uint256) external {}                            // succeeds and moves nothing
}

contract KillersHandover is Test {
    MockIdentity idr; MockBinding bind; AgentControl ctl; AgentSale sale; MockToken tok; MockNFT master;
    address alice = address(0xA11CE); address bob = address(0xB0B); address carol = address(0xCA201);
    uint256 constant AG = 7; uint256 constant PRICE = 500e6;
    function setUp() public {
        vm.warp(1_800_000_000);
        idr = new MockIdentity(); bind = new MockBinding(); master = new MockNFT(); tok = new MockToken();
        ctl = new AgentControl(address(idr), address(bind)); sale = new AgentSale(ctl, address(idr));
        idr.mint(alice, AG);
        address[3] memory who = [alice, bob, carol];
        for (uint256 i; i < 3; i++) { tok.mint(who[i], 1e12); vm.prank(who[i]); tok.approve(address(sale), type(uint256).max); }
    }
    function _none() internal pure returns (address[] memory a) { a = new address[](0); }
    function _nokeys() internal pure returns (string[] memory k) { k = new string[](0); }
    function _snap(uint256 id) internal view returns (bytes32) { return sale.snapshotOf(id, _none(), _nokeys()); }
    function _list(uint256 id, address seller) internal { vm.startPrank(seller); idr.approve(address(sale), id); sale.list(id, address(tok), PRICE, uint64(block.timestamp + 1 days), address(0)); vm.stopPrank(); }

    // M26: first sync of an agent nobody controls must agree with the view (epoch 1)
    function test_sync_of_an_unowned_agent_agrees_with_epochOf() public {
        assertEq(ctl.epochOf(777), 0, "an agent that cannot be read reports only what was recorded");
        vm.expectRevert(IAgentControl.Unreadable.selector); ctl.sync(777);                      // and sync refuses to record it
    }

    // M34: an A -> B -> A round trip that WAS synced advances the epoch; a snapshot taken before it must no longer match even though controller and every other field are identical
    function test_synced_round_trip_voids_an_old_snapshot_via_the_epoch_alone() public {
        _list(AG, alice); bytes32 old = _snap(AG);
        vm.prank(alice); idr.transferFrom(alice, bob, AG); ctl.sync(AG);
        vm.prank(bob); idr.transferFrom(bob, alice, AG); ctl.sync(AG);
        vm.prank(alice); idr.approve(address(sale), AG);
        assertEq(ctl.controllerOf(AG), alice); assertEq(ctl.epochOf(AG), 3);
        vm.prank(bob); vm.expectRevert(IAgentSale.Stale.selector); sale.buy(AG, old, _none(), _nokeys(), PRICE);   // the listing died with the change of control
        _list(AG, alice);
        vm.prank(bob); vm.expectPartialRevert(IAgentSale.SnapshotMismatch.selector); sale.buy(AG, old, _none(), _nokeys(), PRICE);
        bytes32 fresh = _snap(AG); assertTrue(fresh != old);
        vm.prank(bob); sale.buy(AG, fresh, _none(), _nokeys(), PRICE);
    }

    // M37: a control token whose transferFrom "succeeds" without moving anything must not take the buyer's money
    function test_a_control_token_that_does_not_move_reverts_and_the_buyer_keeps_the_money() public {
        NoopNFT n = new NoopNFT(); n.mint(alice, 1); bind.set(50, 0, address(n), 1);
        idr.mint(alice, 50); vm.prank(alice); idr.approve(address(sale), 50);                       // a bound agent: the ERC-8004 token is the seller's and approved
        vm.prank(alice); sale.list(50, address(tok), PRICE, uint64(block.timestamp + 1 days), address(0));
        bytes32 s = _snap(50); uint256 b0 = tok.balanceOf(bob);
        vm.prank(bob); vm.expectRevert(IAgentSale.Stale.selector); sale.buy(50, s, _none(), _nokeys(), PRICE);
        assertEq(tok.balanceOf(bob), b0); assertEq(tok.balanceOf(address(sale)), 0); assertEq(n.ownerOf(1), alice);
    }

    // M40: anyone may cancel exactly at the expiry second, not before
    function test_third_party_cancel_opens_exactly_at_expiry() public {
        _list(AG, alice); uint64 exp = sale.listingOf(AG).expiresAt;
        vm.warp(exp - 1); vm.prank(carol); vm.expectRevert(IAgentSale.NotSeller.selector); sale.cancel(AG);
        vm.warp(exp); vm.prank(carol); sale.cancel(AG);
        assertEq(sale.listingOf(AG).seller, address(0));
        vm.expectRevert(IAgentSale.NoListing.selector); vm.prank(carol); sale.cancel(AG);
    }

    // M42: if the payment token lost balance below what the sale owes, a new pull must revert Insolvent
    function test_sale_refuses_a_new_pull_when_the_token_shrank_below_what_is_owed() public {
        tok.setBlocked(alice, true);                                  // alice's proceeds become a credit held by the sale
        _list(AG, alice); bytes32 s = _snap(AG); vm.prank(bob); sale.buy(AG, s, _none(), _nokeys(), PRICE);
        assertEq(sale.owed(address(tok)), PRICE);
        tok.shrink(address(sale), 1);                                 // negative rebase
        idr.mint(bob, 8); vm.startPrank(bob); idr.approve(address(sale), 8); sale.list(8, address(tok), PRICE, uint64(block.timestamp + 1 days), address(0)); vm.stopPrank();
        bytes32 s2 = _snap(8); vm.prank(carol); vm.expectRevert(IAgentSale.Insolvent.selector); sale.buy(8, s2, _none(), _nokeys(), PRICE);
    }

    // M45: after a sale the control change must be RECORDED (not merely visible through the epoch view)
    function test_buy_records_the_control_change() public {
        _list(AG, alice); bytes32 s = _snap(AG); vm.prank(bob); sale.buy(AG, s, _none(), _nokeys(), PRICE);
        assertFalse(ctl.isStale(AG), "buy must leave nothing for a later sync to discover");
        assertEq(ctl.epochAt(AG, uint64(block.timestamp)), 2);
    }

    // F3 (informational): epochAt walks back through every recorded change after `t`; a controller who flips an agent many times makes old queries expensive
    function test_epochAt_cost_stays_small_with_many_recorded_changes() public {
        vm.prank(alice); ctl.sync(AG); uint64 t0 = uint64(block.timestamp);
        address a = alice; address b = bob;
        for (uint256 i; i < 600; i++) { vm.warp(block.timestamp + 1); vm.prank(a); idr.transferFrom(a, b, AG); ctl.sync(AG); (a, b) = (b, a); }
        uint256 g0 = gasleft(); ctl.epochAt(AG, t0); uint256 used = g0 - gasleft();
        emit log_named_uint("epochAt gas after 600 recorded changes (t = first)", used);
        uint256 g1 = gasleft(); ctl.epochAt(AG, uint64(block.timestamp)); uint256 used2 = g1 - gasleft();
        emit log_named_uint("epochAt gas for the newest time", used2);
        assertLt(used, 100_000, "binary search: history length must not make old queries expensive");
    }

    // F4: the snapshot reads the agent URI and metadata through a gas-capped staticcall and treats a failed read as "no value".
    //     An oversized URI exceeds the cap, so every oversized URI hashes the same and a swap between two of them is invisible to the buyer's snapshot.
    function _big(bytes1 c, uint256 n) internal pure returns (string memory) { bytes memory u = new bytes(n); for (uint256 j; j < n; j++) u[j] = c; return string(u); }
    function test_F4_swapping_an_oversized_agent_uri_changes_the_snapshot() public {
        vm.prank(alice); idr.setAgentURI(AG, _big("a", 12_000)); bytes32 s1 = _snap(AG);
        vm.prank(alice); idr.setAgentURI(AG, _big("b", 12_000)); bytes32 s2 = _snap(AG);
        assertTrue(s1 != s2, "two different oversized URIs produce the same snapshot");
    }
    function test_F4_swapping_oversized_metadata_changes_the_snapshot() public {
        string[] memory keys = new string[](1); keys[0] = "card";
        vm.prank(alice); idr.setMetadata(AG, "card", bytes(_big("a", 12_000))); bytes32 s1 = sale.snapshotOf(AG, _none(), keys);
        vm.prank(alice); idr.setMetadata(AG, "card", bytes(_big("b", 12_000))); bytes32 s2 = sale.snapshotOf(AG, _none(), keys);
        assertTrue(s1 != s2, "two different oversized metadata values produce the same snapshot");
    }
}
