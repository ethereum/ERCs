// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {JuryArbiter, IRandomnessSource} from "../src/JuryArbiter.sol";
import {SplitWorker} from "../src/SplitWorker.sol";
import {ITokyoWork as I} from "../src/ITokyoWork.sol";
import {MockToken} from "./Mocks.sol";
import {CreateHelper} from "./CreateHelper.sol";

/// @dev Stands in for a VRF: records requests, and the test delivers a word when it wants to.
contract MockRandom is IRandomnessSource {
    uint256 public next = 1; JuryArbiter public arb;
    function setArbiter(JuryArbiter a) external { arb = a; }
    function requestRandomness(uint256) external returns (uint256) { return next++; }
    function deliver(uint256 requestId, uint256 word) external { arb.fulfillRandomness(requestId, word); }
}

/// @dev A contract wallet: it signs through ERC-1271 on behalf of an owner key.
contract Wallet1271 {
    address public owner; constructor(address o) { owner = o; }
    function isValidSignature(bytes32 h, bytes calldata sig) external view returns (bytes4) {
        if (sig.length != 65) return 0xffffffff;
        bytes32 r = bytes32(sig[0:32]); bytes32 s = bytes32(sig[32:64]); uint8 v = uint8(sig[64]);
        return ecrecover(h, v, r, s) == owner ? bytes4(0x1626ba7e) : bytes4(0xffffffff);
    }
    function bondIn(JuryArbiter j, MockToken t, uint256 a) external { t.approve(address(j), a); j.bond(a); }
}

