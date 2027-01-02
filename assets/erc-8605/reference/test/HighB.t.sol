// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;
import {Test} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {ITokyoWork as I} from "../src/ITokyoWork.sol";
import {ValidationArbiter, IValidationRegistry} from "../src/ValidationArbiter.sol";
import {MockToken, MockRegistry} from "./Mocks.sol";
import {MockValidation} from "./V02.t.sol";

contract HighBValidationTest is Test {
    TokyoWork m; MockToken tok; MockRegistry reg; MockValidation mv; ValidationArbiter va;
    address poster = address(0xA11CE); address worker = address(0xB0B); address validator = address(0xA11D);
    bytes32 id; bytes32 rh;
    function setUp() public {
        vm.warp(1_800_000_000);
        reg = new MockRegistry(); reg.setOwner(5, worker);
        m = new TokyoWork(0, address(0), address(0x51), address(reg), address(reg), address(0));
        tok = new MockToken(); mv = new MockValidation(); va = new ValidationArbiter(m, IValidationRegistry(address(mv)));
        address[2] memory who = [poster, worker];
        for (uint256 i; i < 2; i++) { tok.mint(who[i], 1_000_000e6); vm.prank(who[i]); tok.approve(address(m), type(uint256).max); }
        I.Terms memory t = I.Terms({token: address(tok), reward: 1000e6, bond: 100e6, deadline: uint64(block.timestamp + 30 days), reviewWindow: 72 hours, escalateWindow: 48 hours, rulingWindow: 7 days,
            rejectBps: 1000, rulingLapseBps: 5000, forfeitToPosterBps: 5000, silenceBps: 10_000, arbiter: address(va), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: keccak256("t"), parent: bytes32(0)});
        vm.prank(poster); id = m.post(t);
        vm.prank(poster); va.bind(id, validator);
        vm.prank(worker); m.accept(id, 5);
        vm.prank(worker); m.deliver(id, keccak256("w"));
        vm.prank(poster); m.reject(id, keccak256("bad"));
        vm.prank(worker); m.dispute(id);
        rh = m.receiptOf(id);
    }
    function _validatorFiles(bytes32 h, uint256 agentId, uint8 resp) internal { mv.set(h, validator, agentId, resp); }

    // V7-H1 (fixed in v0.7.1): a wrong-agent request naming the bound validator no longer closes the escape.
    function test_wrongAgentPlainSquatNamingBoundValidatorDoesNotBlockRuling() public {
        mv.set(rh, validator, 999, 0);                                   // squatter: bound validator named, wrong agent
        vm.warp(vm.getBlockTimestamp() + 1 days);
        vm.expectRevert(ValidationArbiter.NoResult.selector); va.rule(id);
        bytes32 salt = keccak256("s");
        vm.prank(poster); va.pinSalt(id, salt);                          // the escape is open
        _validatorFiles(keccak256(abi.encode(rh, salt)), 5, 0);          // the validator answers under the salted request, for the right agent
        vm.warp(vm.getBlockTimestamp() + 1 days);
        va.ruleSalted(id, salt);
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Rejected), "the validator's ruling decided, not the lapse rule");
        assertEq(m.workerBpsOf(id), 0);
    }

    // V7-H1 second variant: a squatted salted slot can be replaced once.
    function test_saltedSlotSquatAfterPinCanBeRepinned() public {
        mv.set(rh, address(0xBAD), 999, 0);
        bytes32 salt = keccak256("s");
        vm.prank(poster); va.pinSalt(id, salt);
        mv.set(keccak256(abi.encode(rh, salt)), validator, 999, 0);      // squat the salted slot, wrong agent
        vm.warp(vm.getBlockTimestamp() + 1 days);
        vm.expectRevert(ValidationArbiter.NoResult.selector); va.ruleSalted(id, salt);
        bytes32 salt2 = keccak256("s2");
        vm.prank(poster); va.pinSalt(id, salt2);                         // allowed: the first salted slot can never rule
        _validatorFiles(keccak256(abi.encode(rh, salt2)), 5, 0);
        vm.warp(vm.getBlockTimestamp() + 1 days);
        va.ruleSalted(id, salt2);
        assertEq(m.workerBpsOf(id), 0, "ruled, not lapsed");
    }

    // The fix must not over-block: a usable plain slot (the validator's own, right agent) still needs no salt, and a usable salted slot cannot be replaced.
    function test_usableSlotsStillBlockPinning() public {
        mv.set(rh, validator, 5, 0);                                     // the validator's own request, right agent
        vm.prank(poster); vm.expectRevert(ValidationArbiter.NotBlocked.selector); va.pinSalt(id, keccak256("s"));
        mv.set(rh, address(0xBAD), 999, 0);                              // now squatted by someone else: escape allowed
        bytes32 salt = keccak256("s");
        vm.prank(poster); va.pinSalt(id, salt);
        mv.set(keccak256(abi.encode(rh, salt)), validator, 5, 0);        // a good salted slot
        vm.prank(poster); vm.expectRevert(ValidationArbiter.AlreadyPinned.selector); va.pinSalt(id, keccak256("s2"));
    }

    // A still-pending request of the validator (right agent) is usable too: no pin.
    function test_pendingValidatorRequestStillBlocksPinning() public {
        mv.setPending(rh, validator, 5);
        vm.prank(poster); vm.expectRevert(ValidationArbiter.NotBlocked.selector); va.pinSalt(id, keccak256("s"));
    }
}
