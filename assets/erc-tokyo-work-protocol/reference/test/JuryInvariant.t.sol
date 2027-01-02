// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {StdInvariant} from "forge-std/StdInvariant.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {JuryArbiter} from "../src/JuryArbiter.sol";
import {ITokyoWork as I} from "../src/ITokyoWork.sol";
import {MockToken} from "./Mocks.sol";
import {MockRandom} from "./JuryArbiter.t.sol";

/// @dev Random sequences against the jury: bonding, unstaking, cases, draws (random words), commits and reveals (some skipped), settling, appeals, finalizing, time.
///      Ghost flags record any breach of: panel exclusion, unique seats, disjoint rounds, slash bounds, one-time payout.
contract JuryHandler is Test {
    TokyoWork public m; MockToken public tok; JuryArbiter public jury; MockRandom public rnd;
    address public poster = address(0xA1); address public worker = address(0xB0B); address public sink = address(0xDEAD);
    uint256 public constant NJ = 12; uint256 constant MIN = 100e6; uint256 constant R = 100e6;
    bytes32[] public ids; mapping(bytes32 => uint256) public nextReq; mapping(bytes32 => uint256) public reqBase;
    bool public badExclusion; bool public badUnique; bool public badDisjoint; bool public badSlash; bool public badTwicePaid; bool public badStake;
    uint256 public totalBonded; mapping(address => uint256) public bondedBy; mapping(address => uint256) public stakeSeen;
    uint256 public finalized; uint256 public caseCount; uint256 public drawn; uint256 public settled; uint256 public appealed_; uint256 public slashedSeen;

    constructor(TokyoWork m_, MockToken t, JuryArbiter j, MockRandom r) { m = m_; tok = t; jury = j; rnd = r; }
    function actor(uint256 i) public pure returns (address) { return vm.addr(0x2000 + (i % NJ)); }
    function idsLen() external view returns (uint256) { return ids.length; }

    function bond(uint256 i, uint256 amt) external {
        address a = actor(i); amt = bound(amt, 1, 300e6); tok.mint(a, amt);
        vm.prank(a); tok.approve(address(jury), type(uint256).max); vm.prank(a); try jury.bond(amt) { bondedBy[a] += amt; totalBonded += amt; } catch {}
    }
    function unstake(uint256 i) external { if (i % 12 != 11) return; vm.prank(actor(i)); try jury.requestUnstake() {} catch {} }
    function withdrawStake(uint256 i) external { address a = actor(i); (uint128 s,,) = jury.jurors(a); vm.prank(a); try jury.withdrawStake() { if (s > bondedBy[a]) badStake = true; } catch {} }

    function newCase() external {
        if (ids.length >= 4) return;
        I.Terms memory t = I.Terms({token: address(tok), reward: R, bond: 0, deadline: uint64(vm.getBlockTimestamp() + 12 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 4 days,
            rejectBps: 0, rulingLapseBps: 5000, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: address(jury), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: bytes32(0), parent: bytes32(0)});
        tok.mint(poster, R); vm.prank(poster); tok.approve(address(m), type(uint256).max); vm.prank(poster); bytes32 id = m.post(t);
        vm.prank(worker); m.accept(id, 0); vm.prank(worker); m.deliver(id, bytes32(uint256(1)));
        vm.prank(poster); m.reject(id, bytes32(uint256(2))); vm.prank(worker); m.dispute(id);
        tok.mint(address(this), 1e9); tok.approve(address(jury), type(uint256).max);
        try jury.openCase(id) { ids.push(id); caseCount++; reqBase[id] = rnd.next(); } catch {}
    }
    function _id(uint256 k) internal view returns (bytes32) { return ids.length == 0 ? bytes32(0) : ids[k % ids.length]; }

    function draw(uint256 k, uint256 word) external {
        bytes32 id = _id(k); if (id == bytes32(0)) return;
        uint256 rid = rnd.next();
        try jury.startDraw(id) { try rnd.deliver(rid, word) { drawn++; _checkSeats(id); } catch {} } catch {}
    }
    function weakDraw(uint256 k) external { bytes32 id = _id(k); if (id == bytes32(0)) return; try jury.startWeakDraw(id) {} catch {} }
    function pinWeak(uint256 k) external { bytes32 id = _id(k); if (id == bytes32(0)) return; try jury.pinWeakDraw(id) { drawn++; _checkSeats(id); } catch {} }

    function _checkSeats(bytes32 id) internal {
        for (uint8 rd = 1; rd <= 2; rd++) {
            (,,,,,, address[] memory s) = jury.roundOf(id, rd);
            for (uint256 i; i < s.length; i++) {
                if (s[i] == poster || s[i] == worker) badExclusion = true;
                for (uint256 j = i + 1; j < s.length; j++) if (s[i] == s[j]) badUnique = true;
                if (rd == 2) { (bool seated1,,,,) = jury.seatOf(id, 1, s[i]); if (seated1) badDisjoint = true; }
            }
        }
    }
    function _vote(address a, bytes32 id, uint8 rd, uint16 bps) internal pure returns (bytes32 salt) { salt = keccak256(abi.encode("s", a, id, rd, bps)); }
    function commitSome(uint256 k, uint256 mask, uint256 votes) external {
        bytes32 id = _id(k); if (id == bytes32(0)) return;
        uint8 rd = _round(id); (,,,,,, address[] memory s) = jury.roundOf(id, rd);
        for (uint256 i; i < s.length; i++) if ((mask >> i) & 1 == 1) {
            uint16 bps = uint16(((votes >> (i * 16)) & 0xffff) % 10_001); bytes32 cm = jury.commitmentOf(id, rd, s[i], bps, _vote(s[i], id, rd, bps));
            vm.prank(s[i]); try jury.commit(id, cm) {} catch {}
        }
    }
    function _round(bytes32 id) internal view returns (uint8 rd) { (,,, rd,,,) = jury.cases(id); }
    function revealSome(uint256 k, uint256 mask, uint256 votes) external {
        bytes32 id = _id(k); if (id == bytes32(0)) return; uint8 rd = _round(id); (,,,,,, address[] memory s) = jury.roundOf(id, rd);
        for (uint256 i; i < s.length; i++) if ((mask >> i) & 1 == 1) {
            uint16 bps = uint16(((votes >> (i * 16)) & 0xffff) % 10_001);
            vm.prank(s[i]); try jury.reveal(id, bps, _vote(s[i], id, rd, bps)) {} catch {}
        }
    }
    function settle(uint256 k) external {
        bytes32 id = _id(k); if (id == bytes32(0)) return; uint8 rd = _round(id); (,,,,,, address[] memory s) = jury.roundOf(id, rd);
        uint256[] memory before = new uint256[](s.length); for (uint256 i; i < s.length; i++) { (uint128 st,,) = jury.jurors(s[i]); before[i] = st; }
        try jury.settleRound(id) {
            settled++;
            for (uint256 i; i < s.length; i++) { (uint128 st,,) = jury.jurors(s[i]); if (st > before[i] || before[i] - st > 20e6) badSlash = true; if (st < before[i]) slashedSeen++; }   // a missed vote costs at most missedSlash, never adds
        } catch {}
    }
    function appeal(uint256 k, bool byWorker) external { bytes32 id = _id(k); if (id == bytes32(0)) return; vm.prank(byWorker ? worker : poster); tok.mint(byWorker ? worker : poster, 100e6); vm.prank(byWorker ? worker : poster); tok.approve(address(jury), type(uint256).max); vm.prank(byWorker ? worker : poster); try jury.appeal(id) { appealed_++; } catch {} }
    function finalize(uint256 k) external {
        bytes32 id = _id(k); if (id == bytes32(0)) return;
        try jury.finalize(id) { finalized++; try jury.finalize(id) { badTwicePaid = true; } catch {} } catch {}
    }
    function lapse(uint256 k) external { bytes32 id = _id(k); if (id == bytes32(0)) return; try m.settleLapsedRuling(id) {} catch {} }
    /// a whole case in one call, with random words, random commit and reveal masks and an optional appeal, so the deep stages are reached often
    function drive(uint256 k, uint256 word, uint256 cMask, uint256 rMask, uint256 votes, bool doAppeal, uint256 word2, uint256 cMask2, uint256 rMask2, uint256 votes2) external {
        bytes32 id = _id(k); if (id == bytes32(0)) return;
        _round12(id, word, cMask, rMask, votes);
        if (doAppeal) { tok.mint(poster, 100e6); vm.prank(poster); tok.approve(address(jury), type(uint256).max); vm.prank(poster); try jury.appeal(id) { appealed_++; } catch {} _round12(id, word2, cMask2, rMask2, votes2); }
        vm.warp(vm.getBlockTimestamp() + 6 hours + 1);
        try jury.finalize(id) { finalized++; try jury.finalize(id) { badTwicePaid = true; } catch {} } catch {}
    }
    function _round12(bytes32 id, uint256 word, uint256 cMask, uint256 rMask, uint256 votes) internal {
        uint256 rid = rnd.next();
        try jury.startDraw(id) { try rnd.deliver(rid, word) { drawn++; _checkSeats(id); } catch {} } catch {}
        this.commitSome(_idx(id), cMask, votes); vm.warp(vm.getBlockTimestamp() + 2 hours + 1);
        this.revealSome(_idx(id), rMask, votes); vm.warp(vm.getBlockTimestamp() + 2 hours + 1);
        this.settle(_idx(id));
    }
    function _idx(bytes32 id) internal view returns (uint256) { for (uint256 i; i < ids.length; i++) if (ids[i] == id) return i; return 0; }
    function warp(uint256 dt) external { vm.warp(vm.getBlockTimestamp() + bound(dt, 1, 1 hours)); vm.roll(vm.getBlockNumber() + bound(dt, 1, 300)); }
    function withdrawCredit(uint256 i) external { address a = actor(i); vm.prank(a); try jury.withdrawCredit(a) {} catch {} }
}

contract JuryInvariantTest is StdInvariant, Test {
    TokyoWork m; MockToken tok; JuryArbiter jury; MockRandom rnd; JuryHandler h;
    function setUp() public {
        vm.warp(1_800_000_000);
        tok = new MockToken(); rnd = new MockRandom();
        m = new TokyoWork(0, address(0), address(0x51), address(0), address(0), address(0));
        JuryArbiter.Config memory c = JuryArbiter.Config({bondToken: address(tok), randomSource: address(rnd), sink: address(0xDEAD), minStake: 100e6, missedSlash: 20e6, caseFee: 10e6, appealBond: 50e6,
            seats1: 3, quorum1: 2, seats2: 5, quorum2: 3, commitWindow: 2 hours, revealWindow: 2 hours, appealWindow: 6 hours, randomTimeout: 1 hours, weakWindow: 1 hours});
        jury = new JuryArbiter(m, c); rnd.setArbiter(jury);
        h = new JuryHandler(m, tok, jury, rnd);
        for (uint256 i; i < 12; i++) h.bond(i, 100e6);                     // a starting pool that clears the minimum
        targetContract(address(h));
        bytes4[] memory sel = new bytes4[](16);
        sel[0] = h.bond.selector; sel[1] = h.unstake.selector; sel[2] = h.withdrawStake.selector; sel[3] = h.newCase.selector; sel[4] = h.draw.selector; sel[5] = h.weakDraw.selector;
        sel[6] = h.pinWeak.selector; sel[7] = h.commitSome.selector; sel[8] = h.revealSome.selector; sel[9] = h.settle.selector; sel[10] = h.appeal.selector; sel[11] = h.finalize.selector;
        sel[12] = h.lapse.selector; sel[13] = h.warp.selector; sel[14] = h.withdrawCredit.selector; sel[15] = h.drive.selector;
        targetSelector(FuzzSelector({addr: address(h), selectors: sel}));
    }

    /// the driver really reaches the deep stages (so the invariants are not passing on nothing): seat, miss a vote, settle, appeal, seat again, finalize
    function test_the_driver_reaches_slashing_appeal_and_finalize() public {
        h.newCase();
        h.drive(0, 12345, 0x07, 0x03, 0xffff0000ffff0000ffff, true, 999, 0x7f, 0x3f, 0xfff0fff0fff0fff0fff0fff0);
        assertEq(h.finalized(), 1, "finalized"); assertEq(h.appealed_(), 1, "appealed"); assertGt(h.slashedSeen(), 0, "a missed vote was slashed"); assertGe(h.settled(), 2);
    }
    function afterInvariant() external { emit log_named_uint("cases", h.caseCount()); emit log_named_uint("draws", h.drawn()); emit log_named_uint("rounds settled", h.settled()); emit log_named_uint("slashes", h.slashedSeen()); emit log_named_uint("appeals", h.appealed_()); emit log_named_uint("finalized", h.finalized()); }
    function invariant_panels_exclude_parties_have_unique_seats_and_disjoint_rounds() public view {
        assertFalse(h.badExclusion(), "poster or worker seated"); assertFalse(h.badUnique(), "a juror seated twice in a round"); assertFalse(h.badDisjoint(), "round 2 reused a round 1 juror");
    }
    function invariant_a_missed_vote_never_costs_more_than_the_slash_and_never_adds_stake() public view { assertFalse(h.badSlash()); }
    function invariant_a_finished_case_cannot_be_finalized_again() public view { assertFalse(h.badTwicePaid()); }
    function invariant_no_juror_ever_holds_more_stake_than_they_bonded() public view { assertFalse(h.badStake()); }

    /// the arbiter's token balance covers every juror's stake and every credit it owes (a lower bound: pots of open cases sit on top)
    function invariant_the_arbiter_always_holds_at_least_what_it_owes() public view {
        uint256 owed;
        for (uint256 i; i < 12; i++) { address a = h.actor(i); (uint128 st,,) = jury.jurors(a); owed += st + jury.credit(a); }
        owed += jury.credit(h.poster()) + jury.credit(h.worker()) + jury.credit(address(0xDEAD)) + jury.credit(address(h));
        assertGe(tok.balanceOf(address(jury)), owed);
    }
}
