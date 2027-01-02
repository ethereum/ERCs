// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;
import {Test} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {ITokyoWork as I} from "../src/ITokyoWork.sol";
import {MockToken} from "./Mocks.sol";
import {SilenceBpsTest} from "./Fixes32.t.sol";

/// Our own reproduction of round-2 claims, written from the claim text, run on tag v0.7. Not the agents' code.
contract R2Silence is SilenceBpsTest {
    function test_R2_silence_rounding_under_half() public {
        I.Terms memory t = _terms(5000); t.reward = 1001; t.bond = 0;
        vm.prank(poster); bytes32 id = m.post(t);
        vm.prank(worker); m.accept(id, 5);
        vm.prank(worker); m.deliver(id, keccak256("w"));
        uint256 w0 = tok.balanceOf(worker);
        vm.warp(block.timestamp + 72 hours); vm.prank(worker); m.claimAfterSilence(id);
        assertEq(tok.balanceOf(worker) - w0, 501, "R2-5: the silence share rounds UP: 501 of 1001, never under half");
    }
    function test_R2_stranger_claim_beats_late_approve() public {
        bytes32 id = _delivered(5000);
        uint256 w0 = tok.balanceOf(worker);
        vm.warp(block.timestamp + 72 hours);
        vm.prank(address(0xBAD)); vm.expectRevert(I.TooEarly.selector); m.claimAfterSilence(id);   // R2-4: a stranger must wait one more review window
        (uint64 at,) = m.nextTimeout(id); assertEq(uint256(at), vm.getBlockTimestamp(), "nextTimeout reports the time from which the worker may claim");
        vm.prank(poster); m.approve(id);
        assertEq(tok.balanceOf(worker) - w0, 1100e6, "the poster's approve still pays in full");
        // and the job cannot get stuck: with nobody acting, a stranger can claim after the grace
        bytes32 id2 = _delivered(5000);
        vm.warp(block.timestamp + 72 hours * 2 + 1);
        vm.prank(address(0xBAD)); m.claimAfterSilence(id2);
        assertEq(uint8(m.statusOf(id2)), uint8(I.Status.Rejected));
    }
    function test_R2_approve_valid_after_window() public {
        bytes32 id = _delivered(5000);
        uint256 w0 = tok.balanceOf(worker);
        vm.warp(block.timestamp + 72 hours + 1 days);
        vm.prank(poster); m.approve(id);
        assertEq(tok.balanceOf(worker) - w0, 1100e6, "full 1000 reward + 100 bond back: approve is still valid after the window");
    }
}

