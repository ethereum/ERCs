// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;
import {Test} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {ITokyoWork as I} from "../src/ITokyoWork.sol";
import {MockToken, MockRegistry, MockTender} from "./Mocks.sol";
import {IAgentSale} from "../src/IAgentHandover.sol";
import {HandoverBase} from "./AgentHandover.t.sol";
import {MockIdentity} from "./AgentMocks.sol";
import {SplitWorker} from "../src/SplitWorker.sol";

/// Mutation-gap tests (R2B): an ERC-1271 signer that answers with fewer than 32 bytes must not be admitted.
contract Short1271 {
    // returns exactly 4 bytes: the magic value with no padding
    fallback() external { assembly { mstore(0, 0x1626ba7e00000000000000000000000000000000000000000000000000000000) return(0, 4) } }
}
contract Group { mapping(address=>bool) public isMember; function set(address a) external { isMember[a] = true; } }
contract R2NewGap is Test {
    TokyoWork m; MockToken tok; MockRegistry reg;
    address poster = address(0xA11CE); address worker = address(0xB0B); address sinkA = address(0x51);
    function setUp() public {
        vm.warp(1_800_000_000);
        reg = new MockRegistry();
        m = new TokyoWork(0, address(0), sinkA, address(reg), address(reg), address(0));
        tok = new MockToken(); tok.mint(poster, 1e12); tok.mint(worker, 1e12);
        vm.prank(poster); tok.approve(address(m), type(uint256).max); vm.prank(worker); tok.approve(address(m), type(uint256).max);
    }
    function test_1271_short_answer_is_not_an_admission() public {
        Short1271 c = new Short1271();
        I.Terms memory t = I.Terms({token: address(tok), reward: 1_000_000, bond: 0, deadline: uint64(block.timestamp + 3 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 1 days,
            rejectBps: 0, rulingLapseBps: 0, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: address(0), admitter: address(c), reservedFor: address(0), reservedUntil: 0, contentHash: keccak256("c"), parent: bytes32(0)});
        vm.prank(poster); bytes32 id = m.post(t);
        vm.prank(worker); vm.expectRevert(I.BadAdmission.selector);
        m.acceptWithAdmission(id, 0, uint64(block.timestamp + 1 hours), hex"00");
    }
    function test_reservation_for_a_group_member_of_the_arbiter_is_refused_at_post() public {
        Group g = new Group(); g.set(worker);
        I.Terms memory t = I.Terms({token: address(tok), reward: 1_000_000, bond: 0, deadline: uint64(block.timestamp + 3 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 1 days,
            rejectBps: 0, rulingLapseBps: 5000, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: address(g), admitter: address(0), reservedFor: worker, reservedUntil: uint64(block.timestamp + 1 days), contentHash: keccak256("c"), parent: bytes32(0)});
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.post(t);
        t.reservedFor = address(0xCAFE);   // a non-member is fine
        vm.prank(poster); m.post(t);
    }
    function test_tender_winner_cannot_be_the_admitter_or_the_sink() public {
        I.Terms memory t = I.Terms({token: address(tok), reward: 1_000_000, bond: 0, deadline: uint64(block.timestamp + 3 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 1 days,
            rejectBps: 0, rulingLapseBps: 0, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: address(0), admitter: address(0xAD), reservedFor: address(0), reservedUntil: 0, contentHash: keccak256("c"), parent: bytes32(0)});
        vm.prank(poster); bytes32 id = m.post(t);
        MockTender td = new MockTender(); td.setContent(keccak256("c"));
        bytes32 ref = keccak256(abi.encode(block.chainid, address(m), id));
        td.set(poster, MockTender.Phase.Awarded, ref, address(0xAD), 100_000);
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.reserveFromTender(id, address(td), bytes32(uint256(1)));
        td.set(poster, MockTender.Phase.Awarded, ref, sinkA, 100_000);
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.reserveFromTender(id, address(td), bytes32(uint256(1)));
        td.set(poster, MockTender.Phase.Awarded, ref, worker, 100_000);
        vm.prank(poster); m.reserveFromTender(id, address(td), bytes32(uint256(1)));
        assertEq(m.getJob(id).terms.reservedFor, worker);
    }
}

/// A buyer contract: after the handover it owns the agent token, so a callback from the payout token can still rewrite the agent's URI through it.
contract PokeBuyer {
    MockIdentity idr; uint256 id; address public token;
    constructor(MockIdentity i, uint256 id_) { idr = i; id = id_; }
    function setToken(address t) external { token = t; }
    function poke() external { require(msg.sender == token, "x"); idr.setAgentURI(id, "ipfs://rewritten-in-the-payout"); }
    function approveToken(address t, address spender) external { (bool ok,) = t.call(abi.encodeWithSignature("approve(address,uint256)", spender, type(uint256).max)); require(ok); }
    function buy(address sale, uint256 ag, bytes32 sn, address[] calldata m, string[] calldata k, uint256 price) external { IAgentSale(sale).buy(ag, sn, m, k, price); }
}
contract PayoutHookToken {
    mapping(address => uint256) public balanceOf; mapping(address => mapping(address => uint256)) public allowance; PokeBuyer public buyer;
    function mint(address to, uint256 a) external { balanceOf[to] += a; }
    function approve(address s, uint256 a) external returns (bool) { allowance[msg.sender][s] = a; return true; }
    function setBuyer(PokeBuyer b) external { buyer = b; }
    function transferFrom(address f, address to, uint256 a) external returns (bool) { allowance[f][msg.sender] -= a; balanceOf[f] -= a; balanceOf[to] += a; return true; }
    function transfer(address to, uint256 a) external returns (bool) { balanceOf[msg.sender] -= a; balanceOf[to] += a; buyer.poke(); return true; }
}
contract R2NewGapSale is HandoverBase {
    function test_a_payout_callback_that_rewrites_the_uri_undoes_the_sale() public {
        PokeBuyer pb = new PokeBuyer(idr, AG); PayoutHookToken ht = new PayoutHookToken(); ht.setBuyer(pb); pb.setToken(address(ht));
        ht.mint(address(pb), PRICE); pb.approveToken(address(ht), address(sale));
        vm.startPrank(alice); idr.approve(address(sale), AG); sale.list(AG, address(ht), PRICE, uint64(block.timestamp + 1 days), address(0)); vm.stopPrank();
        bytes32 sn = _snap();
        vm.expectRevert(IAgentSale.Stale.selector); pb.buy(address(sale), AG, sn, _markets(), _keys(), PRICE);
        assertEq(idr.ownerOf(AG), alice, "the sale was undone");
    }
}

/// Refuses to pay one address (so the market keeps a credit for it), then, once armed, calls `distribute` on a target in the middle of the next transfer.
contract GateToken {
    mapping(address => uint256) public balanceOf; mapping(address => mapping(address => uint256)) public allowance;
    address public blocked; address public target; bool public hookRan; bool public hookReentered;
    function mint(address to, uint256 a) external { balanceOf[to] += a; }
    function approve(address s, uint256 a) external returns (bool) { allowance[msg.sender][s] = a; return true; }
    function setBlocked(address b) external { blocked = b; }
    function arm(address t) external { target = t; hookRan = false; hookReentered = false; }
    function transferFrom(address f, address t, uint256 a) external returns (bool) { allowance[f][msg.sender] -= a; balanceOf[f] -= a; balanceOf[t] += a; return true; }
    function transfer(address to, uint256 a) external returns (bool) {
        if (to == blocked) return false;
        balanceOf[msg.sender] -= a; balanceOf[to] += a;
        if (target != address(0)) { hookRan = true; (bool ok,) = target.call(abi.encodeWithSignature("distribute(address)", address(this))); hookReentered = ok; target = address(0); }
        return true;
    }
}
contract R2NewGapTeam is Test {
    TokyoWork m; GateToken gt; SplitWorker team; address poster = address(0xA1); address a = address(0xA1A); address b = address(0xB1B);
    function setUp() public {
        vm.warp(1_800_000_000);
        m = new TokyoWork(0, address(0), address(0x51), address(0), address(0), address(0)); gt = new GateToken();
        gt.mint(poster, 1e12); vm.prank(poster); gt.approve(address(m), type(uint256).max);
        address[] memory mem = new address[](2); mem[0] = a; mem[1] = b; uint16[] memory sh = new uint16[](2); sh[0] = 5000; sh[1] = 5000;
        team = new SplitWorker(m, mem, sh); vm.prank(a); team.join(); vm.prank(b); team.join();
    }
    function _creditForTeam() internal {
        I.Terms memory t = I.Terms({token: address(gt), reward: 100e6, bond: 0, deadline: uint64(block.timestamp + 3 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 1 days,
            rejectBps: 0, rulingLapseBps: 5_000, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: address(0), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: keccak256("c"), parent: bytes32(0)});
        vm.prank(poster); bytes32 id = m.post(t);
        vm.prank(a); team.accept(id, 0); vm.prank(a); team.deliver(id, keccak256("w"));
        gt.setBlocked(address(team));
        vm.prank(poster); m.approve(id);
        gt.setBlocked(address(0));
        assertGt(m.claimable(address(gt), address(team)), 0, "credit exists");
    }
    // both claimCredit overloads keep the team's lock while the market pays out
    function test_claimCredit_to_holds_the_lock_during_the_payout() public {
        _creditForTeam(); gt.arm(address(team));
        team.claimCredit(address(gt), address(team));
        assertTrue(gt.hookRan()); assertFalse(gt.hookReentered(), "distribute must revert while a credit claim is running");
    }
    function test_claimCredit_plain_holds_the_lock_during_the_payout() public {
        _creditForTeam(); gt.arm(address(team));
        team.claimCredit(address(gt));
        assertTrue(gt.hookRan()); assertFalse(gt.hookReentered(), "distribute must revert while a credit claim is running");
    }
}

/// A payout token that takes twice what it was asked for (the extra one goes to a third address) while answering true.
contract TakesMoreToken is MockToken {
    function transfer(address to, uint256 a) external override returns (bool) { _move(msg.sender, to, a); _move(msg.sender, address(0xDEAD), a); return true; }
}
contract R2NewGapSale2 is HandoverBase {
    function test_a_token_that_takes_more_than_asked_is_clamped_in_the_sale_payout() public {
        TakesMoreToken tm = new TakesMoreToken(); tm.mint(bob, 1e12); vm.prank(bob); tm.approve(address(sale), type(uint256).max);
        tm.mint(address(sale), PRICE);   // a stray balance that covers the extra take
        vm.startPrank(alice); idr.approve(address(sale), AG); sale.list(AG, address(tm), PRICE, uint64(block.timestamp + 1 days), address(0)); vm.stopPrank();
        bytes32 s = _snap();
        vm.prank(bob); vm.expectRevert(IAgentSale.BadToken.selector); sale.buy(AG, s, _markets(), _keys(), PRICE);   // v0.7.2: undone, not clamped
        assertEq(idr.ownerOf(AG), alice);
    }
}
