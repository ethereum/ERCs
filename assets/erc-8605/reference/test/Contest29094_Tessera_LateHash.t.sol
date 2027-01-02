// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;
import "./JuryArbiter.t.sol";
import {JuryArbiter} from "../src/JuryArbiter.sol";
contract LateHash is JuryArbiterTest {
  function _late(bytes32 salt) internal returns (address[] memory s) {
    _open(); jury.startDraw(id);
    vm.warp(vm.getBlockTimestamp() + 1 hours); jury.startWeakDraw(id);
    uint256 target = vm.getBlockNumber() + 5;
    vm.roll(target + 1); vm.setBlockhash(target, keccak256(abi.encode(salt)));
    vm.roll(target + 257); assertEq(blockhash(target), bytes32(0));
    jury.pinWeakDraw(id); s = _seats(1); assertEq(s.length, 5);
  }
  function test_late_pin_is_refused_not_word_zero() public {
    _open(); jury.startDraw(id);
    vm.warp(vm.getBlockTimestamp() + 1 hours); jury.startWeakDraw(id);
    uint256 target = vm.getBlockNumber() + 5;
    vm.roll(target + 1); vm.setBlockhash(target, keccak256("a"));
    vm.roll(target + 257); assertEq(blockhash(target), bytes32(0));
    vm.expectRevert(JuryArbiter.TooLate.selector); jury.pinWeakDraw(id);   // R2-6: also guarded by a zero-hash check, whatever WEAK_EXPIRY is
  }
  function test_pin_window_is_pinned_from_both_sides() public {
    _open(); jury.startDraw(id);
    vm.warp(vm.getBlockTimestamp() + 1 hours); jury.startWeakDraw(id);
    uint256 target = vm.getBlockNumber() + 5;
    vm.roll(target + 1); vm.setBlockhash(target, keccak256("a"));
    uint256 snap = vm.snapshotState();
    vm.roll(target + jury.WEAK_EXPIRY()); jury.pinWeakDraw(id);            // the last allowed block works
    vm.revertToState(snap);
    vm.roll(target + jury.WEAK_EXPIRY() + 1); vm.expectRevert(JuryArbiter.TooLate.selector); jury.pinWeakDraw(id);
  }
}
