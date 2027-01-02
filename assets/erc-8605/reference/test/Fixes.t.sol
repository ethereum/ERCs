// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {PanelArbiter} from "../src/PanelArbiter.sol";
import {ITokyoWork as I} from "../src/ITokyoWork.sol";
import {MockToken, MockTender, MockRegistry} from "./Mocks.sol";

/// @dev Regression tests for findings from the 24 Dec local red team. Each failed on the code before the fix.
contract EmptyAdmitter { fallback() external {} }

contract FixesTest is Test {
    TokyoWork m; MockToken tok; MockRegistry reg;
    address poster = address(0xA11CE); address worker = address(0xB0B); address arb = address(0xA2B); address p1 = address(0x91); address p2 = address(0x92);
    uint256 constant R = 1000e6;

    function setUp() public {
        vm.warp(1_800_000_000);
        reg = new MockRegistry();
        m = new TokyoWork(0, address(0), address(0x51), address(reg), address(reg), address(0));
        tok = new MockToken();
        address[5] memory who = [poster, worker, arb, p1, p2];
        for (uint256 i; i < 5; i++) { tok.mint(who[i], 1e12); vm.prank(who[i]); tok.approve(address(m), type(uint256).max); }
    }
    function _t(address arbiter) internal view returns (I.Terms memory t) {
        t = I.Terms({token: address(tok), reward: R, bond: 50e6, deadline: uint64(block.timestamp + 3 days), reviewWindow: 72 hours, escalateWindow: 48 hours, rulingWindow: 7 days,
            rejectBps: 1000, rulingLapseBps: 10_000, forfeitToPosterBps: 5000, silenceBps: 10_000, arbiter: arbiter, admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: keccak256("c"), parent: bytes32(0)});
    }
    function _post(address arbiter) internal returns (bytes32 id) { vm.prank(poster); id = m.post(_t(arbiter)); }

    // F1: the arbiter cannot be the worker
    function test_arbiter_cannot_accept_its_own_job() public {
        bytes32 id = _post(arb);
        vm.prank(arb); vm.expectRevert(I.SelfDeal.selector); m.accept(id, 0);
    }
    function test_arbiter_cannot_be_reserved_worker() public {
        I.Terms memory t = _t(arb); t.reservedFor = arb; t.reservedUntil = uint64(block.timestamp + 1 days);
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.post(t);
        bytes32 id = _post(arb);
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.reserve(id, arb, uint64(block.timestamp + 1 days));
    }
    // F2: a panel member cannot take a job the panel rules on
    function test_panel_member_cannot_accept_the_job() public {
        address[] memory mem = new address[](2); mem[0] = p1; mem[1] = p2;
        PanelArbiter pan = new PanelArbiter(m, mem, 2);
        bytes32 id = _post(address(pan));
        vm.prank(p1); vm.expectRevert(I.SelfDeal.selector); m.accept(id, 0);
        vm.prank(worker); m.accept(id, 0);   // an outsider still can
    }
    // F3: a reservation is made once
    function test_reserve_only_once_and_not_after_a_reserved_post() public {
        bytes32 id = _post(arb);
        vm.startPrank(poster); m.reserve(id, worker, uint64(block.timestamp + 1 days));
        vm.expectRevert(I.AlreadyReserved.selector); m.reserve(id, address(0x77), uint64(block.timestamp + 1 days));
        vm.stopPrank();
        MockTender td = new MockTender(); bytes32 id2 = _post(arb);
        td.set(poster, MockTender.Phase.Awarded, keccak256(abi.encode(block.chainid, address(m), id2)), worker, 800e6);
        vm.startPrank(poster); m.reserveFromTender(id2, address(td), 0);
        vm.expectRevert(I.AlreadyReserved.selector); m.reserveFromTender(id2, address(td), 0);
        vm.stopPrank();
    }
    // spec: a forged parent
    function test_post_refuses_a_parent_link() public {
        I.Terms memory t = _t(arb); t.parent = bytes32(uint256(1));
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.post(t);
    }
    // spec: an ERC-1271 admitter that returns nothing fails closed with BadAdmission
    function test_1271_admitter_with_empty_return_fails_closed() public {
        EmptyAdmitter e = new EmptyAdmitter(); I.Terms memory t = _t(arb); t.admitter = address(e);
        vm.prank(poster); bytes32 id = m.post(t);
        vm.prank(worker); vm.expectRevert(I.BadAdmission.selector); m.acceptWithAdmission(id, 0, uint64(block.timestamp + 1 hours), hex"00");
    }
    // funds_1: the poster cannot cut the reward under a worker who set a minimum
    function test_acceptAt_protects_worker_from_a_reward_cut() public {
        bytes32 id = _post(arb); MockTender td = new MockTender();
        td.set(poster, MockTender.Phase.Awarded, keccak256(abi.encode(block.chainid, address(m), id)), worker, 1000);
        vm.prank(poster); m.reserveFromTender(id, address(td), 0);     // the poster's own fake tender names the worker at price 1
        vm.prank(worker); vm.expectRevert(I.RewardBelowMinimum.selector); m.acceptAt(id, 0, R);
        vm.prank(worker); m.acceptAt(id, 0, 1000);                        // with a low minimum the worker agrees to the new price
    }
    function test_admission_voucher_binds_the_reward() public {
        uint256 pk = 0xA11; I.Terms memory t = _t(arb); t.admitter = vm.addr(pk);
        vm.prank(poster); bytes32 id = m.post(t); uint64 dl = uint64(block.timestamp + 1 hours);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, m.admissionDigest(id, worker, 0, dl));   // signed at reward R
        MockTender td = new MockTender();
        td.set(poster, MockTender.Phase.Awarded, keccak256(abi.encode(block.chainid, address(m), id)), worker, 1000);
        vm.prank(poster); m.reserveFromTender(id, address(td), 0);
        vm.prank(worker); vm.expectRevert(I.BadAdmission.selector); m.acceptWithAdmission(id, 0, dl, abi.encodePacked(r, s, v));
    }
    // reputation: a caller cannot starve the registry write
    function test_low_gas_cannot_suppress_the_reputation_write() public {
        bytes32 id = _post(arb); reg.setOwner(7, worker);
        vm.prank(worker); m.accept(id, 7);
        vm.warp(block.timestamp + 3 days + 1);
        uint256 before = reg.n();
        (bool ok,) = address(m).call{gas: 120_000}(abi.encodeWithSelector(m.expire.selector, id));   // far too little for the 150k registry call
        assertFalse(ok, "must revert, not settle without feedback");
        assertEq(reg.n(), before);
        m.expire(id);                                                                                    // with normal gas the write happens
        assertEq(reg.n(), before + 1);
    }
}
