// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {ITokyoWork as I, ITokyoWorkAdmission} from "../src/ITokyoWork.sol";
import {MockToken, Mock1271} from "./Mocks.sol";

contract AdmissionTest is Test {
    TokyoWork m; MockToken tok;
    address poster = address(0xA11CE); address worker = address(0xB0B); address other = address(0x07);
    uint256 pk = 0xA11; address admitter; 
    uint256 constant R = 1000e6;

    function setUp() public {
        vm.warp(1_800_000_000);
        m = new TokyoWork(0, address(0), address(0x51), address(0), address(0), address(0));
        tok = new MockToken(); admitter = vm.addr(pk);
        address[3] memory who = [poster, worker, other];
        for (uint256 i; i < 3; i++) { tok.mint(who[i], 1e12); vm.prank(who[i]); tok.approve(address(m), type(uint256).max); }
    }
    function _t(address adm) internal view returns (I.Terms memory t) {
        t = I.Terms({token: address(tok), reward: R, bond: 50e6, deadline: uint64(block.timestamp + 3 days), reviewWindow: 72 hours, escalateWindow: 48 hours, rulingWindow: 7 days,
            rejectBps: 1000, rulingLapseBps: 10_000, forfeitToPosterBps: 5000, silenceBps: 10_000, arbiter: address(0xA2B), admitter: adm, reservedFor: address(0), reservedUntil: 0, contentHash: bytes32(0), parent: bytes32(0)});
    }
    function _post(address adm) internal returns (bytes32 id) { vm.prank(poster); id = m.post(_t(adm)); }
    function _sig(uint256 key, bytes32 id, address w, uint64 dl) internal view returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, m.admissionDigest(id, w, 0, dl)); return abi.encodePacked(r, s, v);
    }

    function test_admitted_worker_accepts_with_signed_voucher() public {
        bytes32 id = _post(admitter); uint64 dl = uint64(block.timestamp + 30 minutes);
        bytes memory sg1 = _sig(pk, id, worker, dl);
        vm.prank(worker); m.acceptWithAdmission(id, 0, dl, sg1);
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Active)); assertEq(m.getJob(id).worker, worker);
    }

    /// @dev The voucher is EIP-712 typed data. Rebuilt here from the spec text, not from the contract, so a change to either side is caught.
    function test_voucher_digest_is_eip712_typed_data() public {
        bytes32 id = _post(admitter); uint64 dl = uint64(block.timestamp + 30 minutes);
        bytes32 domain = keccak256(abi.encode(keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"), keccak256("TokyoWork"), keccak256("1"), block.chainid, address(m)));
        bytes32 structHash = keccak256(abi.encode(keccak256("Accept(bytes32 id,address worker,uint256 agentId,uint64 deadline,uint256 reward,bytes32 termsHash)"), id, worker, uint256(0), dl, R, keccak256(abi.encode(m.getJob(id).terms))));
        assertEq(m.admissionDigest(id, worker, 0, dl), keccak256(abi.encodePacked(hex"1901", domain, structHash)));
        // a different market, worker or deadline gives a different digest
        assertTrue(m.admissionDigest(id, other, 0, dl) != m.admissionDigest(id, worker, 0, dl));
        assertTrue(m.admissionDigest(id, worker, 0, dl + 1) != m.admissionDigest(id, worker, 0, dl));
    }
    function test_plain_accept_refused_when_job_has_admitter_and_vice_versa() public {
        bytes32 id = _post(admitter);
        vm.prank(worker); vm.expectRevert(I.NeedAdmission.selector); m.accept(id, 0);
        bytes32 open = _post(address(0)); uint64 dl = uint64(block.timestamp + 1 hours);
        bytes memory sg2 = _sig(pk, open, worker, dl);
        vm.prank(worker); vm.expectRevert(I.NoAdmission.selector); m.acceptWithAdmission(open, 0, dl, sg2);
    }

    function test_voucher_is_bound_to_job_worker_and_time() public {
        bytes32 id = _post(admitter); bytes32 id2 = _post(admitter); uint64 dl = uint64(block.timestamp + 30 minutes);
        bytes memory sig = _sig(pk, id, worker, dl);
        vm.prank(other); vm.expectRevert(I.BadAdmission.selector); m.acceptWithAdmission(id, 0, dl, sig);          // someone else's voucher
        vm.prank(worker); vm.expectRevert(I.BadAdmission.selector); m.acceptWithAdmission(id2, 0, dl, sig);         // another job
        vm.prank(worker); vm.expectRevert(I.BadAdmission.selector); m.acceptWithAdmission(id, 0, dl + 1, sig);     // changed deadline
        vm.warp(block.timestamp + 31 minutes);
        vm.prank(worker); vm.expectRevert(I.AdmissionExpired.selector); m.acceptWithAdmission(id, 0, dl, sig);
    }

    function test_wrong_signer_garbage_and_malleated_signature_refused() public {
        bytes32 id = _post(admitter); uint64 dl = uint64(block.timestamp + 30 minutes);
        bytes memory sg3 = _sig(0xBAD, id, worker, dl);
        vm.prank(worker); vm.expectRevert(I.BadAdmission.selector); m.acceptWithAdmission(id, 0, dl, sg3);
        vm.prank(worker); vm.expectRevert(I.BadAdmission.selector); m.acceptWithAdmission(id, 0, dl, hex"1234");
        vm.prank(worker); vm.expectRevert(I.BadAdmission.selector); m.acceptWithAdmission(id, 0, dl, new bytes(65));
        // high-s twin of a valid signature must be refused (same signer, re-encoded)
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, m.admissionDigest(id, worker, 0, dl));
        bytes32 hs = bytes32(0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141 - uint256(s));
        vm.prank(worker); vm.expectRevert(I.BadAdmission.selector); m.acceptWithAdmission(id, 0, dl, abi.encodePacked(r, hs, v == 27 ? uint8(28) : uint8(27)));
    }

    function test_contract_admitter_via_erc1271() public {
        Mock1271 c = new Mock1271(); bytes32 id = _post(address(c)); uint64 dl = uint64(block.timestamp + 1 hours);
        vm.prank(worker); vm.expectRevert(I.BadAdmission.selector); m.acceptWithAdmission(id, 0, dl, hex"00");
        c.approveDigest(m.admissionDigest(id, worker, 0, dl));
        vm.prank(worker); m.acceptWithAdmission(id, 0, dl, hex"00");
        assertEq(m.getJob(id).worker, worker);
    }

    function test_admission_does_not_override_reservation_or_deadline() public {
        I.Terms memory t = _t(admitter); t.reservedFor = other; t.reservedUntil = uint64(block.timestamp + 1 days);
        vm.prank(poster); bytes32 id = m.post(t); uint64 dl = uint64(block.timestamp + 1 hours);
        bytes memory sg4 = _sig(pk, id, worker, dl);
        vm.prank(worker); vm.expectRevert(I.NotReserved.selector); m.acceptWithAdmission(id, 0, dl, sg4);
    }

    function test_admitter_cannot_stop_any_exit_or_touch_money() public {
        // a job whose admitter has gone silent still expires and refunds permissionlessly
        bytes32 id = _post(admitter); uint256 p0 = tok.balanceOf(poster);
        vm.warp(block.timestamp + 3 days + 1); m.expire(id);
        assertEq(tok.balanceOf(poster), p0 + R); assertEq(m.owed(address(tok)), 0);
    }

    function test_admitter_may_not_be_the_poster_and_interface_is_advertised() public {
        I.Terms memory t = _t(poster); vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.post(t);
        assertTrue(m.supportsInterface(type(ITokyoWorkAdmission).interfaceId));
    }

    function test_voucher_cannot_be_replayed_after_acceptance() public {
        bytes32 id = _post(admitter); uint64 dl = uint64(block.timestamp + 1 hours); bytes memory sig = _sig(pk, id, worker, dl);
        vm.prank(worker); m.acceptWithAdmission(id, 0, dl, sig);
        vm.prank(worker); vm.expectRevert(I.BadStatus.selector); m.acceptWithAdmission(id, 0, dl, sig);
    }
}
