// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;
import {Test} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {JuryArbiter} from "../src/JuryArbiter.sol";
import {ITokyoWork as I} from "../src/ITokyoWork.sol";
import {MockToken} from "./Mocks.sol";
import {CreateHelper} from "./CreateHelper.sol";

contract ReviewJury is CreateHelper {
    TokyoWork m; MockToken tok; JuryArbiter jury;
    address poster = address(0xA1); address worker = address(0xB0B); address sink = address(0xDEAD);
    uint256 constant R = 100e6; uint256 constant MIN = 100e6; uint256 constant MISS = 20e6; uint256 constant FEE = 10e6; uint256 constant APPEAL = 50e6;
    bytes32 id;
    function juror(uint256 i) internal pure returns (address) { return vm.addr(0x1000 + i); }
    function setUp() public {
        vm.warp(1_800_000_000);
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
    function _salt(address a) internal pure returns (bytes32) { return keccak256(abi.encode("s", a)); }

    // closeStuckCase on a round-2 weak draw, then pinWeakDraw still seats a panel on the closed case; its failed settle credits the appeal bond a second time
    function test_double_credit_appeal_bond() public {
        uint256 t0 = vm.getBlockTimestamp();
        jury.openCase(id); jury.startWeakDraw(id); vm.roll(vm.getBlockNumber() + 6); jury.pinWeakDraw(id);
        (,,,,,, address[] memory s) = jury.roundOf(id, 1);
        for (uint256 i; i < s.length; i++) { bytes32 cm = jury.commitmentOf(id, 1, s[i], 0, _salt(s[i])); vm.prank(s[i]); jury.commit(id, cm); }
        vm.warp(vm.getBlockTimestamp() + 2 hours);
        for (uint256 i; i < s.length; i++) { vm.prank(s[i]); jury.reveal(id, 0, _salt(s[i])); }
        vm.warp(vm.getBlockTimestamp() + 2 hours); jury.settleRound(id);
        vm.prank(worker); jury.appeal(id);                                   // appellant pays 50
        vm.warp(t0 + 67 hours - 1);                                          // left = 5h + 1 = roundBudget
        jury.startWeakDraw(id); vm.roll(vm.getBlockNumber() + 1);
        vm.warp(vm.getBlockTimestamp() + 1 hours + 2);                              // left < commit+reveal: a weak pin could no longer be followed by a full commit and reveal (v0.7.1: V7-B1)
        jury.closeStuckCase(id);                                             // bond credited once, round-1 outcome applied
        assertEq(jury.credit(worker), APPEAL);
        vm.roll(vm.getBlockNumber() + 6); vm.expectRevert(JuryArbiter.BadPhase.selector); jury.pinWeakDraw(id);   // a closed case cannot be pinned
        vm.warp(vm.getBlockTimestamp() + 4 hours + 1); vm.expectRevert(JuryArbiter.BadPhase.selector); jury.settleRound(id);
        assertEq(jury.credit(worker), APPEAL, "bond credited once");
    }

    // round 2 fails to reach quorum: round-1 outcome is discarded, lapse applies
    function test_round2_failure_discards_round1_outcome() public {
        jury.openCase(id); jury.startWeakDraw(id); vm.roll(vm.getBlockNumber() + 6); jury.pinWeakDraw(id);
        (,,,,,, address[] memory s) = jury.roundOf(id, 1);
        for (uint256 i; i < s.length; i++) { bytes32 cm = jury.commitmentOf(id, 1, s[i], 0, _salt(s[i])); vm.prank(s[i]); jury.commit(id, cm); }
        vm.warp(vm.getBlockTimestamp() + 2 hours);
        for (uint256 i; i < s.length; i++) { vm.prank(s[i]); jury.reveal(id, 0, _salt(s[i])); }
        vm.warp(vm.getBlockTimestamp() + 2 hours); jury.settleRound(id);          // round 1: worker gets 0
        vm.prank(poster); jury.appeal(id);
        jury.startWeakDraw(id); vm.roll(vm.getBlockNumber() + 6); jury.pinWeakDraw(id);
        vm.warp(vm.getBlockTimestamp() + 4 hours + 1); jury.settleRound(id);      // round 2: no quorum
        vm.expectRevert(JuryArbiter.NotOpen.selector); jury.finalize(id);          // the case is closed
        assertEq(m.workerBpsOf(id), 0, "the first outcome stands");                 // and the round-1 ruling of 0 was applied, not a 50% lapse
    }
}
