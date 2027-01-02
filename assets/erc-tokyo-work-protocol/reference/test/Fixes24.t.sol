// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {SplitWorker} from "../src/SplitWorker.sol";
import {PanelArbiter} from "../src/PanelArbiter.sol";
import {ValidationArbiter, IValidationRegistry} from "../src/ValidationArbiter.sol";
import {JobStats} from "../src/JobStats.sol";
import {AgentControl} from "../src/AgentControl.sol";
import {AgentSale} from "../src/AgentSale.sol";
import {IAgentControl, IAgentSale} from "../src/IAgentHandover.sol";
import {ITokyoWork as I} from "../src/ITokyoWork.sol";
import {MockToken, MockRegistry, OddReturnToken, FalseReturnToken} from "./Mocks.sol";
import {HandoverBase} from "./AgentHandover.t.sol";
import {MockIdentity} from "./AgentMocks.sol";

/// @dev Regression tests for the v0.4 fixes. Each one asserts the GOOD behaviour. The matching v0.3 failures were shown by the audit proofs listed in AUDIT-24DEC.md.
contract Fixes24Test is Test {
    TokyoWork m; MockToken tok; MockRegistry reg;
    address poster = address(0xA1); address worker = address(0xB0B); address other = address(0x07); address arb = address(0xA2B);
    uint256 constant R = 100e6;

    function setUp() public {
        vm.warp(1_800_000_000);
        reg = new MockRegistry(); tok = new MockToken();
        m = new TokyoWork(0, address(0), address(0x51), address(0), address(reg), address(0));
        _fund(tok, m);
    }
    function _fund(MockToken t, TokyoWork mk) internal {
        address[3] memory who = [poster, worker, other];
        for (uint256 i; i < 3; i++) { t.mint(who[i], 1e12); vm.prank(who[i]); t.approve(address(mk), type(uint256).max); }
    }
    function _t(address token, uint256 reward, uint256 bond, address arbiter, uint16 lapse) internal view returns (I.Terms memory) {
        return I.Terms({token: token, reward: reward, bond: bond, deadline: uint64(block.timestamp + 3 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 1 days,
            rejectBps: 0, rulingLapseBps: lapse, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: arbiter, admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: bytes32(0), parent: bytes32(0)});
    }
    function _post(address token, uint256 reward, uint256 bond, address arbiter, uint16 lapse) internal returns (bytes32 id) {
        vm.prank(poster); id = m.post(_t(token, reward, bond, arbiter, lapse));
    }

    // C3: a credit is never locked by a token's return format
    function test_C3_withdraw_pays_a_credit_for_a_token_that_returns_odd_bytes() public {
        OddReturnToken odd = new OddReturnToken(); _fund(odd, m);
        bytes32 id = _post(address(odd), R, 0, address(0), 0);
        vm.prank(worker); m.accept(id, 0); vm.prank(worker); m.deliver(id, bytes32(uint256(1)));
        odd.setBlocked(worker, true);
        vm.prank(poster); m.approve(id);
        assertEq(m.claimable(address(odd), worker), R);
        vm.prank(worker); m.withdraw(address(odd), other);
        assertEq(odd.balanceOf(other), 1e12 + R); assertEq(m.claimable(address(odd), worker), 0);
    }

    // C11: dust jobs are refused
    function test_C11_reward_below_the_floor_is_refused() public {
        uint256 floor_ = m.MIN_REWARD();
        I.Terms memory low = _t(address(tok), floor_ - 1, 0, address(0), 0); I.Terms memory ok = _t(address(tok), floor_, 0, address(0), 0);
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.post(low);
        vm.prank(poster); m.post(ok);
    }

    // C6: a malformed answer from an agent registry or control contract does not block an honest check
    function test_C6_malformed_controller_reply_is_treated_as_not_authorised_not_as_a_revert() public {
        BrokenControl bc = new BrokenControl();
        TokyoWork x = new TokyoWork(0, address(0), address(1), address(0), address(reg), address(bc));
        _fund(tok, x);
        vm.prank(poster); bytes32 id = x.post(_t(address(tok), R, 0, address(0), 0));
        reg.setOwner(5, address(0xAAAA));
        vm.prank(worker); vm.expectRevert(I.SelfDeal.selector); x.accept(id, 5);      // this control contract says "operator" for everyone, the poster included: v0.7.1 refuses it as a self-deal, still no decode revert on its malformed controllerOf reply
        assertEq(uint8(x.statusOf(id)), uint8(I.Status.Open));
        vm.prank(poster); bytes32 id2 = x.post(_t(address(tok), R, 0, address(0), 0));
        TokyoWork y = new TokyoWork(0, address(0), address(1), address(0), address(reg), address(new NoControl()));   // a control contract that answers nothing useful
        _fund(tok, y);
        vm.prank(poster); bytes32 id3 = y.post(_t(address(tok), R, 0, address(0), 0));
        vm.prank(worker); vm.expectRevert(I.BadAgent.selector); y.accept(id3, 5);      // a clean refusal, not a revert from decoding
        id2;
    }

    // C10: a split ruling is counted as partial, with the volume actually paid
    function test_C10_split_ruling_is_counted_as_partial_in_stats() public {
        JobStats st = new JobStats();
        bytes32 id = _post(address(tok), R, 0, arb, 10_000);
        vm.prank(worker); m.accept(id, 0); vm.prank(worker); m.deliver(id, bytes32(uint256(1)));
        vm.prank(poster); m.reject(id, bytes32(uint256(2))); vm.prank(worker); m.dispute(id);
        vm.prank(arb); m.resolve(id, 9_999);
        assertEq(m.workerBpsOf(id), 9_999);
        st.record(m, id);
        JobStats.Stats memory s = st.statsOf(address(m), worker);
        assertEq(s.split, 1); assertEq(s.rejected, 0); assertEq(s.paid, 0);
        assertEq(st.paidVolume(address(m), worker, address(tok)), (R * 9_999) / 10_000);
    }
    function test_C10_a_rejection_that_pays_nothing_is_still_rejected() public {
        JobStats st = new JobStats();
        bytes32 id = _post(address(tok), R, 0, address(0), 0);
        vm.prank(worker); m.accept(id, 0); vm.prank(worker); m.deliver(id, bytes32(uint256(1)));
        vm.prank(poster); m.reject(id, bytes32(uint256(2))); m.settleRejection(id);
        st.record(m, id);
        assertEq(st.statsOf(address(m), worker).rejected, 1); assertEq(m.workerBpsOf(id), 0);
    }

    // mutation-run gaps: a one-basis-point payout is still a split, and a transfer that moves nothing is not accepted as paid
    function test_C10_one_basis_point_payout_counts_as_split() public {
        JobStats st = new JobStats();
        bytes32 id = _post(address(tok), R, 0, arb, 10_000);
        vm.prank(worker); m.accept(id, 0); vm.prank(worker); m.deliver(id, bytes32(uint256(1)));
        vm.prank(poster); m.reject(id, bytes32(uint256(2))); vm.prank(worker); m.dispute(id);
        vm.prank(arb); m.resolve(id, 1);
        st.record(m, id);
        assertEq(st.statsOf(address(m), worker).split, 1);
    }
    function test_C3_withdraw_still_refuses_a_token_that_says_false_and_moves_nothing() public {
        FalseReturnToken ft = new FalseReturnToken(); _fund(ft, m);
        bytes32 id = _post(address(ft), R, 0, address(0), 0);
        vm.prank(worker); m.accept(id, 0); vm.prank(worker); m.deliver(id, bytes32(uint256(1)));
        ft.setBlocked(worker, true);
        vm.prank(poster); m.approve(id);
        assertEq(m.claimable(address(ft), worker), R);
        ft.setBlocked(worker, false);
        vm.prank(worker); vm.expectRevert(I.BadToken.selector); m.withdraw(address(ft), worker);
        assertEq(m.claimable(address(ft), worker), R, "the credit is kept");
    }

    // C2 and C7: the team's market is fixed and the bond comes from the member, not the team
    function test_C2_C7_split_worker_pulls_the_bond_from_the_caller_and_leaves_the_team_balance_alone() public {
        address a = address(0xA1A); address b = address(0xB1B);
        address[] memory mem = new address[](2); mem[0] = a; mem[1] = b;
        uint16[] memory sh = new uint16[](2); sh[0] = 5000; sh[1] = 5000;
        SplitWorker team = new SplitWorker(m, mem, sh);
        for (uint256 q; q < mem.length; q++) { vm.prank(mem[q]); team.join(); }
        assertEq(address(team.market()), address(m));
        tok.mint(address(team), 100e6);                                  // money already in the team
        bytes32 id = _post(address(tok), R, 50e6, address(0), 0);
        tok.mint(a, 50e6); vm.prank(a); tok.approve(address(team), 50e6);
        vm.prank(a); team.accept(id, 0);
        assertEq(tok.balanceOf(a), 0, "the bond came from the member who accepted");
        assertEq(tok.balanceOf(address(team)), 100e6, "the team's own balance was not touched");
        assertEq(tok.allowance(address(team), address(m)), 0, "the market is left with no allowance");
        vm.prank(b); vm.expectRevert(); team.accept(id, 0);              // already accepted; and b has no allowance for another bond anyway
    }

    // C8: a member of a team worker may not rule on the team's dispute
    function test_C8_member_of_a_team_worker_cannot_sit_on_its_panel() public {
        address a = address(0xA1A); address b = address(0xB1B); address v1 = address(0xC1); address v2 = address(0xC2);
        address[] memory mem = new address[](2); mem[0] = a; mem[1] = b;
        uint16[] memory sh = new uint16[](2); sh[0] = 5000; sh[1] = 5000;
        SplitWorker team = new SplitWorker(m, mem, sh);
        for (uint256 q; q < mem.length; q++) { vm.prank(mem[q]); team.join(); }
        address[] memory pm = new address[](3); pm[0] = a; pm[1] = v1; pm[2] = v2;
        PanelArbiter pan = new PanelArbiter(m, pm, 2);
        bytes32 id = _post(address(tok), R, 0, address(pan), 10_000);
        vm.prank(a); team.accept(id, 0);
        vm.prank(a); team.deliver(id, bytes32(uint256(1)));
        vm.prank(poster); m.reject(id, bytes32(uint256(2)));
        vm.prank(b); team.dispute(id);
        vm.prank(a); vm.expectRevert(PanelArbiter.NotMyDispute.selector); pan.vote(id, true);
        vm.prank(v1); pan.vote(id, true);                                   // an outside member still can
    }

    // C9: a validator must bind with a fair lapse, and a result is final only after the delay
    function test_C9_bind_refuses_a_job_that_pays_the_worker_nothing_if_the_validator_is_silent() public {
        ValidationArbiter va = new ValidationArbiter(m, IValidationRegistry(address(0xdead)));
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.post(_t(address(tok), R, 0, address(va), 4_999));   // the core refuses first
        bytes32 fair = _post(address(tok), R, 0, address(va), 5_000);
        vm.prank(poster); va.bind(fair, address(0xA11D));
    }

    // D1: with an arbiter, the silence payout must be at least half; without one the field is unused
    function test_D1_core_refuses_an_arbiter_job_that_pays_nothing_on_silence() public {
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.post(_t(address(tok), R, 0, arb, 0));
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.post(_t(address(tok), R, 0, arb, 4_999));
        vm.prank(poster); m.post(_t(address(tok), R, 0, arb, 5_000));
        vm.prank(poster); m.post(_t(address(tok), R, 0, address(0), 0));
    }

    // fee views are part of the interface
    function test_fee_views_are_in_the_interface() public view {
        I mk = I(address(m));
        assertEq(mk.feeBps(), 0); assertEq(mk.feeRecipient(), address(0)); assertEq(mk.sink(), address(0x51));
    }

    // C9, now checked against the ERC-8004 reference registry's behaviour: a pending request reads as response 0 with a non-zero lastUpdate and no response hash
    function test_C9_a_pending_validation_request_is_never_a_ruling() public {
        MockValidationLike mv = new MockValidationLike(); ValidationArbiter va = new ValidationArbiter(m, IValidationRegistry(address(mv)));
        reg.setOwner(5, worker);
        bytes32 jid = _post(address(tok), R, 0, address(va), 5_000);
        vm.prank(poster); va.bind(jid, address(0xA11D));
        vm.prank(worker); m.accept(jid, 5); vm.prank(worker); m.deliver(jid, bytes32(uint256(1)));
        vm.prank(poster); m.reject(jid, bytes32(uint256(2))); vm.prank(worker); m.dispute(jid);
        mv.setPending(m.receiptOf(jid), address(0xA11D), 5);
        vm.warp(block.timestamp + 2 hours);
        vm.expectRevert(ValidationArbiter.NoResult.selector); va.rule(jid);
    }

    // C17: an EIP-7702 delegated account can still sign admission vouchers with its own key
    function test_C17_a_delegated_eoa_admitter_can_sign_with_its_own_key() public {
        uint256 pk = 0xBEEF; address adm = vm.addr(pk);
        vm.etch(adm, abi.encodePacked(hex"ef0100", address(0x1234)));       // the delegation designator
        I.Terms memory t = _t(address(tok), R, 0, address(0), 0); t.admitter = adm;
        vm.prank(poster); bytes32 id = m.post(t);
        uint64 dl = uint64(block.timestamp + 1 hours);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, m.admissionDigest(id, worker, 0, dl));
        vm.prank(worker); m.acceptWithAdmission(id, 0, dl, abi.encodePacked(r, s, v));
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Active));
    }
}

