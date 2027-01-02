// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;
import {Test} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {JuryArbiter} from "../src/JuryArbiter.sol";
import {ITokyoWork as I} from "../src/ITokyoWork.sol";
import {MockToken} from "./Mocks.sol";

/// V7-B: closeStuckCase kills a round-2 weak draw that can still finish.
/// Weak-only config (as in script/DeployTestJury.s.sol): weak 1h, commit 2h, reveal 2h,
/// so _roundBudget() = 5h. A weak pin needs only WEAK_DELAY+1 blocks, not another weakWindow.
contract V7BTest is Test {
    TokyoWork m; MockToken tok; JuryArbiter jury;
    address poster = address(0xA1); address worker = address(0xB0B); address sink = address(0xDEAD);
    uint256 constant R = 100e6; uint256 constant MIN = 100e6; uint256 constant MISS = 20e6;
    uint256 constant FEE = 10e6; uint256 constant APPEAL = 50e6;
    bytes32 id; uint256 t0;
    function juror(uint256 i) internal pure returns (address) { return vm.addr(0x1000 + i); }
    function _salt(address a) internal pure returns (bytes32) { return keccak256(abi.encode("s", a)); }
    function setUp() public {
        vm.warp(1_800_000_000); t0 = block.timestamp;
        tok = new MockToken();
        m = new TokyoWork(0, address(0), address(0x51), address(0), address(0), address(0));
        JuryArbiter.Config memory c = JuryArbiter.Config({
            bondToken: address(tok), randomSource: address(0), sink: sink, minStake: MIN, missedSlash: MISS, caseFee: FEE, appealBond: APPEAL,
            seats1: 5, quorum1: 3, seats2: 7, quorum2: 5, commitWindow: 2 hours, revealWindow: 2 hours, appealWindow: 6 hours, randomTimeout: 0, weakWindow: 1 hours});
        jury = new JuryArbiter(m, c);
        address[3] memory who = [poster, worker, address(this)];
        for (uint256 i; i < 3; i++) { tok.mint(who[i], 1e12); vm.prank(who[i]); tok.approve(address(m), type(uint256).max); vm.prank(who[i]); tok.approve(address(jury), type(uint256).max); }
        for (uint256 i = 1; i <= 14; i++) { address j = juror(i); tok.mint(j, MIN); vm.prank(j); tok.approve(address(jury), type(uint256).max); vm.prank(j); jury.bond(MIN); }
        I.Terms memory t = I.Terms({token: address(tok), reward: R, bond: 0, deadline: uint64(block.timestamp + 10 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 3 days,
            rejectBps: 0, rulingLapseBps: 5000, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: address(jury), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: bytes32(0), parent: bytes32(0)});
        vm.prank(poster); id = m.post(t);
        vm.prank(worker); m.accept(id, 0); vm.prank(worker); m.deliver(id, bytes32(uint256(1)));
        vm.prank(poster); m.reject(id, bytes32(uint256(2))); vm.prank(worker); m.dispute(id);
    }

    function test_V7B1_closeStuckKillsAppealWeakDrawThatCanStillFinish() public {
        // Round 1 decides 0 (poster wins); worker appeals.
        jury.openCase(id); jury.startWeakDraw(id); vm.roll(block.number + 6); jury.pinWeakDraw(id);
        (,,,,,, address[] memory s) = jury.roundOf(id, 1);
        for (uint256 i; i < s.length; i++) { bytes32 cm = jury.commitmentOf(id, 1, s[i], 0, _salt(s[i])); vm.prank(s[i]); jury.commit(id, cm); }
        vm.warp(vm.getBlockTimestamp() + 2 hours);
        for (uint256 i; i < s.length; i++) { vm.prank(s[i]); jury.reveal(id, 0, _salt(s[i])); }
        vm.warp(vm.getBlockTimestamp() + 2 hours); jury.settleRound(id);
        vm.prank(worker); jury.appeal(id);
        // Start the appeal weak draw at the last legitimate moment: 5h30s of ruling window left
        // (_checkDrawable requires >= _roundBudget() = 5h, and it passes).
        vm.warp(t0 + 3 days - 5 hours - 30);
        jury.startWeakDraw(id);
        // 60 seconds later 4h59m30s remain: pin (6 blocks) + commit 2h + reveal 2h + settle/finalize
        // fits comfortably, yet the round-1 winner can close the case as "stuck".
        vm.warp(vm.getBlockTimestamp() + 60);
        // v0.7.1 fix: this draw can still finish, so it is not stuck (before the fix the poster closed it here and the job resolved at 0).
        vm.prank(poster); vm.expectRevert(JuryArbiter.NotStuck.selector); jury.closeStuckCase(id);
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Disputed), "appeal weak draw that can still finish was closed as stuck");
        vm.roll(vm.getBlockNumber() + 6); jury.pinWeakDraw(id);                                  // and it really can still be pinned
        (,,,,,, address[] memory s2) = jury.roundOf(id, 2); assertGt(s2.length, 0, "appeal panel seated");
    }
}
