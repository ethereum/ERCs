// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;
import {Test} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {AgentControl} from "../src/AgentControl.sol";
import {AgentSale} from "../src/AgentSale.sol";
import {ITokyoWork as I} from "../src/ITokyoWork.sol";
import {MockToken, MockRegistry} from "./Mocks.sol";
import {MockIdentity} from "./AgentMocks.sol";

/// NemoArunika (29072): an operator grant expires with no transaction, then detachAgent moves a job out of the open count after the buyer looked.
/// v0.7 left the snapshot unchanged; v0.7.1 (R2-10) pins the number of detach calls, so the snapshot changes and the buy is refused.
contract R2DetachAfterSnapshot is Test {
    function test_R2_detach_after_the_snapshot_changes_the_snapshot() public {
        vm.warp(1_800_000_000);
        address alice = address(0xA11CE); address bob = address(0xB0B); address carol = address(0xCA201); address op = address(0x0F);
        MockIdentity idr = new MockIdentity(); AgentControl ctl = new AgentControl(address(idr), address(0)); AgentSale sale = new AgentSale(ctl, address(idr));
        MockToken tok = new MockToken(); MockRegistry rep = new MockRegistry();
        TokyoWork work = new TokyoWork(0, address(0), address(0x51), address(rep), address(idr), address(ctl));
        idr.mint(alice, 7); tok.mint(bob, 1e12); tok.mint(carol, 1e12);
        vm.prank(bob); tok.approve(address(sale), type(uint256).max); vm.prank(carol); tok.approve(address(work), type(uint256).max);
        vm.startPrank(alice);
        ctl.grantOperator(7, op, bytes32(0), uint64(block.timestamp + 1 days)); idr.approve(address(sale), 7);
        sale.list(7, address(tok), 500e6, uint64(block.timestamp + 20 days), address(0));
        vm.stopPrank();
        I.Terms memory t = I.Terms({token: address(tok), reward: 1e6, bond: 0, deadline: uint64(block.timestamp + 30 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 1 days, rejectBps: 0, rulingLapseBps: 0, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: address(0), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: bytes32(0), parent: bytes32(0)});
        vm.prank(carol); bytes32 job = work.post(t);
        address[] memory mk = new address[](1); mk[0] = address(work); string[] memory ks = new string[](0);
        bytes32 snap = sale.snapshotOf(7, mk, ks);
        vm.prank(op); work.accept(job, 7);
        vm.warp(block.timestamp + 1 days + 1);                       // the grant expires with no transaction
        vm.prank(alice); work.detachAgent(job);
        assertEq(work.openJobsOf(7), 0); assertEq(work.detachedCountOf(7), 1);
        assertTrue(sale.snapshotOf(7, mk, ks) != snap, "the detach changed the snapshot");
        vm.prank(bob); vm.expectRevert(); sale.buy(7, snap, mk, ks, 500e6);   // the buyer's earlier inspection no longer matches
    }
}

/// R2-1 and R2-2 together on a token that makes the market's balance fall by a little LESS than asked, and one that charges on top.
contract R2PartialPayout is Test {
    function test_R2_partial_withdraw_pays_what_left_and_keeps_the_rest_as_credit() public {
        vm.warp(1_800_000_000);
        TokenSkim t = new TokenSkim(); TokyoWork m = new TokyoWork(0, address(0), address(0x51), address(0), address(0), address(0));
        address p = address(0xA1); address w = address(0xB0B);
        t.mint(p, 1e12); t.mint(w, 1e12);
        vm.prank(p); t.approve(address(m), type(uint256).max); vm.prank(w); t.approve(address(m), type(uint256).max);
        I.Terms memory x = I.Terms({token: address(t), reward: 10_000, bond: 0, deadline: uint64(block.timestamp + 30 days), reviewWindow: 72 hours, escalateWindow: 48 hours, rulingWindow: 7 days, rejectBps: 0, rulingLapseBps: 0, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: address(0), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: keccak256("a"), parent: bytes32(0)});
        vm.prank(p); bytes32 id = m.post(x); vm.prank(w); m.accept(id, 0); vm.prank(w); m.deliver(id, keccak256("w"));
        t.setBlock(w, true);                                          // the worker cannot be paid directly: the payout becomes a credit
        vm.prank(p); m.approve(id);
        assertEq(m.claimable(address(t), w), 10_000);
        t.setBlock(w, false); t.setShort(100);                        // now the token moves 100 less than asked on every transfer (a fee on the recipient side)
        vm.prank(w); m.withdraw(address(t), address(0x77));
        assertEq(t.balanceOf(address(0x77)), 9_900, "the recipient got what left");
        assertEq(m.claimable(address(t), w), 100, "R2-1: the part that did not leave stays as a credit, it is not burned");
        assertEq(t.balanceOf(address(m)), m.owed(address(t)), "and the market stays exactly solvent");
    }
}
contract TokenSkim {
    mapping(address => uint256) public balanceOf; mapping(address => mapping(address => uint256)) public allowance; mapping(address => bool) public blocked; uint256 public short;
    function mint(address to, uint256 a) external { balanceOf[to] += a; }
    function setBlock(address a, bool b) external { blocked[a] = b; } function setShort(uint256 s) external { short = s; }
    function approve(address s, uint256 a) external returns (bool) { allowance[msg.sender][s] = a; return true; }
    function transfer(address to, uint256 a) external returns (bool) { require(!blocked[to]); balanceOf[msg.sender] -= a - short; balanceOf[to] += a - short; return true; }
    function transferFrom(address f, address to, uint256 a) external returns (bool) { allowance[f][msg.sender] -= a; balanceOf[f] -= a; balanceOf[to] += a; return true; }
}

// ---- added after the mutation check of the round 2 code: one test per mutant that first survived ----
import {SilenceBpsTest} from "./Fixes32.t.sol";
contract R2Mutation is SilenceBpsTest {
    function test_R2_fee_recipient_alone_equal_to_the_market_is_refused() public {
        address p = vm.computeCreateAddress(address(this), vm.getNonce(address(this)));
        vm.expectRevert(I.BadConfig.selector);
        new TokyoWork(1, p, address(0x51), address(0), address(0), address(0));
    }
    function test_R2_silence_round_up_when_the_remainder_is_one() public {
        I.Terms memory t = _terms(9001); t.reward = 1001; t.bond = 0;       // 1001 * 9001 = 9,010,001: remainder 1, so rounding up must add the whole last unit
        vm.prank(poster); bytes32 id = m.post(t);
        vm.prank(worker); m.accept(id, 5); vm.prank(worker); m.deliver(id, keccak256("w"));
        uint256 w0 = tok.balanceOf(worker);
        vm.warp(block.timestamp + 72 hours); vm.prank(worker); m.claimAfterSilence(id);
        assertEq(tok.balanceOf(worker) - w0, 902, "ceil(9,010,001 / 10,000) = 902");
    }
    function test_R2_stranger_grace_is_capped_at_three_days() public {
        I.Terms memory t = _terms(5000); t.bond = 0; t.reviewWindow = 5 days; t.deadline = uint64(block.timestamp + 60 days);
        vm.prank(poster); bytes32 id = m.post(t);
        vm.prank(worker); m.accept(id, 5); vm.prank(worker); m.deliver(id, keccak256("w"));
        vm.warp(block.timestamp + 5 days + 3 days - 1);
        vm.prank(address(0xBAD)); vm.expectRevert(I.TooEarly.selector); m.claimAfterSilence(id);
        vm.warp(block.timestamp + 1);
        vm.prank(address(0xBAD)); m.claimAfterSilence(id);                  // not after another 5 days: the grace stops at 3
    }
}

import {MockRegistry} from "./Mocks.sol";
contract R2ArbiterOwnsAgent is Test {
    function test_R2_the_jobs_arbiter_cannot_be_the_hired_agent_through_another_address() public {
        vm.warp(1_800_000_000);
        MockRegistry reg = new MockRegistry(); address A = address(0xAAA); address B = address(0xBBB); address poster = address(0xA1);
        reg.setOwner(7, A); reg.setWallet(7, B); vm.etch(A, hex"00");   // the arbiter must be a contract
        TokyoWork m = new TokyoWork(0, address(0), address(0x51), address(reg), address(reg), address(0)); MockToken tok = new MockToken();
        tok.mint(poster, 1e12); tok.mint(B, 1e12); vm.prank(poster); tok.approve(address(m), type(uint256).max); vm.prank(B); tok.approve(address(m), type(uint256).max);
        I.Terms memory t = I.Terms({token: address(tok), reward: 1e6, bond: 0, deadline: uint64(block.timestamp + 3 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 1 days, rejectBps: 1000, rulingLapseBps: 10_000, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: A, admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: bytes32(0), parent: bytes32(0)});
        vm.prank(poster); bytes32 id = m.post(t);
        vm.prank(B); vm.expectRevert(I.SelfDeal.selector); m.accept(id, 7);   // A, the arbiter, owns agent 7; B is its wallet
    }
}

contract TokenOver {   // takes `extra` more than asked from the sender on every transfer
    mapping(address => uint256) public balanceOf; mapping(address => mapping(address => uint256)) public allowance; uint256 public extra;
    function mint(address to, uint256 a) external { balanceOf[to] += a; } function setExtra(uint256 e) external { extra = e; }
    function approve(address s, uint256 a) external returns (bool) { allowance[msg.sender][s] = a; return true; }
    function transfer(address to, uint256 a) external returns (bool) { balanceOf[msg.sender] -= a + extra; balanceOf[to] += a; return true; }
    function transferFrom(address f, address to, uint256 a) external returns (bool) { allowance[f][msg.sender] -= a; balanceOf[f] -= a; balanceOf[to] += a; return true; }
}
contract R2Over is Test {
    function test_R2_a_token_that_takes_more_than_asked_costs_the_market_never_lowers_what_it_owes_by_more() public {
        vm.warp(1_800_000_000);
        TokenOver t = new TokenOver(); TokyoWork m = new TokyoWork(0, address(0), address(0x51), address(0), address(0), address(0));
        address p = address(0xA1); address w = address(0xB0B);
        t.mint(p, 1e12); vm.prank(p); t.approve(address(m), type(uint256).max);
        I.Terms memory x = I.Terms({token: address(t), reward: 10_000, bond: 0, deadline: uint64(block.timestamp + 30 days), reviewWindow: 72 hours, escalateWindow: 48 hours, rulingWindow: 7 days, rejectBps: 0, rulingLapseBps: 0, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: address(0), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: keccak256("a"), parent: bytes32(0)});
        vm.prank(p); bytes32 a = m.post(x); x.contentHash = keccak256("b"); vm.prank(p); m.post(x);
        vm.prank(w); m.accept(a, 0); vm.prank(w); m.deliver(a, keccak256("w"));
        t.setExtra(500);
        vm.prank(p); vm.expectRevert(I.BadToken.selector); m.approve(a);   // v0.7.2: undone instead of paid from other jobs' escrow
        assertEq(m.owed(address(t)), 20_000); assertEq(t.balanceOf(address(m)), 20_000);
    }
}

contract TokenLate {   // balanceOf becomes too expensive to read inside the gas cap after the job is funded
    mapping(address => uint256) bal; mapping(address => mapping(address => uint256)) al; bool public heavy;
    function mint(address a, uint256 n) external { bal[a] += n; } function setHeavy(bool h) external { heavy = h; }
    function balanceOf(address a) external view returns (uint256) { if (heavy) { uint256 x; for (uint256 i; i < 400; i++) { x += uint256(keccak256(abi.encode(a, i))) & 1; } if (x > 1e6) return 0; } return bal[a]; }
    function approve(address s, uint256 n) external returns (bool) { al[msg.sender][s] = n; return true; }
    function transfer(address to, uint256 n) external returns (bool) { bal[msg.sender] -= n; bal[to] += n; return true; }
    function transferFrom(address f, address to, uint256 n) external returns (bool) { al[f][msg.sender] -= n; bal[f] -= n; bal[to] += n; return true; }
    function raw(address a) external view returns (uint256) { return bal[a]; }
}
contract R2UnreadableAtPayout is Test {
    function test_R2_an_unreadable_balance_at_payout_is_a_credit_not_a_transfer() public {
        vm.warp(1_800_000_000);
        TokenLate t = new TokenLate(); TokyoWork m = new TokyoWork(0, address(0), address(0x51), address(0), address(0), address(0));
        address p = address(0xA1); address w = address(0xB0B);
        t.mint(p, 1e12); vm.prank(p); t.approve(address(m), type(uint256).max);
        I.Terms memory x = I.Terms({token: address(t), reward: 10_000, bond: 0, deadline: uint64(block.timestamp + 30 days), reviewWindow: 72 hours, escalateWindow: 48 hours, rulingWindow: 7 days, rejectBps: 0, rulingLapseBps: 0, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: address(0), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: keccak256("a"), parent: bytes32(0)});
        vm.prank(p); bytes32 a = m.post(x); vm.prank(w); m.accept(a, 0); vm.prank(w); m.deliver(a, keccak256("w"));
        t.setHeavy(true);
        uint256 g = gasleft(); t.balanceOf(address(m)); assertGt(g - gasleft(), 30_000);
        vm.prank(p); m.approve(a);
        assertEq(t.raw(w), 0, "nothing was sent to the worker");
        assertEq(m.claimable(address(t), w), 10_000, "the whole payout is a credit");
    }
}
