// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {ITokyoWork as I} from "../src/ITokyoWork.sol";
import {MockToken, MockRegistry, MockTender} from "./Mocks.sol";

/// @dev v0.6: the sub-job budget (the part of a job's reward a worker may spend on helpers) is released
/// when money that was set aside for a helper comes back unspent. Reported on the forum thread by an outside reviewer.
contract Fixes26Test is Test {
    TokyoWork m; MockToken tok; MockRegistry reg;
    address poster = address(0xA1); address worker = address(0xB0B); address helper = address(0x5B);
    uint256 constant R = 1000e6;          // the main job's reward: the worker may spend up to 900e6 on helpers
    uint256 constant CAP = 900e6;
    bytes32 constant H = keccak256("work");

    function setUp() public {
        vm.warp(1_800_000_000);
        reg = new MockRegistry(); tok = new MockToken();
        m = new TokyoWork(0, address(0), address(0x51), address(0), address(reg), address(0));
        address[3] memory who = [poster, worker, helper];
        for (uint256 i; i < 3; i++) { tok.mint(who[i], 1e12); vm.prank(who[i]); tok.approve(address(m), type(uint256).max); }
    }
    function _t(uint256 reward, uint64 daysOut) internal view returns (I.Terms memory) {
        return I.Terms({token: address(tok), reward: reward, bond: 0, deadline: uint64(block.timestamp + uint256(daysOut) * 1 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 1 days,
            rejectBps: 0, rulingLapseBps: 0, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: address(0), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: keccak256("c"), parent: bytes32(0)});
    }
    function _mainJob() internal returns (bytes32 id) {
        vm.prank(poster); id = m.post(_t(R, 3));
        vm.prank(worker); m.accept(id, 0);
    }
    function _helperJob(bytes32 main_, uint256 reward) internal returns (bytes32 id) {
        I.Terms memory c = _t(reward, 2); c.reviewWindow = 1 hours; c.escalateWindow = 1 hours; c.rulingWindow = 1 hours;
        vm.prank(worker); id = m.postSub(main_, c);
    }

    function test_cancelled_helper_job_gives_its_budget_back() public {
        bytes32 main_ = _mainJob();
        bytes32 h1 = _helperJob(main_, 400e6);
        assertEq(m.subSpent(main_), 400e6);
        vm.prank(worker); m.cancel(h1);
        assertEq(m.subSpent(main_), 0, "budget not released on cancel");
        _helperJob(main_, CAP);                       // the whole budget is available again
        assertEq(m.subSpent(main_), CAP);
    }

    function test_unfilled_helper_job_that_expires_gives_its_budget_back() public {
        bytes32 main_ = _mainJob();
        bytes32 h1 = _helperJob(main_, 400e6);
        vm.warp(block.timestamp + 2 days + 1);
        m.expire(h1);                                 // anyone may call
        assertEq(m.subSpent(main_), 0, "budget not released on expiry");
    }

    function test_helper_job_taken_then_expired_gives_its_budget_back() public {
        bytes32 main_ = _mainJob();
        bytes32 h1 = _helperJob(main_, 400e6);
        vm.prank(helper); m.accept(h1, 0);
        vm.warp(block.timestamp + 2 days + 1);
        m.expire(h1);                                 // the reward goes back to the worker, so the budget is free again
        assertEq(m.subSpent(main_), 0, "budget not released on expiry after accept");
    }

    function test_helper_job_that_is_paid_keeps_its_budget_spent() public {
        bytes32 main_ = _mainJob();
        bytes32 h1 = _helperJob(main_, 400e6);
        vm.prank(helper); m.accept(h1, 0);
        vm.prank(helper); m.deliver(h1, H);
        vm.prank(worker); m.approve(h1);
        assertEq(m.subSpent(main_), 400e6, "a paid helper job must stay counted");
    }

    function test_lowering_a_helper_price_by_tender_frees_the_difference() public {
        bytes32 main_ = _mainJob();
        bytes32 h1 = _helperJob(main_, 400e6);
        MockTender td = new MockTender();
        td.set(worker, MockTender.Phase.Awarded, keccak256(abi.encode(block.chainid, address(m), h1)), helper, 300e6);
        vm.prank(worker); m.reserveFromTender(h1, address(td), bytes32(uint256(1)));   // 100e6 is paid back to the worker
        assertEq(m.subSpent(main_), 300e6, "surplus returned by the tender must free budget");
        vm.prank(worker); m.cancel(h1);                                                  // cancelling now frees the reduced reward, not the original
        assertEq(m.subSpent(main_), 0);
    }

    /// @dev budget equals the rewards still committed to helper jobs, whatever order they end in
    function testFuzz_budget_equals_committed_rewards(uint8 a, uint8 b, uint8 c, bool cancelFirst) public {
        uint256 ra = (uint256(a) % 200 + 50) * 1e6; uint256 rb = (uint256(b) % 200 + 50) * 1e6; uint256 rc = (uint256(c) % 200 + 50) * 1e6;   // 50..249e6 each, 3 fit under 900e6
        bytes32 main_ = _mainJob();
        bytes32 ha = _helperJob(main_, ra); bytes32 hb = _helperJob(main_, rb); bytes32 hc = _helperJob(main_, rc);
        assertEq(m.subSpent(main_), ra + rb + rc);
        if (cancelFirst) { vm.prank(worker); m.cancel(ha); assertEq(m.subSpent(main_), rb + rc); }
        vm.warp(block.timestamp + 2 days + 1);
        m.expire(hb);
        assertEq(m.subSpent(main_), cancelFirst ? rc : ra + rc);
        m.expire(hc);
        assertEq(m.subSpent(main_), cancelFirst ? 0 : ra);
        assertLe(m.subSpent(main_), CAP);
    }
}
