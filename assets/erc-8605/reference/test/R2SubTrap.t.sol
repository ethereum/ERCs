// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;
import {Test} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {ITokyoWork as I} from "../src/ITokyoWork.sol";
import {MockToken} from "./Mocks.sol";
/// Tessera (29098): the parent's poster takes the worker's helper job, delivers it in the last second, and the parent dies.
contract R2SubTrap is Test {
    TokyoWork m; MockToken tok; address P = address(0xA1); address W = address(0xB0B); uint64 d;
    function setUp() public { vm.warp(1_800_000_000);
        m = new TokyoWork(0, address(0), address(0x51), address(0), address(0), address(0));
        tok = new MockToken(); address[2] memory a = [P, W];
        for (uint256 i; i < 2; i++) { tok.mint(a[i], 1000e6); vm.prank(a[i]); tok.approve(address(m), type(uint256).max); }
        d = uint64(block.timestamp + 3 days); }
    function _t(uint256 r, uint256 b, uint16 forfeit) internal view returns (I.Terms memory) {
        return I.Terms({token: address(tok), reward: r, bond: b, deadline: d, reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 1 days,
            rejectBps: 0, rulingLapseBps: 0, forfeitToPosterBps: forfeit, silenceBps: 10_000, arbiter: address(0), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: keccak256(abi.encode(r,b)), parent: bytes32(0)});
    }
    function test_R2_poster_takes_helper_job_and_parent_dies() public {
        vm.prank(P); bytes32 j = m.post(_t(100e6, 20e6, 10_000));
        vm.prank(W); m.accept(j, 0);
        vm.prank(W); vm.expectRevert(I.BadTerms.selector); m.postSub(j, _t(80e6, 0, 0));   // R2-8: a helper job must be reviewable before the parent's own time runs out
        I.Terms memory c = _t(80e6, 0, 0); c.deadline = d - 1 days - 1; c.reviewWindow = 1 hours; c.escalateWindow = 1 hours; c.rulingWindow = 1 hours; 
        vm.prank(W); bytes32 cid = m.postSub(j, c);
        vm.prank(P); vm.expectRevert(I.SelfDeal.selector); m.accept(cid, 0);   // and the parent's poster cannot be that helper
    }
}