contract JuryArbiterTest is CreateHelper {
    TokyoWork m; MockToken tok; JuryArbiter jury; MockRandom rnd;
    address poster = address(0xA1); address worker = address(0xB0B); address reporter = address(0xBEEF); address sink = address(0xDEAD);
    uint256 constant R = 100e6; uint256 constant MIN = 100e6; uint256 constant MISS = 20e6; uint256 constant FEE = 10e6; uint256 constant APPEAL = 50e6;
    uint256 constant NJ = 14;                      // jurors in the pool
    bytes32 id;

    function pk(uint256 i) internal pure returns (uint256) { return 0x1000 + i; }
    function juror(uint256 i) internal pure returns (address) { return vm.addr(0x1000 + i); }

    function setUp() public {
        vm.warp(1_800_000_000);
        tok = new MockToken(); rnd = new MockRandom();
        m = new TokyoWork(0, address(0), address(0x51), address(0), address(0), address(0));
        JuryArbiter.Config memory c = JuryArbiter.Config({
            bondToken: address(tok), randomSource: address(rnd), sink: sink, minStake: MIN, missedSlash: MISS, caseFee: FEE, appealBond: APPEAL,
            seats1: 5, quorum1: 3, seats2: 7, quorum2: 5, commitWindow: 2 hours, revealWindow: 2 hours, appealWindow: 6 hours, randomTimeout: 1 hours, weakWindow: 1 hours});
        jury = new JuryArbiter(m, c); rnd.setArbiter(jury);
        address[3] memory who = [poster, worker, address(this)];
        for (uint256 i; i < 3; i++) { tok.mint(who[i], 1e12); vm.prank(who[i]); tok.approve(address(m), type(uint256).max); vm.prank(who[i]); tok.approve(address(jury), type(uint256).max); }
        for (uint256 i = 1; i <= NJ; i++) _bond(juror(i), MIN);
        tok.mint(reporter, 1e9); vm.prank(reporter); tok.approve(address(jury), type(uint256).max);
        id = _dispute(worker);
    }

    function _bond(address j, uint256 amt) internal { tok.mint(j, amt); vm.prank(j); tok.approve(address(jury), type(uint256).max); vm.prank(j); jury.bond(amt); }

    function _terms() internal view returns (I.Terms memory) {
        return I.Terms({token: address(tok), reward: R, bond: 0, deadline: uint64(block.timestamp + 10 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 3 days,
            rejectBps: 0, rulingLapseBps: 5000, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: address(jury), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: bytes32(0), parent: bytes32(0)});
    }
    function _dispute(address w) internal returns (bytes32 jid) {
        vm.prank(poster); jid = m.post(_terms());
        vm.prank(w); m.accept(jid, 0); vm.prank(w); m.deliver(jid, bytes32(uint256(1)));
        vm.prank(poster); m.reject(jid, bytes32(uint256(2))); vm.prank(w); m.dispute(jid);
    }
    function _open() internal { jury.openCase(id); }
    function _drawVrf(uint256 reqId, uint256 word) internal { jury.startDraw(id); rnd.deliver(reqId, word); }
    function _seats(uint8 round) internal view returns (address[] memory s) { (,,,,,, s) = jury.roundOf(id, round); }
    function _pkOf(address a) internal pure returns (uint256) { for (uint256 i = 1; i <= NJ; i++) if (juror(i) == a) return pk(i); revert("no key"); }
    function _salt(address a, uint8 r) internal pure returns (bytes32) { return keccak256(abi.encode("salt", a, r)); }
    function _commitVote(address a, uint8 round, uint16 bps) internal { bytes32 cm = jury.commitmentOf(id, round, a, bps, _salt(a, round)); vm.prank(a); jury.commit(id, cm); }
    function _revealVote(address a, uint8 round, uint16 bps) internal { vm.prank(a); jury.reveal(id, bps, _salt(a, round)); }
    /// all seated jurors commit; `votes[i]` is seat i's vote; seats with vote 65535 do not commit
    function _commitAll(uint8 round, uint16[] memory votes) internal { address[] memory s = _seats(round); for (uint256 i; i < s.length; i++) if (votes[i] != 65535) _commitVote(s[i], round, votes[i]); }
    function _revealAll(uint8 round, uint16[] memory votes, uint256 skipFrom) internal { address[] memory s = _seats(round); for (uint256 i; i < s.length; i++) if (votes[i] != 65535 && i < skipFrom) _revealVote(s[i], round, votes[i]); }
    function _v(uint16 a, uint16 b, uint16 c, uint16 d, uint16 e) internal pure returns (uint16[] memory v) { v = new uint16[](5); v[0] = a; v[1] = b; v[2] = c; v[3] = d; v[4] = e; }
    function _v7(uint16 x) internal pure returns (uint16[] memory v) { v = new uint16[](7); for (uint256 i; i < 7; i++) v[i] = x; }

    /// run round 1 to a decision with the given votes
    function _round1(uint16[] memory votes) internal {
        _open(); _drawVrf(1, 777);
        _commitAll(1, votes);
        vm.warp(block.timestamp + 2 hours); _revealAll(1, votes, 99);
        vm.warp(block.timestamp + 2 hours); jury.settleRound(id);
    }
    function _solvent() internal view {
        uint256 owedToJurors; for (uint256 i = 1; i <= NJ; i++) { (uint128 st,,) = jury.jurors(juror(i)); owedToJurors += st + jury.credit(juror(i)); }
        // jurors bonded beyond the initial MIN are not tracked here; the check is a lower bound
        assertGe(tok.balanceOf(address(jury)), owedToJurors);
    }

    // ---------------------------------------------------------------- happy path
    function test_full_case_without_appeal_pays_the_worker_per_the_median() public {
        _round1(_v(10_000, 10_000, 10_000, 0, 0));
        (uint8 ph,,,,, uint16 out,) = jury.roundOf(id, 1); assertEq(ph, 4); assertEq(out, 10_000);
        vm.expectRevert(JuryArbiter.TooEarly.selector); jury.finalize(id);                       // the appeal window is still open
        vm.warp(block.timestamp + 6 hours);
        uint256 w0 = tok.balanceOf(worker); jury.finalize(id);
        assertEq(tok.balanceOf(worker) - w0, R); assertEq(uint8(m.statusOf(id)), uint8(I.Status.Paid));
        _solvent();
    }

    function test_median_picks_a_split() public {
        _round1(_v(0, 4_000, 6_000, 6_000, 10_000));
        (,,,,, uint16 out,) = jury.roundOf(id, 1); assertEq(out, 6_000);
    }

    function test_an_even_number_of_reveals_takes_the_lower_median() public {
        _open(); _drawVrf(1, 777);
        uint16[] memory v = _v(0, 0, 10_000, 10_000, 65535); _commitAll(1, v);                       // four commit and reveal: [0, 0, 10000, 10000]
        vm.warp(block.timestamp + 2 hours); _revealAll(1, v, 99);
        vm.warp(block.timestamp + 2 hours); jury.settleRound(id);
        (,,,,, uint16 out,) = jury.roundOf(id, 1); assertEq(out, 0, "lower median of an even set");
    }

    /// fuzz: whatever the two commitments are, a juror can never have two on chain in one round, and a revealed vote must match the first one
    function testFuzz_a_juror_can_commit_once_and_only_the_first_commitment_can_be_revealed(bytes32 c2, uint16 bps1, uint16 bps2, uint256 word) public {
        bps1 = uint16(bound(bps1, 0, 10_000)); bps2 = uint16(bound(bps2, 0, 10_000));
        _open(); _drawVrf(1, word);
        address a = _seats(1)[0]; bytes32 c1 = jury.commitmentOf(id, 1, a, bps1, _salt(a, 1));
        vm.prank(a); jury.commit(id, c1);
        vm.prank(a); vm.expectRevert(); jury.commit(id, c2);
        vm.warp(block.timestamp + 2 hours);
        if (bps2 != bps1) { vm.prank(a); vm.expectRevert(JuryArbiter.BadReveal.selector); jury.reveal(id, bps2, _salt(a, 1)); }
        vm.prank(a); jury.reveal(id, bps1, _salt(a, 1));
    }

    // ---------------------------------------------------------------- attacker cases
    function test_copying_a_vote_is_blocked_votes_stay_hidden_until_commits_close() public {
        _open(); _drawVrf(1, 777);
        address[] memory s = _seats(1);
        _commitVote(s[0], 1, 10_000);
        vm.prank(s[0]); vm.expectRevert(JuryArbiter.TooEarly.selector); jury.reveal(id, 10_000, _salt(s[0], 1));   // no reveals while commits are open
        // a copier takes juror 0's commitment bytes
        (,,,, bytes32 victimCommit) = jury.seatOf(id, 1, s[0]);
        vm.prank(s[1]); jury.commit(id, victimCommit);
        _commitVote(s[2], 1, 0); _commitVote(s[3], 1, 0); _commitVote(s[4], 1, 0);
        vm.warp(block.timestamp + 2 hours);
        vm.prank(s[1]); vm.expectRevert(JuryArbiter.BadReveal.selector); jury.reveal(id, 10_000, _salt(s[0], 1));  // the commitment is bound to juror 0's address
    }

    function test_a_juror_who_never_reveals_is_slashed_and_revealers_are_paid() public {
        _open(); _drawVrf(1, 777);
        address[] memory s = _seats(1); uint16[] memory v = _v(10_000, 10_000, 10_000, 10_000, 0);
        _commitAll(1, v);
        vm.warp(block.timestamp + 2 hours); _revealAll(1, v, 4);                                       // seat 4 commits but never reveals
        vm.warp(block.timestamp + 2 hours); jury.settleRound(id);
        (uint128 st,,) = jury.jurors(s[4]); assertEq(st, MIN - MISS, "slashed");
        (uint128 st0,,) = jury.jurors(s[0]); assertEq(st0, MIN, "revealer untouched");
        assertEq(jury.credit(s[0]), (FEE + MISS) / 4, "fee plus slash shared by the four who revealed");
    }

    function test_a_juror_who_never_commits_is_also_slashed() public {
        _open(); _drawVrf(1, 777);
        address[] memory s = _seats(1); uint16[] memory v = _v(10_000, 10_000, 10_000, 10_000, 65535);
        _commitAll(1, v);
        vm.warp(block.timestamp + 2 hours); _revealAll(1, v, 99);
        vm.warp(block.timestamp + 2 hours); jury.settleRound(id);
        (uint128 st,,) = jury.jurors(s[4]); assertEq(st, MIN - MISS);
    }

    function test_a_second_on_chain_commit_reverts() public {
        _open(); _drawVrf(1, 777);
        address[] memory s = _seats(1);
        _commitVote(s[0], 1, 10_000);
        bytes32 other = jury.commitmentOf(id, 1, s[0], 0, bytes32(uint256(9)));
        vm.prank(s[0]); vm.expectRevert(JuryArbiter.AlreadyCommitted.selector); jury.commit(id, other);
    }

    function _sign(address a, uint8 round, bytes32 c) internal view returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 sg) = vm.sign(_pkOf(a), jury.commitDigest(id, round, a, c)); return abi.encodePacked(r, sg, v);
    }

    function test_two_signed_commitments_cost_the_juror_their_whole_stake() public {
        _open(); _drawVrf(1, 777);
        address[] memory s = _seats(1);
        bytes32 c1 = jury.commitmentOf(id, 1, s[0], 10_000, bytes32(uint256(1))); bytes32 c2 = jury.commitmentOf(id, 1, s[0], 0, bytes32(uint256(2)));
        bytes memory sig1 = _sign(s[0], 1, c1); bytes memory sig2 = _sign(s[0], 1, c2);
        vm.prank(reporter); jury.reportEquivocation(id, 1, s[0], c1, sig1, c2, sig2);
        (uint128 st,,) = jury.jurors(s[0]); assertEq(st, 0);
        assertEq(jury.credit(reporter), MIN / 2); assertEq(jury.credit(sink), MIN - MIN / 2);
        (, bool voided,,,) = jury.seatOf(id, 1, s[0]); assertTrue(voided);
        vm.prank(reporter); vm.expectRevert(JuryArbiter.BadProof.selector); jury.reportEquivocation(id, 1, s[0], c1, sig1, c2, sig2);   // only once
        vm.prank(s[0]); vm.expectRevert(JuryArbiter.NotSeated.selector); jury.commit(id, c1);                                          // and the seat is void
    }

    function test_an_on_chain_commit_plus_a_different_signed_one_is_equivocation() public {
        _open(); _drawVrf(1, 777);
        address[] memory s = _seats(1);
        _commitVote(s[0], 1, 10_000);
        (,,,, bytes32 c1) = jury.seatOf(id, 1, s[0]); bytes32 c2 = jury.commitmentOf(id, 1, s[0], 0, bytes32(uint256(2)));
        bytes memory sig2 = _sign(s[0], 1, c2);
        vm.prank(reporter); jury.reportEquivocation(id, 1, s[0], c1, "", c2, sig2);
        (uint128 st,,) = jury.jurors(s[0]); assertEq(st, 0);
    }

    function test_equivocation_cannot_be_framed_without_the_jurors_own_signature() public {
        _open(); _drawVrf(1, 777);
        address[] memory s = _seats(1);
        bytes32 c1 = jury.commitmentOf(id, 1, s[0], 10_000, bytes32(uint256(1))); bytes32 c2 = jury.commitmentOf(id, 1, s[0], 0, bytes32(uint256(2)));
        (uint8 v, bytes32 r, bytes32 sg) = vm.sign(0xBAD, jury.commitDigest(id, 1, s[0], c2));
        bytes memory good1 = _sign(s[0], 1, c1);
        vm.prank(reporter); vm.expectRevert(JuryArbiter.BadProof.selector); jury.reportEquivocation(id, 1, s[0], c1, good1, c2, abi.encodePacked(r, sg, v));
        vm.prank(reporter); vm.expectRevert(JuryArbiter.BadProof.selector); jury.reportEquivocation(id, 1, s[0], c1, good1, c1, good1);   // same commitment twice is not a conflict
        (uint128 st,,) = jury.jurors(s[0]); assertEq(st, MIN);
    }

    function test_a_bribed_minority_cannot_move_the_median() public {
        _round1(_v(0, 0, 10_000, 10_000, 10_000));                                  // two of five sold their vote for "poster wins"
        (,,,,, uint16 out,) = jury.roundOf(id, 1); assertEq(out, 10_000);
    }

    function test_a_bribed_majority_wins_round_one_but_a_fresh_panel_can_reverse_it_and_the_bond_comes_back() public {
        _round1(_v(0, 0, 0, 10_000, 10_000));                                       // three of five took the bribe
        (,,,,, uint16 o1,) = jury.roundOf(id, 1); assertEq(o1, 0);
        uint256 p0 = tok.balanceOf(worker);
        vm.prank(worker); jury.appeal(id);
        jury.startDraw(id); rnd.deliver(2, 4242);
        address[] memory s1 = _seats(1); address[] memory s2 = _seats(2);
        assertEq(s2.length, 7);
        for (uint256 i; i < s2.length; i++) for (uint256 k; k < s1.length; k++) assertTrue(s2[i] != s1[k], "appeal panel is a fresh set");
        uint16[] memory v = _v7(10_000); _commitAll7(2, v);
        vm.warp(block.timestamp + 2 hours); _revealAll7(2, v);
        vm.warp(block.timestamp + 2 hours); jury.settleRound(id);
        jury.finalize(id);
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Paid));
        assertEq(jury.credit(worker), APPEAL, "appeal changed the outcome, bond refunded");
        assertEq(tok.balanceOf(worker) - p0, R - APPEAL, "worker paid the reward and put up the bond");
        _solvent();
    }
    function _commitAll7(uint8 round, uint16[] memory v) internal { address[] memory s = _seats(round); for (uint256 i; i < s.length; i++) _commitVote(s[i], round, v[i]); }
    function _revealAll7(uint8 round, uint16[] memory v) internal { address[] memory s = _seats(round); for (uint256 i; i < s.length; i++) _revealVote(s[i], round, v[i]); }

    /// gas of the random-word callback for the largest panel (7 seats, the appeal round): the wrapper's callback gas limit must exceed this plus the wrapper's own overhead
    function test_gas_of_the_round_two_draw_callback() public {
        _round1(_v(10_000, 10_000, 10_000, 0, 0));
        vm.prank(poster); jury.appeal(id);
        jury.startDraw(id);
        uint256 g = gasleft(); rnd.deliver(2, 4242); uint256 used = g - gasleft();
        emit log_named_uint("round 2 callback gas (7 seats, pool 14)", used);
        assertLt(used, 1_000_000);
    }

    function test_a_failed_appeal_forfeits_the_bond_to_the_appeal_panel() public {
        _round1(_v(10_000, 10_000, 10_000, 10_000, 10_000));
        vm.prank(poster); jury.appeal(id);
        jury.startDraw(id); rnd.deliver(2, 99);
        uint16[] memory v = _v7(10_000); _commitAll7(2, v);
        vm.warp(block.timestamp + 2 hours); _revealAll7(2, v);
        vm.warp(block.timestamp + 2 hours); jury.settleRound(id); jury.finalize(id);
        assertEq(jury.credit(poster), 0);
        address[] memory s2 = _seats(2); assertEq(jury.credit(s2[0]), APPEAL / 7);
    }

    function test_only_the_parties_appeal_once_and_only_in_time() public {
        _round1(_v(10_000, 10_000, 10_000, 10_000, 10_000));
        vm.prank(address(0x1234)); vm.expectRevert(JuryArbiter.NotParty.selector); jury.appeal(id);
        vm.prank(poster); jury.appeal(id);
        vm.prank(worker); vm.expectRevert(JuryArbiter.BadPhase.selector); jury.appeal(id);
    }
    function test_appeal_window_closes() public {
        _round1(_v(10_000, 10_000, 10_000, 10_000, 10_000));
        vm.warp(block.timestamp + 6 hours);
        vm.prank(poster); vm.expectRevert(JuryArbiter.TooLate.selector); jury.appeal(id);
    }

    // ---------------------------------------------------------------- panel rules
    function testFuzz_poster_worker_and_team_members_are_never_drawn(uint256 word) public {
        // the worker is a team contract with two members who are also bonded jurors; the poster bonds too
        address a = juror(1); address b = juror(2);
        address[] memory mem = new address[](2); mem[0] = a; mem[1] = b; uint16[] memory sh = new uint16[](2); sh[0] = 5000; sh[1] = 5000;
        SplitWorker team = new SplitWorker(m, mem, sh);
        for (uint256 q; q < mem.length; q++) { vm.prank(mem[q]); team.join(); }
        _bond(poster, MIN);
        vm.prank(poster); bytes32 jid = m.post(_terms());
        vm.prank(a); team.accept(jid, 0); vm.prank(a); team.deliver(jid, bytes32(uint256(1)));
        vm.prank(poster); m.reject(jid, bytes32(uint256(2))); vm.prank(b); team.dispute(jid);
        id = jid; _open(); _drawVrf(1, word);
        address[] memory s = _seats(1); assertEq(s.length, 5);
        for (uint256 i; i < s.length; i++) assertTrue(s[i] != a && s[i] != b && s[i] != poster && s[i] != address(team));
    }

    function test_a_case_that_cannot_finish_inside_the_ruling_window_does_not_open() public {
        I.Terms memory t = _terms(); t.rulingWindow = 1 hours;
        vm.prank(poster); bytes32 jid = m.post(t);
        vm.prank(worker); m.accept(jid, 0); vm.prank(worker); m.deliver(jid, bytes32(uint256(1)));
        vm.prank(poster); m.reject(jid, bytes32(uint256(2))); vm.prank(worker); m.dispute(jid);
        vm.expectRevert(JuryArbiter.WindowTooShort.selector); jury.openCase(jid);
        vm.warp(block.timestamp + 1 hours); m.settleLapsedRuling(jid);                               // the market's own lapse still pays
        assertEq(uint8(m.statusOf(jid)), uint8(I.Status.Rejected));
    }

    function test_below_quorum_ends_the_case_and_the_market_lapse_applies() public {
        _open(); _drawVrf(1, 777);
        uint16[] memory v = _v(10_000, 10_000, 0, 0, 0); _commitAll(1, v);
        vm.warp(block.timestamp + 2 hours); _revealAll(1, v, 2);                                    // only two reveal
        vm.warp(block.timestamp + 2 hours); jury.settleRound(id);
        (uint8 ph,,,,,,) = jury.roundOf(id, 1); assertEq(ph, 3);
        vm.expectRevert(JuryArbiter.NotOpen.selector); jury.finalize(id);
        (,,bool done,,,,) = jury.cases(id); assertTrue(done);
        vm.warp(block.timestamp + 3 days); uint256 w0 = tok.balanceOf(worker); m.settleLapsedRuling(id);
        assertEq(tok.balanceOf(worker) - w0, R / 2, "lapse pays the worker half");
    }

    // ---------------------------------------------------------------- randomness
    function test_only_the_configured_source_may_deliver_a_word() public {
        _open(); jury.startDraw(id);
        vm.expectRevert(JuryArbiter.OnlySource.selector); jury.fulfillRandomness(1, 5);
    }
    function test_a_stale_or_repeated_word_is_ignored_without_reverting_the_source() public {
        _open(); jury.startDraw(id); rnd.deliver(1, 777);
        address[] memory s = _seats(1); rnd.deliver(1, 123);                                         // replay
        address[] memory s2 = _seats(1); assertEq(s[0], s2[0]);
        rnd.deliver(99, 1);                                                                          // unknown id
    }
    function test_weak_fallback_needs_the_timeout_and_is_flagged_weak() public {
        _open(); jury.startDraw(id);
        vm.expectRevert(JuryArbiter.TooEarly.selector); jury.startWeakDraw(id);                      // the source still has time
        vm.warp(block.timestamp + 1 hours); jury.startWeakDraw(id);
        vm.expectRevert(JuryArbiter.TooEarly.selector); jury.pinWeakDraw(id);
        vm.roll(block.number + 6); jury.pinWeakDraw(id);
        (uint8 ph, bool weak,,,,,) = jury.roundOf(id, 1); assertEq(ph, 2); assertTrue(weak);
    }
    function test_a_late_vrf_word_cannot_override_a_weak_draw() public {
        _open(); jury.startDraw(id); vm.warp(block.timestamp + 1 hours); jury.startWeakDraw(id);
        rnd.deliver(1, 55);                                                                          // ignored: this round is on the weak path now
        (uint8 ph,,,,,,) = jury.roundOf(id, 1); assertEq(ph, 1);
    }
    function test_weak_hash_expires_and_can_be_restarted() public {
        _open(); jury.startDraw(id); vm.warp(block.timestamp + 1 hours); jury.startWeakDraw(id);
        vm.roll(block.number + 300); vm.expectRevert(JuryArbiter.TooLate.selector); jury.pinWeakDraw(id);
        jury.startWeakDraw(id); vm.roll(block.number + 6); jury.pinWeakDraw(id);
        (uint8 ph,,,,,,) = jury.roundOf(id, 1); assertEq(ph, 2);
    }
    function test_a_draw_that_cannot_fill_the_panel_fails_and_can_be_retried() public {
        // a market with a thin pool: deploy a second arbiter that nobody has bonded into
        JuryArbiter.Config memory c = JuryArbiter.Config({bondToken: address(tok), randomSource: address(rnd), sink: sink, minStake: MIN, missedSlash: MISS, caseFee: 0, appealBond: 0,
            seats1: 5, quorum1: 3, seats2: 7, quorum2: 5, commitWindow: 2 hours, revealWindow: 2 hours, appealWindow: 6 hours, randomTimeout: 1 hours, weakWindow: 1 hours});
        JuryArbiter thin = new JuryArbiter(m, c);
        I.Terms memory t = _terms(); t.arbiter = address(thin);
        vm.prank(poster); bytes32 jid = m.post(t);
        vm.prank(worker); m.accept(jid, 0); vm.prank(worker); m.deliver(jid, bytes32(uint256(1)));
        vm.prank(poster); m.reject(jid, bytes32(uint256(2))); vm.prank(worker); m.dispute(jid);
        thin.openCase(jid);
        vm.expectRevert(JuryArbiter.PoolTooSmall.selector); thin.startDraw(jid);                     // refused before anything is requested or paid
        (uint8 ph,,,,,,) = thin.roundOf(jid, 1); assertEq(ph, 0);
    }

    // ---------------------------------------------------------------- bonds
    function test_unstake_waits_out_the_delay_and_a_juror_in_the_delay_is_not_drawn() public {
        address j = juror(1);
        vm.prank(j); jury.requestUnstake();
        vm.prank(j); vm.expectRevert(JuryArbiter.StillLocked.selector); jury.withdrawStake();
        _open(); _drawVrf(1, 1234);
        address[] memory s = _seats(1); for (uint256 i; i < s.length; i++) assertTrue(s[i] != j);
        vm.warp(block.timestamp + 45 days); uint256 b0 = tok.balanceOf(j);
        vm.prank(j); jury.withdrawStake(); assertEq(tok.balanceOf(j) - b0, MIN);
    }
    function test_below_the_minimum_stake_a_juror_is_not_in_the_pool() public {
        address small = address(0x5111); _bond(small, MIN - 1);
        _open(); _drawVrf(1, 31337);
        address[] memory s = _seats(1); for (uint256 i; i < s.length; i++) assertTrue(s[i] != small);
    }
    function test_a_non_seated_account_cannot_commit_or_reveal() public {
        _open(); _drawVrf(1, 777);
        vm.prank(address(0x99)); vm.expectRevert(JuryArbiter.NotSeated.selector); jury.commit(id, bytes32(uint256(1)));
    }
    function test_credit_can_be_withdrawn_once() public {
        _round1(_v(10_000, 10_000, 10_000, 10_000, 10_000));
        address[] memory s = _seats(1); uint256 c = jury.credit(s[0]); assertGt(c, 0);
        vm.prank(s[0]); jury.withdrawCredit(s[0]); assertEq(tok.balanceOf(s[0]), c);
        vm.prank(s[0]); vm.expectRevert(JuryArbiter.NothingToPay.selector); jury.withdrawCredit(s[0]);
    }

    // ---------------------------------------------------------------- boundaries and accounting
    function test_a_vote_above_10000_cannot_be_revealed() public {
        _open(); _drawVrf(1, 777);
        address[] memory s = _seats(1);
        bytes32 cm = jury.commitmentOf(id, 1, s[0], 10_001, bytes32(uint256(5))); vm.prank(s[0]); jury.commit(id, cm);
        vm.warp(block.timestamp + 2 hours);
        vm.prank(s[0]); vm.expectRevert(JuryArbiter.BadReveal.selector); jury.reveal(id, 10_001, bytes32(uint256(5)));
    }
    function test_a_juror_cannot_reveal_twice_or_after_the_window() public {
        _open(); _drawVrf(1, 777);
        address[] memory s = _seats(1); _commitVote(s[0], 1, 10_000); _commitVote(s[1], 1, 10_000);
        vm.warp(block.timestamp + 2 hours); _revealVote(s[0], 1, 10_000);
        vm.prank(s[0]); vm.expectRevert(JuryArbiter.NotSeated.selector); jury.reveal(id, 10_000, _salt(s[0], 1));
        vm.warp(block.timestamp + 2 hours);
        vm.prank(s[1]); vm.expectRevert(JuryArbiter.TooLate.selector); jury.reveal(id, 10_000, _salt(s[1], 1));
    }
    function test_commits_close_at_the_commit_end() public {
        _open(); _drawVrf(1, 777);
        address[] memory s = _seats(1); vm.warp(block.timestamp + 2 hours);
        bytes32 cm = jury.commitmentOf(id, 1, s[0], 0, bytes32(uint256(1)));
        vm.prank(s[0]); vm.expectRevert(JuryArbiter.TooLate.selector); jury.commit(id, cm);
    }
    function test_a_voided_juror_cannot_reveal() public {
        _open(); _drawVrf(1, 777);
        address[] memory s = _seats(1); _commitVote(s[0], 1, 10_000);
        (,,,, bytes32 c1) = jury.seatOf(id, 1, s[0]); bytes32 c2 = jury.commitmentOf(id, 1, s[0], 0, bytes32(uint256(2)));
        bytes memory sig2 = _sign(s[0], 1, c2); jury.reportEquivocation(id, 1, s[0], c1, "", c2, sig2);
        vm.warp(block.timestamp + 2 hours);
        vm.prank(s[0]); vm.expectRevert(JuryArbiter.NotSeated.selector); jury.reveal(id, 10_000, _salt(s[0], 1));
    }
    function test_a_malleated_signature_is_not_accepted_as_evidence() public {
        _open(); _drawVrf(1, 777);
        address[] memory s = _seats(1);
        bytes32 c1 = jury.commitmentOf(id, 1, s[0], 10_000, bytes32(uint256(1))); bytes32 c2 = jury.commitmentOf(id, 1, s[0], 0, bytes32(uint256(2)));
        (uint8 v, bytes32 r, bytes32 sg) = vm.sign(_pkOf(s[0]), jury.commitDigest(id, 1, s[0], c2));
        bytes32 hi = bytes32(0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141 - uint256(sg));   // the other valid s
        bytes memory mal = abi.encodePacked(r, hi, v == 27 ? uint8(28) : uint8(27));
        bytes memory good1 = _sign(s[0], 1, c1);
        vm.prank(reporter); vm.expectRevert(JuryArbiter.BadProof.selector); jury.reportEquivocation(id, 1, s[0], c1, good1, c2, mal);
    }
    function test_an_appeal_that_moves_the_outcome_by_exactly_the_tolerance_does_not_refund() public {
        _round1(_v(5_000, 5_000, 5_000, 5_000, 5_000));
        vm.prank(poster); jury.appeal(id);
        jury.startDraw(id); rnd.deliver(2, 99);
        uint16[] memory v = _v7(5_500); _commitAll7(2, v);                                          // |5500 - 5000| == 500
        vm.warp(block.timestamp + 2 hours); _revealAll7(2, v);
        vm.warp(block.timestamp + 2 hours); jury.settleRound(id); jury.finalize(id);
        assertEq(jury.credit(poster), 0, "exactly at the tolerance counts as upheld");
    }
    function test_an_appeal_one_over_the_tolerance_refunds() public {
        _round1(_v(5_000, 5_000, 5_000, 5_000, 5_000));
        vm.prank(poster); jury.appeal(id);
        jury.startDraw(id); rnd.deliver(2, 99);
        uint16[] memory v = _v7(5_501); _commitAll7(2, v);
        vm.warp(block.timestamp + 2 hours); _revealAll7(2, v);
        vm.warp(block.timestamp + 2 hours); jury.settleRound(id); jury.finalize(id);
        assertEq(jury.credit(poster), APPEAL);
    }
    function test_settle_round_waits_for_the_reveal_end() public {
        _open(); _drawVrf(1, 777); uint16[] memory v = _v(1, 1, 1, 1, 1); _commitAll(1, v);
        vm.warp(block.timestamp + 2 hours); _revealAll(1, v, 99);
        vm.expectRevert(JuryArbiter.TooEarly.selector); jury.settleRound(id);
    }
    function test_the_arbiter_holds_exactly_stakes_plus_credits_after_a_full_case_with_an_appeal() public {
        _round1(_v(0, 0, 0, 10_000, 10_000));
        vm.prank(worker); jury.appeal(id);
        jury.startDraw(id); rnd.deliver(2, 4242);
        uint16[] memory v = _v7(10_000); _commitAll7(2, v);
        vm.warp(block.timestamp + 2 hours); _revealAll7(2, v);
        vm.warp(block.timestamp + 2 hours); jury.settleRound(id); jury.finalize(id);
        uint256 sum = jury.credit(sink) + jury.credit(worker) + jury.credit(poster) + jury.credit(address(this));
        for (uint256 i = 1; i <= NJ; i++) { (uint128 st,,) = jury.jurors(juror(i)); sum += st + jury.credit(juror(i)); }
        assertEq(tok.balanceOf(address(jury)), sum, "no money created or lost inside the arbiter");
    }

    // ---- second-pass fixes (ApeBucket report, 26 Dec)
    function test_a_round_two_that_misses_quorum_gives_the_appeal_bond_back() public {
        _round1(_v(10_000, 10_000, 10_000, 10_000, 10_000));
        vm.prank(poster); jury.appeal(id);
        jury.startDraw(id); rnd.deliver(2, 99);
        uint16[] memory v = _v7(10_000); _commitAll7(2, v);
        vm.warp(block.timestamp + 2 hours);
        address[] memory s2 = _seats(2);
        for (uint256 i; i < 4; i++) _revealVote(s2[i], 2, v[i]);                                   // quorum2 is 5, only 4 reveal
        vm.warp(block.timestamp + 2 hours); jury.settleRound(id);
        (,,bool done,,,,) = jury.cases(id); assertTrue(done);
        assertEq(jury.credit(poster), APPEAL, "the appellant gets the bond back");
    }

    function test_a_juror_slashed_to_zero_while_leaving_can_still_clear_the_lock_and_bond_again() public {
        _open(); _drawVrf(1, 777);
        address[] memory s = _seats(1);
        vm.prank(s[0]); jury.requestUnstake();
        bytes32 c1 = jury.commitmentOf(id, 1, s[0], 10_000, bytes32(uint256(1))); bytes32 c2 = jury.commitmentOf(id, 1, s[0], 0, bytes32(uint256(2)));
        vm.prank(reporter); jury.reportEquivocation(id, 1, s[0], c1, _sign(s[0], 1, c1), c2, _sign(s[0], 1, c2));
        vm.warp(block.timestamp + 5 hours); jury.settleRound(id);                                   // the round must end before a seated juror can leave
        vm.warp(block.timestamp + 46 days);
        vm.prank(s[0]); jury.withdrawStake();                                                       // nothing to pay out, but the lock clears
        _bond(s[0], MIN);                                                                           // and the juror can come back
        (uint128 st,,) = jury.jurors(s[0]); assertEq(st, MIN);
    }

    function test_a_voided_jurors_reveal_no_longer_counts_toward_quorum() public {
        _open(); _drawVrf(1, 777);
        uint16[] memory v = _v(0, 10_000, 10_000, 65_535, 65_535); _commitAll(1, v);                // three commit and reveal: quorum is 3
        vm.warp(block.timestamp + 2 hours); _revealAll(1, v, 99);
        address[] memory s = _seats(1);
        bytes32 c1 = jury.commitmentOf(id, 1, s[0], 0, _salt(s[0], 1)); bytes32 c2 = jury.commitmentOf(id, 1, s[0], 10_000, bytes32(uint256(9)));
        vm.prank(reporter); jury.reportEquivocation(id, 1, s[0], c1, "", c2, _sign(s[0], 1, c2));   // one of the three signed two votes
        vm.warp(block.timestamp + 2 hours); jury.settleRound(id);
        (uint8 ph,,,,,,) = jury.roundOf(id, 1); assertEq(ph, 3, "only two honest reveals: no ruling from this round");
    }

    // M4: jurors who leave are removed from the pool, so many exits cannot make draws fail
    function test_leaving_jurors_do_not_dilute_the_pool() public {
        for (uint256 i = 100; i < 160; i++) { address a = vm.addr(0x1000 + i); _bond(a, MIN); vm.prank(a); jury.requestUnstake(); }
        assertEq(jury.poolLength(), NJ, "only active jurors stay in the pool");
        _open(); _drawVrf(1, 777);
        assertEq(_seats(1).length, 5);
    }
    // M5: a juror who joins after the draw was requested is never seated by it
    function test_a_juror_bonded_after_the_request_is_not_drawable() public {
        _open(); jury.startDraw(id);
        vm.roll(block.number + 1);
        for (uint256 i = 200; i < 240; i++) _bond(vm.addr(0x1000 + i), MIN);
        rnd.deliver(1, 777);
        address[] memory s = _seats(1);
        for (uint256 i; i < s.length; i++) assertTrue(jury.activeBlock(s[i]) < block.number, "seated juror was already bonded at the request");
    }
    // L3: a juror cannot report itself to collect half of its own slash
    function test_an_equivocator_cannot_report_itself() public {
        _open(); _drawVrf(1, 777);
        address[] memory s = _seats(1);
        bytes32 c1 = jury.commitmentOf(id, 1, s[0], 10_000, bytes32(uint256(1))); bytes32 c2 = jury.commitmentOf(id, 1, s[0], 0, bytes32(uint256(2)));
        bytes memory g1 = _sign(s[0], 1, c1); bytes memory g2 = _sign(s[0], 1, c2);
        vm.prank(s[0]); vm.expectRevert(JuryArbiter.BadProof.selector); jury.reportEquivocation(id, 1, s[0], c1, g1, c2, g2);
    }
    // L2: a random word that arrives too late to finish inside the ruling window is not used
    function test_a_late_random_word_does_not_pin_a_panel() public {
        _open(); jury.startDraw(id);
        vm.warp(block.timestamp + 3 days - 1 hours);
        rnd.deliver(1, 777);
        (uint8 ph,,,,,,) = jury.roundOf(id, 1); assertEq(ph, 0, "no panel; the market lapse applies");
    }

    // J3: an equivocation from an earlier stake period cannot slash stake bonded after a full exit
    function test_an_old_equivocation_cannot_slash_stake_bonded_after_a_full_exit() public {
        _open(); _drawVrf(1, 777);
        address[] memory s = _seats(1);
        bytes32 c1 = jury.commitmentOf(id, 1, s[0], 10_000, bytes32(uint256(1))); bytes32 c2 = jury.commitmentOf(id, 1, s[0], 0, bytes32(uint256(2)));
        bytes memory g1 = _sign(s[0], 1, c1); bytes memory g2 = _sign(s[0], 1, c2);
        vm.prank(s[0]); jury.requestUnstake(); vm.warp(block.timestamp + 5 hours); jury.settleRound(id); vm.warp(block.timestamp + 46 days);
        vm.prank(s[0]); jury.withdrawStake(); _bond(s[0], 10 * MIN);
        vm.prank(reporter); vm.expectRevert(JuryArbiter.BadProof.selector); jury.reportEquivocation(id, 1, s[0], c1, g1, c2, g2);
        (uint128 st,,) = jury.jurors(s[0]); assertEq(st, 10 * MIN);
    }

    // ---- third/fifth pass jury design fixes
    // JF6: a case whose panel can no longer be drawn gives the case fee back to the opener
    function test_a_case_that_can_no_longer_be_drawn_refunds_the_opener() public {
        _open(); jury.startDraw(id);
        vm.expectRevert(JuryArbiter.NotStuck.selector); jury.closeStuckCase(id);                    // plenty of time left
        vm.warp(1_800_000_000 + 3 days - 1 hours);
        jury.closeStuckCase(id);
        assertEq(jury.credit(address(this)), FEE, "the opener gets the case fee back");
    }
    // A2: an appeal needs a pool big enough for a fresh larger panel
    function test_an_appeal_is_refused_when_the_pool_cannot_seat_a_fresh_panel() public {
        _round1(_v(10_000, 10_000, 10_000, 10_000, 10_000));
        address[] memory s1 = _seats(1);
        uint256 left = 14;
        for (uint256 i = 1; i <= NJ && left >= 12; i++) { address a = juror(i); bool seated; for (uint256 k; k < s1.length; k++) if (s1[k] == a) seated = true; if (!seated) { vm.prank(a); jury.requestUnstake(); left--; } }
        assertLt(jury.poolLength(), 12);
        vm.prank(poster); vm.expectRevert(JuryArbiter.PoolTooSmall.selector); jury.appeal(id);
    }
    // A2: an appeal that can no longer be heard falls back to the round-1 outcome and returns the bond
    function test_an_appeal_that_cannot_be_heard_falls_back_to_the_first_outcome() public {
        _round1(_v(10_000, 10_000, 10_000, 10_000, 10_000));
        vm.prank(poster); jury.appeal(id); jury.startDraw(id);
        vm.warp(1_800_000_000 + 3 days - 1 hours);
        uint256 w0 = tok.balanceOf(worker);
        jury.closeStuckCase(id);
        assertEq(jury.credit(poster), APPEAL, "appeal bond back");
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Paid), "the first outcome stands");
        assertGt(tok.balanceOf(worker), w0);
    }
    // B1: sybils bonded after round 1 was drawn cannot sit on the appeal panel
    function test_sybils_bonded_after_round_one_cannot_sit_on_the_appeal_panel() public {
        uint256 b1 = block.number;
        _round1(_v(10_000, 10_000, 10_000, 10_000, 10_000));
        vm.roll(b1 + 10);
        for (uint256 i = 300; i < 340; i++) _bond(vm.addr(0x1000 + i), MIN);
        vm.prank(poster); jury.appeal(id); jury.startDraw(id); rnd.deliver(2, 4242);
        address[] memory s2 = _seats(2);
        assertEq(s2.length, 7);
        for (uint256 i; i < s2.length; i++) assertLe(jury.activeBlock(s2[i]), b1, "only jurors bonded before the case was drawn");
    }
    // B2: a seated juror cannot withdraw before the round settles, so the missed slash always lands
    function test_a_seated_juror_cannot_withdraw_before_the_round_settles() public {
        _open(); _drawVrf(1, 777);
        address[] memory s = _seats(1);
        vm.prank(s[0]); jury.requestUnstake();
        vm.warp(block.timestamp + 46 days);
        vm.prank(s[0]); vm.expectRevert(JuryArbiter.StillLocked.selector); jury.withdrawStake();
        jury.settleRound(id);                                                                       // nobody voted: below quorum, everyone slashed
        vm.prank(s[0]); jury.withdrawStake();
        assertEq(tok.balanceOf(s[0]), MIN - MISS, "the slash landed before the exit");
    }
    // JF1: one stake cannot back more seats than it can pay for
    function test_a_slashed_juror_cannot_vote() public {
        _open(); _drawVrf(1, 777);
        address[] memory s = _seats(1);
        bytes32 c1 = jury.commitmentOf(id, 1, s[1], 10_000, bytes32(uint256(1))); bytes32 c2 = jury.commitmentOf(id, 1, s[1], 0, bytes32(uint256(2)));
        bytes memory g1 = _sign(s[1], 1, c1); bytes memory g2 = _sign(s[1], 1, c2);
        vm.prank(reporter); jury.reportEquivocation(id, 1, s[1], c1, g1, c2, g2);                  // stake is now zero
        vm.prank(s[1]); vm.expectRevert(); jury.commit(id, c1);
    }
    // JF4: a fee-on-transfer bond token is refused instead of recorded at face value
    function test_a_fee_on_transfer_bond_token_is_refused() public {
        tok.setFee(1000);
        address a = vm.addr(0x9999); tok.mint(a, 1e9); vm.prank(a); tok.approve(address(jury), type(uint256).max);
        vm.prank(a); vm.expectRevert(JuryArbiter.TransferFailed.selector); jury.bond(MIN);
    }

    // JF5 and stale words: a failed paid draw makes the next one wait, doubling each time; a replaced request cannot deliver
    function test_failed_paid_draws_wait_longer_each_time_and_a_replaced_word_is_ignored() public {
        for (uint256 i = 1; i <= 10; i++) { vm.prank(juror(i)); jury.requestUnstake(); }            // four real jurors left
        _bond(poster, MIN); _bond(worker, MIN);                                                      // two more in the pool who can never sit on this case
        _open(); jury.startDraw(id);                                                                 // request 1
        rnd.deliver(1, 777);                                                                         // four can sit, five are needed: the draw fails
        (uint8 ph,,,,,,) = jury.roundOf(id, 1); assertEq(ph, 0);
        vm.expectRevert(JuryArbiter.TooEarly.selector); jury.startDraw(id);                          // no immediate retry
        vm.warp(block.timestamp + 5 minutes); jury.startDraw(id);                                    // request 2
        rnd.deliver(1, 777);                                                                         // the first request was replaced: ignored
        (ph,,,,,,) = jury.roundOf(id, 1); assertEq(ph, 1, "still waiting for request 2");
        rnd.deliver(2, 777);                                                                         // fails again
        vm.warp(block.timestamp + 5 minutes); vm.expectRevert(JuryArbiter.TooEarly.selector); jury.startDraw(id);   // the second wait is ten minutes
        vm.warp(block.timestamp + 5 minutes); jury.startDraw(id);                                    // now allowed
    }
    // the case opener and the sink do not sit on the panel they opened
    function test_the_opener_does_not_sit_on_its_own_case() public {
        for (uint256 i = 1; i <= 9; i++) { vm.prank(juror(i)); jury.requestUnstake(); }              // pool of five real jurors
        _bond(address(this), MIN);                                                                   // the opener bonds too: six in the pool, seats are five
        _open(); _drawVrf(1, 777);
        address[] memory s = _seats(1); assertEq(s.length, 5);
        for (uint256 i; i < s.length; i++) assertTrue(s[i] != address(this), "the opener never judges its own case");
    }
    // config: every bad value is a named error
    function _cfg() internal view returns (JuryArbiter.Config memory c) {
        c = JuryArbiter.Config({bondToken: address(tok), randomSource: address(rnd), sink: sink, minStake: MIN, missedSlash: MISS, caseFee: FEE, appealBond: APPEAL,
            seats1: 5, quorum1: 3, seats2: 7, quorum2: 5, commitWindow: 2 hours, revealWindow: 2 hours, appealWindow: 6 hours, randomTimeout: 1 hours, weakWindow: 1 hours});
    }
    function _jc(address market_, JuryArbiter.Config memory c) internal pure returns (bytes memory) { return abi.encodePacked(type(JuryArbiter).creationCode, abi.encode(market_, c)); }
    function _bad(JuryArbiter.Config memory c) internal { _expectCreateRevert(_jc(address(m), c), JuryArbiter.BadConfig.selector); }
    function test_bad_jury_configs_are_refused_with_a_named_error() public {
        JuryArbiter.Config memory c;
        c = _cfg(); c.missedSlash = 0;                       _bad(c);   // a missed reveal must cost something
        c = _cfg(); c.missedSlash = MIN + 1;                 _bad(c);   // more than the minimum stake
        c = _cfg(); c.minStake = 0;                          _bad(c);
        c = _cfg(); c.minStake = uint256(type(uint128).max) + 1; _bad(c);
        c = _cfg(); c.sink = address(0);                     _bad(c);
        c = _cfg(); c.sink = address(m);                     _bad(c);
        c = _cfg(); c.sink = address(tok);                   _bad(c);
        c = _cfg(); c.bondToken = address(0xABCD);           _bad(c);   // no code
        c = _cfg(); c.seats1 = 2;                            _bad(c);
        c = _cfg(); c.seats2 = c.seats1;                     _bad(c);   // the appeal panel must be larger
        c = _cfg(); c.quorum1 = 5;                           _bad(c);   // everyone is needed: one absent juror kills the round
        c = _cfg(); c.quorum1 = 2;                           _bad(c);   // not a majority
        c = _cfg(); c.quorum2 = 7;                           _bad(c);
        c = _cfg(); c.seats2 = 40;                           _bad(c);
        c = _cfg(); c.commitWindow = 1 minutes;              _bad(c);
        c = _cfg(); c.appealWindow = 8 days;                 _bad(c);
        c = _cfg(); c.randomTimeout = 0;                     _bad(c);   // with a source, the weak fallback must wait for it
        c = _cfg(); c.commitWindow = 7 days; c.revealWindow = 7 days; c.randomTimeout = 7 days; _bad(c);   // the case could never fit a ruling window
        _expectCreateRevert(_jc(address(0), _cfg()), JuryArbiter.BadConfig.selector);                       // no market
        c = _cfg(); c.randomSource = address(0); c.randomTimeout = 0; new JuryArbiter(m, c);               // no source: a zero timeout is fine
        c = _cfg(); new JuryArbiter(m, c);                                                                  // the good one deploys
    }
    // a juror that is an EIP-7702 delegated account (code 0xef0100 + address) still signs with its own key
    function test_a_delegated_account_juror_commits_with_its_own_key() public {
        MockRandom r2 = new MockRandom(); JuryArbiter j2 = new JuryArbiter(m, _cfgWith(address(r2))); r2.setArbiter(j2);
        Wallet1271 impl = new Wallet1271(address(0));
        address[5] memory js;
        for (uint256 i; i < 5; i++) {
            js[i] = vm.addr(0x3000 + i); tok.mint(js[i], MIN);
            vm.prank(js[i]); tok.approve(address(j2), type(uint256).max); vm.prank(js[i]); j2.bond(MIN);
            vm.etch(js[i], abi.encodePacked(hex"ef0100", address(impl)));                                   // delegate after bonding
        }
        tok.approve(address(j2), type(uint256).max);
        I.Terms memory t = _terms(); t.arbiter = address(j2);
        vm.prank(poster); bytes32 jid = m.post(t);
        vm.prank(worker); m.accept(jid, 0); vm.prank(worker); m.deliver(jid, bytes32(uint256(1)));
        vm.prank(poster); m.reject(jid, bytes32(uint256(2))); vm.prank(worker); m.dispute(jid);
        j2.openCase(jid); j2.startDraw(jid); r2.deliver(1, 5);
        (,,,,,, address[] memory seats) = j2.roundOf(jid, 1); assertEq(seats.length, 5);
        address a = seats[0]; uint256 key; for (uint256 i; i < 5; i++) if (js[i] == a) key = 0x3000 + i;
        bytes32 c1 = bytes32(uint256(11));
        j2.commitFor(jid, a, c1, _sig(key, j2.commitDigest(jid, 1, a, c1)));
        (, , , , bytes32 stored) = j2.seatOf(jid, 1, a); assertEq(stored, c1);
    }
    // JF7: a contract wallet can commit by signature and is slashed for double-signing like anyone else
    function test_a_contract_wallet_juror_commits_by_signature_and_is_slashed_for_signing_twice() public {
        MockRandom r2 = new MockRandom(); JuryArbiter j2 = new JuryArbiter(m, _cfgWith(address(r2))); r2.setArbiter(j2);
        Wallet1271[5] memory w5;
        for (uint256 i; i < 5; i++) { w5[i] = new Wallet1271(vm.addr(0x2000 + i)); tok.mint(address(w5[i]), MIN); w5[i].bondIn(j2, tok, MIN); }
        tok.approve(address(j2), type(uint256).max);
        I.Terms memory t = _terms(); t.arbiter = address(j2);
        vm.prank(poster); bytes32 jid = m.post(t);
        vm.prank(worker); m.accept(jid, 0); vm.prank(worker); m.deliver(jid, bytes32(uint256(1)));
        vm.prank(poster); m.reject(jid, bytes32(uint256(2))); vm.prank(worker); m.dispute(jid);
        j2.openCase(jid); j2.startDraw(jid); r2.deliver(1, 5);
        (,,,,,, address[] memory seats) = j2.roundOf(jid, 1); assertEq(seats.length, 5);
        // find the wallet that is seated first and the key that belongs to it
        address a = seats[0]; uint256 key; for (uint256 i; i < 5; i++) if (address(w5[i]) == a) key = 0x2000 + i;
        bytes32 c1 = bytes32(uint256(11)); bytes32 c2 = bytes32(uint256(22));
        bytes memory s1 = _sig(key, j2.commitDigest(jid, 1, a, c1)); bytes memory s2 = _sig(key, j2.commitDigest(jid, 1, a, c2));
        j2.commitFor(jid, a, c1, s1);                                                                // a contract wallet's signature is accepted
        (, , , , bytes32 stored) = j2.seatOf(jid, 1, a); assertEq(stored, c1);
        vm.prank(reporter); j2.reportEquivocation(jid, 1, a, c1, s1, c2, s2);
        (uint128 stake,,) = j2.jurors(a); assertEq(stake, 0, "signing twice cost the whole stake");
        vm.expectRevert(JuryArbiter.BadProof.selector); j2.commitFor(jid, seats[1], c1, s1);         // a signature for another juror proves nothing
    }
    function _cfgWith(address source) internal view returns (JuryArbiter.Config memory c) { c = _cfg(); c.randomSource = source; }
    function _sig(uint256 key, bytes32 digest) internal pure returns (bytes memory) { (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest); return abi.encodePacked(r, s, v); }
}