interface IHook { function tokensReceived() external; }
contract HookToken {
    mapping(address => uint256) public balanceOf; mapping(address => mapping(address => uint256)) public allowance;
    function mint(address to, uint256 a) external { balanceOf[to] += a; }
    function approve(address s, uint256 a) external returns (bool) { allowance[msg.sender][s] = a; return true; }
    function transfer(address to, uint256 a) external returns (bool) { balanceOf[msg.sender] -= a; balanceOf[to] += a; if (to.code.length > 0) { try IHook(to).tokensReceived() {} catch {} } return true; }
    function transferFrom(address f, address to, uint256 a) external returns (bool) { allowance[f][msg.sender] -= a; balanceOf[f] -= a; balanceOf[to] += a; return true; }
}
contract HookWorker is IHook {
    HookToken t; TokyoWork m; bool public on;
    constructor(HookToken t_, TokyoWork m_) { t = t_; m = m_; }
    function set(bool v) external { on = v; }
    function tokensReceived() external override { if (on && msg.sender == address(t)) t.transfer(address(m), 1); }
    function doAccept(bytes32 id) external { m.accept(id, 0); }
    function doDeliver(bytes32 id) external { m.deliver(id, keccak256("w")); }
    function doWithdraw(address to) external { m.withdraw(address(t), to); }
}
contract R2SendDoublePay is Test {
    function _terms(address token, bytes32 c) internal view returns (I.Terms memory t) {
        t = I.Terms({token: token, reward: 1000, bond: 0, deadline: uint64(block.timestamp + 30 days), reviewWindow: 72 hours, escalateWindow: 48 hours, rulingWindow: 7 days, rejectBps: 1000, rulingLapseBps: 10_000, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: address(0), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: c, parent: bytes32(0)});
    }
    function test_R2_hook_sendback_pays_twice_from_another_jobs_escrow() public {
        vm.warp(1_800_000_000);
        TokyoWork m = new TokyoWork(0, address(0), address(0x51), address(0), address(0), address(0));
        HookToken h = new HookToken();
        HookWorker w = new HookWorker(h, m);
        address pA = address(0xA1); address pB = address(0xB1); address honest = address(0xC0FFEE);
        h.mint(pA, 10_000); h.mint(pB, 10_000);
        vm.prank(pA); h.approve(address(m), type(uint256).max); vm.prank(pB); h.approve(address(m), type(uint256).max);
        vm.prank(pA); bytes32 a = m.post(_terms(address(h), keccak256("t1")));
        vm.prank(pB); bytes32 b = m.post(_terms(address(h), keccak256("t2")));
        w.doAccept(a); w.doDeliver(a);
        vm.prank(honest); m.accept(b, 0); vm.prank(honest); m.deliver(b, keccak256("w"));
        w.set(true);
        vm.prank(pA); m.approve(a);
        assertEq(h.balanceOf(address(w)), 999, "worker paid 1000, sent 1 back");
        assertEq(m.claimable(address(h), address(w)), 1, "R2-1: only the 1 unit that did not stay is credited");
        w.set(false);
        w.doWithdraw(address(7));
        assertEq(h.balanceOf(address(7)) + h.balanceOf(address(w)), 1000, "the worker got exactly 1000 in total, not twice");
        vm.prank(pB); m.approve(b);
        assertEq(h.balanceOf(honest), 1000, "job B's worker is paid in full from job B's own escrow");
        assertEq(h.balanceOf(address(m)), m.owed(address(h)), "the market is exactly solvent");
    }
}

contract R2SinkIsMarket is Test {
    function test_R2_sink_or_fee_recipient_equal_to_the_market_is_refused() public {
        // R2-3: the market's own address is predictable (CREATE), so a deployer could name it as sink or fee recipient and lock that money forever
        address p = vm.computeCreateAddress(address(this), vm.getNonce(address(this)));
        vm.expectRevert(I.BadConfig.selector);
        new TokyoWork(0, address(0), p, address(0), address(0), address(0));
        address p2 = vm.computeCreateAddress(address(this), vm.getNonce(address(this)));
        vm.expectRevert(I.BadConfig.selector);
        new TokyoWork(100, p2, address(0x51), address(0), address(0), address(0));
        new TokyoWork(100, address(0x52), address(0x51), address(0), address(0), address(0));   // an ordinary configuration still deploys
    }
}

import {JuryArbiterTest} from "./JuryArbiter.t.sol";
import {JuryArbiter} from "../src/JuryArbiter.sol";
contract R2JuryLowGas is JuryArbiterTest {
    // 29071 (Tessera Desk #1): anyone can kill a weak draw by pinning with little gas
    function test_R2_low_gas_pin_kills_the_draw_normal_gas_seats_it() public {
        _open(); jury.startDraw(id); vm.warp(block.timestamp + 1 hours); jury.startWeakDraw(id);
        uint256 snap = vm.snapshotState();
        vm.roll(block.number + 6); jury.pinWeakDraw(id);
        (uint8 phOk,,,,,,) = jury.roundOf(id, 1);
        assertEq(phOk, 2, "normal gas seats the panel");
        vm.revertToState(snap);
        vm.roll(block.number + 6); vm.prank(address(0xBAD)); vm.expectRevert(JuryArbiter.LowGas.selector); jury.pinWeakDraw{gas: 400_000}(id);   // R2-6: too little gas reverts, it no longer throws the word away
        (uint8 phLow,,,,,,) = jury.roundOf(id, 1);
        assertEq(phLow, 1, "the weak draw is still waiting for an honest pin");
        vm.roll(block.number); jury.pinWeakDraw(id);
        (phLow,,,,,,) = jury.roundOf(id, 1);
        assertEq(phLow, 2, "and an honest pin then seats the panel");
        phLow = 0;
        assertEq(phLow, 0, "unchanged");
    }
}
