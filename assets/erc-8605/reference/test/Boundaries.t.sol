// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {JobStats} from "../src/JobStats.sol";
import {ITokyoWork as I} from "../src/ITokyoWork.sol";
import {MockToken} from "./Mocks.sol";
import {HandoverBase} from "./AgentHandover.t.sol";

/// @dev Written after a mutation run on v0.3 showed these edges were not pinned by any test.
contract BoundariesTest is Test {
    TokyoWork m; MockToken tok; JobStats st;
    address poster = address(0xA1); address w = address(0xB0B);

    function setUp() public {
        vm.warp(1_800_000_000);
        m = new TokyoWork(0, address(0), address(0x51), address(0), address(0), address(0));
        tok = new MockToken(); st = new JobStats();
        tok.mint(poster, 1e12); tok.mint(w, 1e12);
        vm.prank(poster); tok.approve(address(m), type(uint256).max);
        vm.prank(w); tok.approve(address(m), type(uint256).max);
    }
    function _post(uint256 bond) internal returns (bytes32 id) {
        I.Terms memory t = I.Terms({token: address(tok), reward: 100e6, bond: bond, deadline: uint64(block.timestamp + 3 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 1 days,
            rejectBps: 0, rulingLapseBps: 0, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: address(0), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: bytes32(0), parent: bytes32(0)});
        vm.prank(poster); id = m.post(t);
    }

    function test_silence_claim_opens_exactly_at_the_end_of_the_review_window() public {
        bytes32 id = _post(0);
        vm.prank(w); m.accept(id, 0);
        vm.prank(w); m.deliver(id, keccak256("d"));
        uint256 t0 = block.timestamp;
        vm.warp(t0 + 1 days - 1);
        vm.expectRevert(I.TooEarly.selector); m.claimAfterSilence(id);
        vm.warp(t0 + 1 days);
        m.claimAfterSilence(id);
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Paid));
    }

    function test_a_one_unit_bond_is_taken_and_returned() public {
        bytes32 id = _post(1);
        uint256 before_ = tok.balanceOf(w);
        vm.prank(w); m.accept(id, 0);
        assertEq(before_ - tok.balanceOf(w), 1, "the bond must be pulled even when it is 1");
        vm.prank(w); m.deliver(id, keccak256("d"));
        vm.prank(poster); m.approve(id);
        assertEq(tok.balanceOf(w), before_ + 100e6, "bond back plus reward");
    }

    function test_a_job_that_expired_unaccepted_has_no_worker_and_cannot_be_recorded() public {
        bytes32 id = _post(0);
        vm.warp(block.timestamp + 4 days); m.expire(id);
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Refunded));
        vm.expectRevert(JobStats.NoWorker.selector); st.record(m, id);
    }
}

contract SnapshotCoverageTest is HandoverBase {
    function test_snapshot_covers_the_price_of_the_listing() public {
        _list(); bytes32 a = _snap();
        vm.startPrank(alice); sale.cancel(AG);
        sale.list(AG, address(tok), PRICE + 1, uint64(block.timestamp + 1 days), address(0)); vm.stopPrank();
        assertTrue(_snap() != a, "a different price must give a different snapshot");
    }
    function test_snapshot_covers_which_markets_were_checked() public {
        TokyoWork other = new TokyoWork(0, address(0), address(0x51), address(0), address(idr), address(0));
        address[] memory one = new address[](1); one[0] = address(work);
        address[] memory two = new address[](1); two[0] = address(other);
        assertTrue(sale.snapshotOf(AG, one, _keys()) != sale.snapshotOf(AG, two, _keys()), "same counts, different markets, must differ");
    }
}
