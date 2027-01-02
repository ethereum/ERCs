// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;
import {Test} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {ITokyoWork as I} from "../src/ITokyoWork.sol";
import {Erc8183ReadAdapter} from "../src/Erc8183ReadAdapter.sol";
import {MockToken, MockRegistry, MockTender} from "./Mocks.sol";
import {MockIdentity} from "./AgentMocks.sol";

/// Tessera Desk (29101), Brio (29082), Nimi (29073): standards and client findings, fixed in v0.7.1 (R2-12 .. R2-17).
contract Burn1271 {
    uint256 public burn;
    function set(uint256 b) external { burn = b; }
    function isValidSignature(bytes32, bytes calldata) external view returns (bytes4) {
        uint256 s = gasleft(); while (s - gasleft() < burn) {}
        return bytes4(0x1626ba7e);
    }
}
contract Bomb1271 { fallback() external { assembly { return(0, 1000000) } } }

contract R2New is Test {
    TokyoWork m; MockToken tok; Erc8183ReadAdapter ad; MockRegistry reg;
    address poster = address(0xA11CE); address worker = address(0xB0B); address sinkA = address(0x51);
    function setUp() public {
        vm.warp(1_800_000_000);
        reg = new MockRegistry();
        m = new TokyoWork(0, address(0), sinkA, address(reg), address(reg), address(0));
        tok = new MockToken(); ad = new Erc8183ReadAdapter(I(address(m)));
        tok.mint(poster, 1e12); tok.mint(worker, 1e12);
        vm.prank(poster); tok.approve(address(m), type(uint256).max); vm.prank(worker); tok.approve(address(m), type(uint256).max);
    }
    function _t(address adm, uint16 silence) internal view returns (I.Terms memory t) {
        t = I.Terms({token: address(tok), reward: 1_000_000, bond: 0, deadline: uint64(block.timestamp + 3 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 1 days,
            rejectBps: 0, rulingLapseBps: 0, forfeitToPosterBps: 0, silenceBps: silence, arbiter: address(0), admitter: adm, reservedFor: address(0), reservedUntil: 0, contentHash: keccak256("c"), parent: bytes32(0)});
    }

    // R2-13: a heavy ERC-1271 admitter is no longer refused; a returned-data bomb still fails closed
    function test_heavy_1271_admitter_is_admitted() public {
        uint256[3] memory work = [uint256(80_000), 150_000, 330_000];
        for (uint256 i; i < 3; i++) {
            Burn1271 c = new Burn1271(); c.set(work[i]);
            vm.prank(poster); bytes32 id = m.post(_t(address(c), 10_000));
            vm.prank(worker); m.acceptWithAdmission{gas: 5_000_000}(id, 0, uint64(block.timestamp + 1 hours), hex"00");
            assertEq(m.getJob(id).worker, worker);
        }
    }
    function test_1271_returndata_bomb_fails_closed_without_reverting_the_market() public {
        Bomb1271 c = new Bomb1271();
        vm.prank(poster); bytes32 id = m.post(_t(address(c), 10_000));
        vm.prank(worker); vm.expectRevert(I.BadAdmission.selector); m.acceptWithAdmission{gas: 5_000_000}(id, 0, uint64(block.timestamp + 1 hours), hex"00");
    }

    // R2-14: the ERC-8183 adapter tells the truth
    function test_adapter_deadline_plus_one_and_delivered_never_expires() public {
        vm.prank(poster); bytes32 id = m.post(_t(address(0), 10_000));
        vm.prank(worker); m.accept(id, 0);
        assertEq(ad.getJob(0).expiredAt, m.getJob(id).terms.deadline + 1);
        vm.warp(ad.getJob(0).expiredAt - 1);    // timestamp == deadline: expire still refuses, as 8183's >= expiredAt reads
        vm.expectRevert(I.TooEarly.selector); m.expire(id);
        vm.warp(block.timestamp + 1); m.expire(id);                         // at expiredAt exactly the refund works
        vm.prank(poster); bytes32 id2 = m.post(_t(address(0), 10_000));
        vm.prank(worker); m.accept(id2, 0); vm.prank(worker); m.deliver(id2, keccak256("w"));
        (uint64 at,) = m.nextTimeout(id2); assertEq(ad.getJob(1).expiredAt, at);   // v0.7.2: the time the market settles it, not 'never'
    }
    function test_adapter_partial_payout_reads_completed_with_a_share() public {
        vm.prank(poster); bytes32 id = m.post(_t(address(0), 9_999));
        vm.prank(worker); m.accept(id, 0); vm.prank(worker); m.deliver(id, keccak256("w"));
        vm.warp(block.timestamp + 1 days + 1); vm.prank(worker); m.claimAfterSilence(id);
        assertEq(uint8(ad.getJob(0).status), uint8(Erc8183ReadAdapter.JobStatus.Completed));
        assertEq(ad.workerBps(0), 9_999);
    }
    function test_adapter_evaluator_is_the_arbiter_while_disputed() public {
        I.Terms memory t = _t(address(0), 10_000); t.rejectBps = 1000; t.rulingLapseBps = 5000; t.arbiter = address(0xA2B); t.bond = 50_000;
        vm.prank(poster); bytes32 id = m.post(t);
        vm.prank(worker); m.accept(id, 0); vm.prank(worker); m.deliver(id, keccak256("w"));
        vm.prank(poster); m.reject(id, keccak256("no")); vm.prank(worker); m.dispute(id);
        assertEq(ad.getJob(0).evaluator, address(0xA2B));
        assertEq(uint8(ad.getJob(0).status), uint8(Erc8183ReadAdapter.JobStatus.Submitted));
    }

    // R2-15: an award for other content cannot price the job
    function test_tender_with_other_content_is_refused() public {
        vm.prank(poster); bytes32 id = m.post(_t(address(0), 10_000));
        MockTender td = new MockTender();
        td.set(poster, MockTender.Phase.Awarded, keccak256(abi.encode(block.chainid, address(m), id)), worker, 100_000);
        td.setContent(keccak256("SOMETHING ELSE"));
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.reserveFromTender(id, address(td), bytes32(uint256(1)));
        td.setContent(keccak256("c"));
        vm.prank(poster); m.reserveFromTender(id, address(td), bytes32(uint256(1)));
        assertEq(m.getJob(id).terms.reward, 100_000);
    }

    // R2-17: a reservation or an admitter nobody could use is refused up front
    function test_admitter_and_reservation_conflicts_refused() public {
        I.Terms memory t = _t(address(0xAD), 10_000);
        t.arbiter = address(0xAD); t.rejectBps = 1000; t.rulingLapseBps = 5000;
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.post(t);                    // admitter == arbiter
        t = _t(sinkA, 10_000);
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.post(t);                    // admitter == sink
        t = _t(address(0xAD), 10_000); t.reservedFor = address(0xAD); t.reservedUntil = uint64(block.timestamp + 1 hours);
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.post(t);                    // admitter == reservedFor
        t = _t(address(0), 10_000); t.reservedFor = sinkA; t.reservedUntil = uint64(block.timestamp + 1 hours);
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.post(t);                    // reserved for the sink
        t = _t(address(0xAD), 10_000);
        vm.prank(poster); bytes32 id = m.post(t);                                             // a plain admitter still posts
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.reserve(id, address(0xAD), uint64(block.timestamp + 1 hours));
        vm.prank(poster); vm.expectRevert(I.BadTerms.selector); m.reserve(id, sinkA, uint64(block.timestamp + 1 hours));
    }

    // R2-12: the feedback value survives ERC-8004's getSummary (+-100 with 2 decimals, no feedback hash)
    function test_feedback_is_plus_minus_100_with_two_decimals() public {
        reg.setOwner(7, worker);
        vm.prank(poster); bytes32 id = m.post(_t(address(0), 10_000));
        vm.prank(worker); m.accept(id, 7); vm.prank(worker); m.deliver(id, keccak256("w"));
        vm.prank(poster); m.approve(id);
        (uint256 aid, int128 v,, bytes32 h) = reg.log(0);
        assertEq(aid, 7); assertEq(v, 100); assertEq(h, bytes32(0)); assertEq(reg.lastDec(), 2);
    }
}