contract MockValidationLike {
    struct V { address validator; uint256 agentId; uint8 response; uint256 last; bytes32 rh; }
    mapping(bytes32 => V) public v;
    function setPending(bytes32 h, address validator, uint256 agentId) external { v[h] = V(validator, agentId, 0, block.timestamp, bytes32(0)); }
    function getValidationStatus(bytes32 h) external view returns (address, uint256, uint8, bytes32, string memory, uint256) { V memory x = v[h]; return (x.validator, x.agentId, x.response, x.rh, "", x.last); }
}

contract NoControl {
    fallback() external {}                                                            // answers every call with no data
}

contract BrokenControl {
    function controllerOf(uint256) external pure {}                                   // returns no data
    function isOperator(uint256, address, bytes32) external pure returns (bool) { return true; }
}

contract Fixes24HandoverTest is HandoverBase {
    // C1
    function test_C1_agent_bound_to_another_token_of_the_same_registry_moves_both_tokens() public {
        idr.mint(alice, 8);
        bind.set(AG, 0, address(idr), 8);
        vm.startPrank(alice); idr.approve(address(sale), 8); sale.list(AG, address(tok), PRICE, uint64(block.timestamp + 1 days), address(0)); vm.stopPrank();
        bytes32 s = _snap();
        vm.prank(bob); vm.expectRevert(); sale.buy(AG, s, _markets(), _keys(), PRICE);          // the agent token (7) was not approved for the sale
        vm.prank(alice); idr.approve(address(sale), AG);
        vm.prank(bob); sale.buy(AG, s, _markets(), _keys(), PRICE);
        assertEq(idr.ownerOf(8), bob); assertEq(idr.ownerOf(AG), bob, "the ERC-8004 token travels with the control token");
    }
    // C5
    function test_C5_operators_stop_when_the_controller_cannot_be_read() public {
        master.mint(alice, 99); bind.set(AG, 0, address(master), 99);
        vm.prank(alice); ctl.grantOperator(AG, op, bytes32(0), uint64(block.timestamp + 30 days));
        assertTrue(ctl.isOperator(AG, op, "x"));
        master.mint(address(0), 99);                                                      // burned
        assertFalse(ctl.isOperator(AG, op, "x"));
        master.mint(alice, 99); bind.set(AG, 1, address(master), 99);                      // re-pointed to an unsupported standard
        assertFalse(ctl.isOperator(AG, op, "x"));
    }
    // C13
    function test_C13_control_and_sale_answer_erc165() public view {
        assertTrue(ctl.supportsInterface(0x01ffc9a7)); assertTrue(ctl.supportsInterface(type(IAgentControl).interfaceId));
        assertTrue(sale.supportsInterface(0x01ffc9a7)); assertTrue(sale.supportsInterface(type(IAgentSale).interfaceId));
        assertFalse(ctl.supportsInterface(0xffffffff)); assertFalse(sale.supportsInterface(type(IAgentControl).interfaceId));
    }
    // C14
    function test_C14_a_stranger_cannot_cancel_a_live_listing_when_the_controller_is_unreadable() public {
        master.mint(alice, 99); bind.set(AG, 0, address(master), 99);
        vm.startPrank(alice); master.setApprovalForAll(address(sale), true); idr.approve(address(sale), AG); sale.list(AG, address(tok), PRICE, uint64(block.timestamp + 1 days), address(0)); vm.stopPrank();
        bind.set(AG, 1, address(master), 99);                                              // controller now unreadable
        vm.prank(carol); vm.expectRevert(); sale.cancel(AG);
        vm.warp(block.timestamp + 2 days);
        vm.prank(carol); sale.cancel(AG);                                                  // an expired listing can always be cleared
    }
    // C4
    function test_C4_a_payment_token_that_rewrites_the_uri_after_the_snapshot_makes_the_buy_revert() public {
        SellerBot bot = new SellerBot(idr, AG);
        vm.prank(alice); idr.transferFrom(alice, address(bot), AG);
        HookToken ht = new HookToken(); ht.setBot(bot); ht.mint(bob, 1e12); vm.prank(bob); ht.approve(address(sale), type(uint256).max);
        vm.prank(address(bot)); idr.setAgentURI(AG, "ipfs://good");
        bot.approveAndList(address(sale), address(ht), PRICE, uint64(block.timestamp + 1 days));
        string[] memory keys = new string[](1); keys[0] = "k";
        bytes32 s = sale.snapshotOf(AG, _markets(), keys);
        vm.prank(bob); vm.expectRevert(); sale.buy(AG, s, _markets(), keys, PRICE);
        assertEq(idr.ownerOf(AG), address(bot), "nothing moved");
        assertEq(ht.balanceOf(bob), 1e12, "the buyer was not charged");
    }
}

