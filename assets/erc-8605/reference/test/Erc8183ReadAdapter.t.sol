// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {Erc8183ReadAdapter as A} from "../src/Erc8183ReadAdapter.sol";
import {ITokyoWork as I} from "../src/ITokyoWork.sol";
import {MockToken} from "./Mocks.sol";

contract Erc8183ReadAdapterTest is Test {
    TokyoWork m; MockToken tok; A a;
    address poster = address(0xA1); address w = address(0xB0B); address arb = address(0xA2B);
    uint256 constant R = 100e6;

    function setUp() public {
        vm.warp(1_800_000_000);
        m = new TokyoWork(0, address(0), address(0x51), address(0), address(0), address(0));
        tok = new MockToken(); a = new A(m);
        tok.mint(poster, 1e12); vm.prank(poster); tok.approve(address(m), type(uint256).max);
        tok.mint(w, 1e12); vm.prank(w); tok.approve(address(m), type(uint256).max);
    }
    function _post(address reservedFor, address arbiter) internal returns (bytes32 id) {
        I.Terms memory t = I.Terms({token: address(tok), reward: R, bond: 0, deadline: uint64(block.timestamp + 3 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 1 days,
            rejectBps: 0, rulingLapseBps: arbiter == address(0) ? 0 : 5000, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: arbiter, admitter: address(0), reservedFor: reservedFor, reservedUntil: reservedFor == address(0) ? 0 : uint64(block.timestamp + 1 days), contentHash: keccak256("spec"), parent: bytes32(0)});
        vm.prank(poster); id = m.post(t);
    }

    function test_open_job_maps_fields_and_uses_the_index_as_job_id() public {
        _post(address(0), address(0)); _post(w, address(0));
        A.Job memory j0 = a.getJob(0); A.Job memory j1 = a.getJob(1);
        assertEq(j0.id, 0); assertEq(j1.id, 1);
        assertEq(j0.client, poster); assertEq(j0.evaluator, poster); assertEq(j0.provider, address(0));
        assertEq(j1.provider, w, "a reserved worker is the provider while the job is Open");
        assertEq(j0.budget, R); assertEq(j0.expiredAt, block.timestamp + 3 days + 1); assertEq(uint8(j0.status), uint8(A.JobStatus.Open));
        assertEq(bytes(j0.description).length, 66);
        assertEq(j0.description, vm.toString(keccak256("spec")));
        assertEq(j0.hook, address(0));
    }

    function test_every_status_maps_as_documented() public {
        bytes32 id = _post(address(0), arb);
        vm.prank(w); m.accept(id, 0);                                   assertEq(uint8(a.getJob(0).status), uint8(A.JobStatus.Funded));
        vm.prank(w); m.deliver(id, keccak256("d"));                     assertEq(uint8(a.getJob(0).status), uint8(A.JobStatus.Submitted));
        vm.prank(poster); m.reject(id, keccak256("why"));               assertEq(uint8(a.getJob(0).status), uint8(A.JobStatus.Submitted));
        vm.prank(w); m.dispute(id);                                     assertEq(uint8(a.getJob(0).status), uint8(A.JobStatus.Submitted));
        vm.prank(arb); m.resolve(id, 10_000);                           assertEq(uint8(a.getJob(0).status), uint8(A.JobStatus.Completed));
        assertEq(a.getJob(0).provider, w);

        bytes32 c = _post(address(0), address(0)); vm.prank(poster); m.cancel(c);
        assertEq(uint8(a.getJob(1).status), uint8(A.JobStatus.Rejected));

        bytes32 r = _post(address(0), address(0)); vm.prank(w); m.accept(r, 0); vm.warp(block.timestamp + 4 days); m.expire(r);
        assertEq(uint8(a.getJob(2).status), uint8(A.JobStatus.Expired));

        bytes32 s = _post(address(0), address(0)); vm.prank(w); m.accept(s, 0); vm.prank(w); m.deliver(s, keccak256("d2"));
        vm.prank(poster); m.reject(s, keccak256("no")); m.settleRejection(s);
        assertEq(uint8(a.getJob(3).status), uint8(A.JobStatus.Rejected));
    }

    function test_unknown_index_reverts() public {
        vm.expectRevert(A.InvalidJob.selector); a.getJob(0);
        _post(address(0), address(0));
        vm.expectRevert(A.InvalidJob.selector); a.getJob(1);
    }
}
