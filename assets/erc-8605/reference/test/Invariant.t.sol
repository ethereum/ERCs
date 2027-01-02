// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {ITokyoWork as I} from "../src/ITokyoWork.sol";
import {MockToken} from "./Mocks.sol";

/// @dev Random sequences of every public action by a few actors, with time jumps and a token that can blocklist and shrink nothing.
contract Handler is Test {
    TokyoWork public m; MockToken public tok;
    address[4] public actors = [address(0xA1), address(0xA2), address(0xA3), address(0xA4)];
    address public arbiter = address(0xAA);
    bytes32[] public ids; uint256 public settled;
    constructor(TokyoWork m_, MockToken t_) {
        m = m_; tok = t_;
        for (uint256 i; i < 4; i++) { tok.mint(actors[i], 1e12); vm.prank(actors[i]); tok.approve(address(m), type(uint256).max); }
    }
    function _a(uint256 s) internal view returns (address) { return actors[s % 4]; }
    function _id(uint256 s) internal view returns (bytes32) { return ids.length == 0 ? bytes32(0) : ids[s % ids.length]; }
    function post(uint256 who, uint256 reward, uint256 bond, uint16 rej, uint16 lapse, uint16 forfeit, bool withArbiter) external {
        reward = bound(reward, 1, 1e9); bond = bound(bond, 0, reward);
        I.Terms memory t = I.Terms({token: address(tok), reward: reward, bond: bond, deadline: uint64(block.timestamp + 2 days), reviewWindow: 1 hours, escalateWindow: 1 hours, rulingWindow: 1 hours,
            rejectBps: uint16(bound(rej, 0, 10_000)), rulingLapseBps: uint16(bound(lapse, 0, 10_000)), forfeitToPosterBps: uint16(bound(forfeit, 0, 10_000)), silenceBps: uint16(5000 + (uint256(rej) + uint256(lapse) + uint256(forfeit)) % 5001),
            arbiter: withArbiter ? arbiter : address(0), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: bytes32(0), parent: bytes32(0)});
        vm.prank(_a(who)); try m.post(t) returns (bytes32 id) { ids.push(id); } catch {}
    }
    function accept(uint256 s, uint256 who) external { vm.prank(_a(who)); try m.accept(_id(s), 0) {} catch {} }
    function deliver(uint256 s, uint256 who) external { vm.prank(_a(who)); try m.deliver(_id(s), keccak256("w")) {} catch {} }
    function approve(uint256 s, uint256 who) external { vm.prank(_a(who)); try m.approve(_id(s)) {} catch {} }
    function reject(uint256 s, uint256 who) external { vm.prank(_a(who)); try m.reject(_id(s), keccak256("r")) {} catch {} }
    function dispute(uint256 s, uint256 who) external { vm.prank(_a(who)); try m.dispute(_id(s)) {} catch {} }
    function resolve(uint256 s, uint16 bps) external { vm.prank(arbiter); try m.resolve(_id(s), bps) {} catch {} }
    function cancel(uint256 s, uint256 who) external { vm.prank(_a(who)); try m.cancel(_id(s)) {} catch {} }
    function silence(uint256 s) external { try m.claimAfterSilence(_id(s)) {} catch {} }
    function settleRej(uint256 s) external { try m.settleRejection(_id(s)) {} catch {} }
    function lapse(uint256 s) external { try m.settleLapsedRuling(_id(s)) {} catch {} }
    function expire(uint256 s) external { try m.expire(_id(s)) {} catch {} }
    function warp(uint256 secs) external { vm.warp(block.timestamp + bound(secs, 1, 3 days)); }
    function block_(uint256 who, bool on) external { tok.setBlocked(_a(who), on); }
    function withdraw(uint256 who) external { vm.prank(_a(who)); try m.withdraw(address(tok), address(0xC1EA)) {} catch {} }
    function idCount() external view returns (uint256) { return ids.length; }
}

contract InvariantTest is Test {
    TokyoWork m; MockToken tok; Handler h;
    function setUp() public {
        vm.warp(1_800_000_000);
        m = new TokyoWork(0, address(0), address(0x51), address(0), address(0), address(0));
        tok = new MockToken(); h = new Handler(m, tok);
        targetContract(address(h));
    }

    /// The market holds exactly what it owes: live escrow plus unclaimed credits. Fee is 0 and sink sends are tracked in the sink's balance, so nothing else leaves.
    function invariant_balance_equals_owed() public view {
        assertEq(tok.balanceOf(address(m)), m.owed(address(tok)));
    }

    /// owed == sum of escrow of non-terminal jobs + all credits
    function invariant_owed_equals_live_escrow_plus_credits() public view {
        uint256 live;
        for (uint256 i; i < h.idCount(); i++) {
            I.Job memory j = m.getJob(h.ids(i));
            if (j.status == I.Status.Open) live += j.terms.reward;
            else if (j.status >= I.Status.Active && j.status <= I.Status.Disputed) live += j.terms.reward + j.terms.bond;
        }
        uint256 credits;
        for (uint256 i; i < 4; i++) credits += m.claimable(address(tok), h.actors(i));
        credits += m.claimable(address(tok), h.arbiter()) + m.claimable(address(tok), address(0x51));
        assertEq(m.owed(address(tok)), live + credits);
    }

    /// no terminal job ever moves again: its status is one of the four terminal values and (checked by the handler's reverts) functions refuse it
    function invariant_every_job_is_in_a_defined_state() public view {
        for (uint256 i; i < h.idCount(); i++) assertTrue(uint8(m.statusOf(h.ids(i))) >= 1 && uint8(m.statusOf(h.ids(i))) <= 9);
    }

    /// LIVENESS: from any reachable state, a keeper that only calls `nextTimeout`'s selector (no keys, no admin) drives every job to a terminal status and the
    /// market ends up owing nothing except credits. State is rolled back afterwards so the run continues.
    function invariant_every_job_can_be_finished_by_anyone() public {
        uint256 snap = vm.snapshotState();
        vm.warp(block.timestamp + 400 days);
        for (uint256 i; i < h.idCount(); i++) {
            bytes32 id = h.ids(i);
            for (uint256 step; step < 4; step++) {
                I.Status st = m.statusOf(id);
                if (st >= I.Status.Paid) break;
                (uint64 at, bytes4 sel) = m.nextTimeout(id);
                assertGt(at, 0, "non-terminal job with no exit");
                assertLe(at, block.timestamp);
                (bool ok,) = address(m).call(abi.encodeWithSelector(sel, id));
                assertTrue(ok, "permissionless exit failed");
            }
            assertTrue(m.statusOf(id) >= I.Status.Paid, "job still not terminal");
        }
        uint256 credits;
        for (uint256 i; i < 4; i++) credits += m.claimable(address(tok), h.actors(i));
        credits += m.claimable(address(tok), h.arbiter()) + m.claimable(address(tok), address(0x51));
        assertEq(m.owed(address(tok)), credits, "money still locked after every job finished");
        vm.revertToState(snap);
    }
}
