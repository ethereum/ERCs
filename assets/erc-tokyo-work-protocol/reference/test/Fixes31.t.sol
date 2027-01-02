// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {ITokyoWork as I} from "../src/ITokyoWork.sol";
import {ValidationArbiter, IValidationRegistry} from "../src/ValidationArbiter.sol";
import {MockToken, MockRegistry} from "./Mocks.sol";
import {MockValidation} from "./V02.t.sol";

/// One request per job: a party cannot ask the validator under many salts and keep the answer that suits.
contract SaltPinTest is Test {
    TokyoWork m; MockToken tok; MockRegistry reg; MockValidation mv; ValidationArbiter va;
    address poster = address(0xA11CE); address worker = address(0xB0B); address validator = address(0xA11D); address sink = address(0x51);
    bytes32 id; bytes32 rh;

    function setUp() public {
        vm.warp(1_800_000_000);
        reg = new MockRegistry(); reg.setOwner(5, worker);
        m = new TokyoWork(0, address(0), sink, address(reg), address(reg), address(0));
        tok = new MockToken(); mv = new MockValidation(); va = new ValidationArbiter(m, IValidationRegistry(address(mv)));
        address[2] memory who = [poster, worker];
        for (uint256 i; i < 2; i++) { tok.mint(who[i], 1_000_000e6); vm.prank(who[i]); tok.approve(address(m), type(uint256).max); }
        I.Terms memory t = I.Terms({token: address(tok), reward: 1000e6, bond: 100e6, deadline: uint64(block.timestamp + 30 days), reviewWindow: 72 hours, escalateWindow: 48 hours, rulingWindow: 7 days,
            rejectBps: 1000, rulingLapseBps: 10_000, forfeitToPosterBps: 5000, silenceBps: 10_000, arbiter: address(va), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: keccak256("t"), parent: bytes32(0)});
        vm.prank(poster); id = m.post(t);
        vm.prank(poster); va.bind(id, validator);
        vm.prank(worker); m.accept(id, 5);
        vm.prank(worker); m.deliver(id, keccak256("w"));
        vm.prank(poster); m.reject(id, keccak256("bad"));
        vm.prank(worker); m.dispute(id);
        rh = m.receiptOf(id);
    }

    function test_two_answers_under_two_salts_only_the_pinned_one_counts() public {
        mv.set(rh, address(0xBAD), 999, 0);                                   // plain slot squatted
        bytes32 s1 = keccak256("s1"); bytes32 s2 = keccak256("s2");
        mv.set(keccak256(abi.encode(rh, s1)), validator, 5, 0);               // the validator answered 0 under s1 ...
        mv.set(keccak256(abi.encode(rh, s2)), validator, 5, 100);             // ... and 100 under s2
        vm.warp(vm.getBlockTimestamp() + 1 hours);
        vm.prank(poster); va.pinSalt(id, s1);                                 // the poster pinned first
        vm.prank(worker); vm.expectRevert(ValidationArbiter.AlreadyPinned.selector); va.pinSalt(id, s2);
        vm.expectRevert(ValidationArbiter.WrongSalt.selector); va.ruleSalted(id, s2);
        va.ruleSalted(id, s1);
        assertEq(m.workerBpsOf(id), 0, "only the pinned request decided it");
    }

    function test_pin_needs_a_blocked_plain_slot() public {
        vm.prank(poster); vm.expectRevert(ValidationArbiter.NotBlocked.selector); va.pinSalt(id, keccak256("s"));   // slot free
        mv.setPending(rh, validator, 5);
        vm.prank(poster); vm.expectRevert(ValidationArbiter.NotBlocked.selector); va.pinSalt(id, keccak256("s"));   // the validator's own request
    }

    function test_only_a_party_may_pin_and_only_while_disputed() public {
        mv.set(rh, address(0xBAD), 999, 0);
        vm.prank(address(0xCAFE)); vm.expectRevert(ValidationArbiter.NotParty.selector); va.pinSalt(id, keccak256("s"));
        vm.prank(worker); va.pinSalt(id, keccak256("s"));
        assertTrue(va.pinned(id)); assertEq(va.saltOf(id), keccak256("s"));
    }

    function test_pin_needs_a_bound_validator() public {
        vm.expectRevert(ValidationArbiter.NotBound.selector); va.pinSalt(bytes32(uint256(1)), keccak256("s"));
    }

    function test_plain_rule_still_works_when_no_salt_is_pinned() public {
        mv.set(rh, validator, 5, 40);
        vm.warp(vm.getBlockTimestamp() + 1 hours);
        va.rule(id);
        assertEq(m.workerBpsOf(id), 4_000);
    }
}