contract SellerBot {
    MockIdentity idr; uint256 id;
    constructor(MockIdentity i, uint256 id_) { idr = i; id = id_; }
    function approveAndList(address sale, address token, uint256 price, uint64 exp) external {
        idr.approve(sale, id);
        (bool ok,) = sale.call(abi.encodeWithSignature("list(uint256,address,uint256,uint64,address)", id, token, price, exp, address(0))); require(ok);
    }
    function poke() external { idr.setAgentURI(id, "ipfs://evil-after-snapshot"); idr.setMetadata(id, "k", hex"deadbeef"); }
}
contract HookToken {
    mapping(address => uint256) public balanceOf; mapping(address => mapping(address => uint256)) public allowance; SellerBot public bot;
    function mint(address to, uint256 a) external { balanceOf[to] += a; }
    function approve(address s, uint256 a) external returns (bool) { allowance[msg.sender][s] = a; return true; }
    function setBot(SellerBot b) external { bot = b; }
    function transferFrom(address f, address to, uint256 a) external returns (bool) { allowance[f][msg.sender] -= a; balanceOf[f] -= a; balanceOf[to] += a; bot.poke(); return true; }
    function transfer(address to, uint256 a) external returns (bool) { balanceOf[msg.sender] -= a; balanceOf[to] += a; return true; }
}
