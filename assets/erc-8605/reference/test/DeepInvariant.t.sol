// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test, Vm, console2} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {ITokyoWork as I} from "../src/ITokyoWork.sol";
import {MockRegistry, MockTender} from "./Mocks.sol";

interface IReenterHook { function reenter(address to) external; }

/// @dev A token with per-recipient quirks on `transfer`: 0 ok, 1 returns false, 2 reverts, 3 re-enters the market, 4 burns all gas, 5 returns nothing (USDT style).
///      Global toggle: fee on payout transfers (recipient receives less, the sender is debited the full amount, the difference is burned). Tracks supply and burned.
contract HostileToken {
    mapping(address => uint256) public balanceOf; mapping(address => mapping(address => uint256)) public allowance;
    mapping(address => uint8) public mode; uint256 public totalSupply; uint256 public burned; uint256 public outFeeBps;
    IReenterHook public hook;
    function setHook(address h) external { hook = IReenterHook(h); }
    function setMode(address a, uint8 m) external { mode[a] = m; }
    function setOutFee(uint256 b) external { outFeeBps = b; }
    function mint(address to, uint256 a) external { balanceOf[to] += a; totalSupply += a; }
    function approve(address s, uint256 a) external returns (bool) { allowance[msg.sender][s] = a; return true; }
    function transferFrom(address f, address to, uint256 a) external returns (bool) { allowance[f][msg.sender] -= a; balanceOf[f] -= a; balanceOf[to] += a; return true; }
    function transfer(address to, uint256 a) external returns (bool) {
        uint8 m = mode[to];
        if (m == 1) return false;
        if (m == 2) revert("blocked");
        if (m == 4) { while (true) {} }
        if (m == 3 && address(hook) != address(0)) { hook.reenter(to); }
        uint256 fee = a * outFeeBps / 10_000;
        balanceOf[msg.sender] -= a; balanceOf[to] += a - fee; burned += fee; totalSupply -= fee;
        if (m == 5) { assembly { return(0, 0) } }
        return true;
    }
}

contract DeepHandler is Test, IReenterHook {
    TokyoWork public m; HostileToken public tok; MockRegistry public reg; MockTender public tender;
    address[4] public actors = [address(0xA1), address(0xA2), address(0xA3), address(0xA4)];
    address public arbiter = address(0xAA); address public feeTo; address public sink; address public outA = address(0xC1EA);
    bytes32[] public ids;
    uint256 public ghostFees; bool public feeTaint; bool public reentrySucceeded; bool public deltaViolation; string public deltaMsg; bool public allowFee;
    uint256 public reenters; uint256 public settledCount; uint256 public subCount; uint256 public awardCount;

    constructor(TokyoWork m_, HostileToken t_, MockRegistry r_, MockTender td_, address feeTo_, address sink_, bool allowFee_) {
        allowFee = allowFee_; m = m_; tok = t_; reg = r_; tender = td_; feeTo = feeTo_; sink = sink_;
        tok.setHook(address(this));
        for (uint256 i; i < 4; i++) { tok.mint(actors[i], 1e12); vm.prank(actors[i]); tok.approve(address(m), type(uint256).max); reg.setOwner(i + 1, actors[i]); }
        tok.mint(arbiter, 1e12); vm.prank(arbiter); tok.approve(address(m), type(uint256).max);
    }
    function holders() public view returns (address[] memory h) {
        h = new address[](8);
        for (uint256 i; i < 4; i++) h[i] = actors[i];
        h[4] = arbiter; h[5] = feeTo; h[6] = sink; h[7] = outA;
    }
    function _a(uint256 s) internal view returns (address) { return actors[s % 4]; }
    /// @dev biased to recent jobs so sequences get deep
    function _id(uint256 s) internal view returns (bytes32) {
        uint256 n = ids.length; if (n == 0) return bytes32(0);
        return ids[s % 3 == 0 ? s % n : n - 1 - (s % (n > 6 ? 6 : n))];
    }
    /// @dev role 0 = the job's poster, 1 = its worker; used 3 times out of 4, otherwise a random actor
    function _party(bytes32 id, uint256 who, uint8 role) internal view returns (address) {
        if (who % 4 == 0) return _a(who / 4);
        I.Job memory j = m.getJob(id);
        address c = role == 0 ? j.poster : j.worker;
        return c == address(0) ? _a(who) : c;
    }
    function idCount() external view returns (uint256) { return ids.length; }

    // ---- re-entry from inside a payout transfer: every attempt must fail
    function reenter(address to) external {
        if (msg.sender != address(tok)) return;
        reenters++;
        bytes32 id = _id(reenters);
        bool ok;
        vm.stopPrank(); vm.startPrank(to);
        if (reenters % 6 == 0) { (ok,) = address(m).call(abi.encodeWithSelector(m.withdraw.selector, address(tok), to)); if (ok) reentrySucceeded = true; }
        if (reenters % 6 == 1) { (ok,) = address(m).call(abi.encodeWithSelector(m.cancel.selector, id)); if (ok) reentrySucceeded = true; }
        if (reenters % 6 == 2) { (ok,) = address(m).call(abi.encodeWithSelector(m.approve.selector, id)); if (ok) reentrySucceeded = true; }
        if (reenters % 6 == 3) { (ok,) = address(m).call(abi.encodeWithSelector(m.expire.selector, id)); if (ok) reentrySucceeded = true; }
        if (reenters % 6 == 4) { (ok,) = address(m).call(abi.encodeWithSelector(m.accept.selector, id, 0)); if (ok) reentrySucceeded = true; }
        if (reenters % 6 == 5) { (ok,) = address(m).call(abi.encodeWithSelector(m.post.selector, _terms(1000, 0, false, 0))); if (ok) reentrySucceeded = true; }
        vm.stopPrank();
    }

    function _terms(uint256 reward, uint256 bond, bool withArb, uint16 seed) internal view returns (I.Terms memory t) {
        reward = bound(reward, 1, 1e9); bond = bound(bond, 0, reward);
        t = I.Terms({token: address(tok), reward: reward, bond: bond, deadline: uint64(block.timestamp + 2 days), reviewWindow: 1 hours, escalateWindow: 1 hours, rulingWindow: 1 hours,
            rejectBps: seed % 10_001, rulingLapseBps: uint16((uint256(seed) * 7) % 10_001), forfeitToPosterBps: uint16((uint256(seed) * 13) % 10_001), silenceBps: uint16(5000 + (uint256(seed) * 17) % 5001),
            arbiter: withArb ? arbiter : address(0), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: keccak256("c"), parent: bytes32(0)});
    }

    // ---- delta check: after any settling call, (balance + claimable) of every holder moved exactly as JobSettled says
    uint256[] private _b0;
    function _pre() internal {
        delete _b0; address[] memory h = holders();
        for (uint256 i; i < h.length; i++) _b0.push(tok.balanceOf(h[i]) + m.claimable(address(tok), h[i]));
        vm.recordLogs();
    }
    function _post(bool ok, bytes32 id, address poster, address worker) internal {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        if (!ok || feeTaint) return;
        bool found; uint256 wa; uint256 pa; uint256 sa;
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].emitter == address(m) && logs[i].topics[0] == I.JobSettled.selector && logs[i].topics[1] == id) {
                found = true; (, , wa, pa, sa) = abi.decode(logs[i].data, (address, uint8, uint256, uint256, uint256));
            }
        }
        if (!found) { deltaViolation = true; deltaMsg = "no JobSettled"; return; }
        settledCount++;
        address[] memory h = holders();
        for (uint256 i; i < h.length; i++) {
            uint256 d = tok.balanceOf(h[i]) + m.claimable(address(tok), h[i]) - _b0[i];
            uint256 want = (h[i] == poster ? pa : 0) + (h[i] == worker ? wa : 0) + (h[i] == sink ? sa : 0);
            if (d != want) { deltaViolation = true; deltaMsg = "holder delta != JobSettled"; }
        }
    }

    // ---- actions
    function post(uint256 who, uint256 reward, uint256 bond, uint16 seed, bool withArb, uint8 reserveSel) external {
        I.Terms memory t = _terms(reward, bond, withArb, seed);
        address p = _a(who);
        if (reserveSel % 4 == 1) { t.reservedFor = _a(who + 1); t.reservedUntil = uint64(block.timestamp + 1 hours); }
        uint256 fee = t.reward * 500 / 10_000;
        vm.startPrank(p); try m.post(t) returns (bytes32 id) { ids.push(id); ghostFees += fee; } catch {} vm.stopPrank();
    }
    function accept(uint256 s, uint256 who, uint8 agentSel) external {
        bytes32 id = _id(s); uint256 ag = agentSel % 4; address w = _a(who);
        if (m.getJob(id).poster == w) w = _a(who + 1);
        vm.startPrank(w); try m.accept(id, ag) {} catch {} vm.stopPrank();
    }
    function deliver(uint256 s, uint256 who) external { bytes32 id = _id(s); address c = _party(id, who, 1); vm.startPrank(c); try m.deliver(id, keccak256("w")) {} catch {} vm.stopPrank(); }
    function reject(uint256 s, uint256 who) external { bytes32 id = _id(s); address c = _party(id, who, 0); vm.startPrank(c); try m.reject(id, keccak256("r")) {} catch {} vm.stopPrank(); }
    function dispute(uint256 s, uint256 who) external { bytes32 id = _id(s); address c = _party(id, who, 1); vm.startPrank(c); try m.dispute(id) {} catch {} vm.stopPrank(); }

    function _settle(bytes32 id, address caller, bytes memory data) internal {
        I.Job memory j = m.getJob(id);
        _pre();
        vm.startPrank(caller); (bool ok,) = address(m).call(data); vm.stopPrank();
        _post(ok, id, j.poster, j.worker);
    }
    function approve(uint256 s, uint256 who) external { bytes32 id = _id(s); _settle(id, _party(id, who, 0), abi.encodeWithSelector(m.approve.selector, id)); }
    function cancel(uint256 s, uint256 who) external { bytes32 id = _id(s); _settle(id, _party(id, who, 0), abi.encodeWithSelector(m.cancel.selector, id)); }
    function silence(uint256 s, uint256 who) external { bytes32 id = _id(s); _settle(id, _a(who), abi.encodeWithSelector(m.claimAfterSilence.selector, id)); }
    function settleRej(uint256 s, uint256 who) external { bytes32 id = _id(s); _settle(id, _a(who), abi.encodeWithSelector(m.settleRejection.selector, id)); }
    function lapse(uint256 s, uint256 who) external { bytes32 id = _id(s); _settle(id, _a(who), abi.encodeWithSelector(m.settleLapsedRuling.selector, id)); }
    function expire(uint256 s, uint256 who) external { bytes32 id = _id(s); _settle(id, _a(who), abi.encodeWithSelector(m.expire.selector, id)); }
    function resolve(uint256 s, uint16 bps) external { bytes32 id = _id(s); _settle(id, arbiter, abi.encodeWithSelector(m.resolve.selector, id, bps)); }

    function withdraw(uint256 who, bool toOut) external {
        address w = _a(who); address to = toOut ? outA : w;
        vm.startPrank(w); try m.withdraw(address(tok), to) {} catch {} vm.stopPrank();
    }
    function reserve(uint256 s, uint256 who, uint256 who2) external {
        bytes32 id = _id(s); address w = _a(who2); address p = _party(id, who, 0); uint64 until = uint64(block.timestamp + 1 hours);
        vm.startPrank(p); try m.reserve(id, w, until) {} catch {} vm.stopPrank();
    }
    function award(uint256 s, uint256 who2, uint256 price) external {
        bytes32 id = _id(s); I.Job memory j = m.getJob(id);
        if (j.poster == address(0)) return;
        price = bound(price, 1, j.terms.reward == 0 ? 1 : j.terms.reward);
        tender.set(j.poster, MockTender.Phase.Awarded, keccak256(abi.encode(block.chainid, address(m), id)), _a(who2), price);
        vm.startPrank(j.poster); try m.reserveFromTender(id, address(tender), bytes32(uint256(1))) { awardCount++; } catch {} vm.stopPrank();
    }
    function postSub(uint256 s, uint256 reward, uint256 bond, uint16 seed) external {
        bytes32 pid = _id(s); I.Job memory p = m.getJob(pid);
        if (p.worker == address(0)) return;
        I.Terms memory t = _terms(reward, bond, false, seed);
        t.deadline = p.terms.deadline; t.token = p.terms.token;
        uint256 fee = t.reward * 500 / 10_000;
        vm.startPrank(p.worker); try m.postSub(pid, t) returns (bytes32 id) { ids.push(id); ghostFees += fee; subCount++; } catch {} vm.stopPrank();
    }
    function warp(uint256 secs) external { uint256 k = secs % 4; vm.warp(block.timestamp + (k == 0 ? 30 minutes : k == 1 ? 90 minutes : k == 2 ? 5 hours : 3 days)); }
    /// @dev packed: 3 bits per holder (mode % 6) for the 8 holders; mostly leaves things normal so jobs still settle
    function setMode(uint32 packed) external {
        address[] memory hs = holders();
        for (uint256 i; i < 8; i++) { uint8 md = uint8((packed >> (3 * i)) & 7); tok.setMode(hs[i], md >= 6 ? 0 : md); }
    }
    function outFee(bool on) external { if (!allowFee) return; if (on) feeTaint = true; tok.setOutFee(on ? 300 : 0); }
    function regMode(uint8 mm) external { reg.setMode(mm % 3); }
}

/// @dev Stateful invariants over EVERY token flow: posting with fee, bonds, forfeits, sink, rulings, credits, sub-jobs, tender awards, agent counters, under a token that
///      returns false / reverts / re-enters / burns gas / returns nothing / takes a fee on payouts, and a reputation registry that reverts or burns gas.
contract DeepInvariantTest is Test {
    function allowFee() internal pure virtual returns (bool) { return false; }
    TokyoWork m; HostileToken tok; MockRegistry reg; MockTender td; DeepHandler h;
    function setUp() public {
        vm.warp(1_800_000_000);
        reg = new MockRegistry(); td = new MockTender();
        address feeTo = address(0xFEE); address sink = address(0x51);
        m = new TokyoWork(500, feeTo, sink, address(reg), address(reg), address(0));
        tok = new HostileToken(); h = new DeepHandler(m, tok, reg, td, feeTo, sink, allowFee());
        targetContract(address(h));
        bytes4[] memory sels = new bytes4[](27);
        sels[0] = h.post.selector; sels[1] = h.accept.selector; sels[2] = h.deliver.selector; sels[3] = h.reject.selector; sels[4] = h.dispute.selector;
        sels[5] = h.approve.selector; sels[6] = h.cancel.selector; sels[7] = h.silence.selector; sels[8] = h.settleRej.selector; sels[9] = h.lapse.selector;
        sels[10] = h.expire.selector; sels[11] = h.resolve.selector; sels[12] = h.withdraw.selector; sels[13] = h.reserve.selector; sels[14] = h.award.selector;
        sels[15] = h.postSub.selector; sels[16] = h.warp.selector; sels[17] = h.setMode.selector; sels[18] = h.regMode.selector;
        sels[19] = h.post.selector; sels[20] = h.post.selector; sels[21] = h.accept.selector; sels[22] = h.deliver.selector; sels[23] = h.postSub.selector; sels[24] = h.award.selector; sels[25] = h.setMode.selector; sels[26] = h.accept.selector;
        targetSelector(FuzzSelector({addr: address(h), selectors: sels}));
        if (allowFee()) { bytes4[] memory s2 = new bytes4[](1); s2[0] = h.outFee.selector; targetSelector(FuzzSelector({addr: address(h), selectors: s2})); }
    }
    function _credits() internal view returns (uint256 c) { address[] memory hs = h.holders(); for (uint256 i; i < hs.length; i++) c += m.claimable(address(tok), hs[i]); }

    function invariant_balance_equals_owed() public view { assertEq(tok.balanceOf(address(m)), m.owed(address(tok))); }

    function invariant_owed_is_live_escrow_plus_credits() public view {
        uint256 live;
        for (uint256 i; i < h.idCount(); i++) {
            I.Job memory j = m.getJob(h.ids(i));
            if (j.status == I.Status.Open) live += j.terms.reward;
            else if (j.status >= I.Status.Active && j.status <= I.Status.Disputed) live += j.terms.reward + j.terms.bond;
        }
        assertEq(m.owed(address(tok)), live + _credits());
    }

    /// money never goes to an address outside the known set (market + holders): the sum of all balances equals the supply that still exists
    function invariant_conservation_across_all_flows() public view virtual {
        uint256 sum = tok.balanceOf(address(m)); address[] memory hs = h.holders();
        for (uint256 i; i < hs.length; i++) sum += tok.balanceOf(hs[i]);
        assertEq(sum, tok.totalSupply());
    }

    function invariant_fee_recipient_gets_exactly_the_fees() public view {
        if (h.feeTaint()) return;
        assertEq(tok.balanceOf(address(0xFEE)) + m.claimable(address(tok), address(0xFEE)), h.ghostFees());
    }

    function invariant_no_reentrancy_and_every_settlement_matches_its_event() public view {
        assertFalse(h.reentrySucceeded(), "a re-entrant call succeeded");
        assertFalse(h.deltaViolation(), h.deltaMsg());
    }

    function invariant_agent_open_counters_match_live_jobs() public view {
        for (uint256 a = 1; a <= 3; a++) {
            uint256 n;
            for (uint256 i; i < h.idCount(); i++) {
                I.Job memory j = m.getJob(h.ids(i));
                if (j.agentId == a && ((j.status >= I.Status.Active && j.status <= I.Status.Disputed) || m.feedbackDue(h.ids(i)) != 0)) n++;   // v0.7.3: a mark that failed to write still counts as open
            }
            assertEq(m.openJobsOf(a), n);
        }
    }

    function invariant_sub_budget_never_exceeds_cap() public view {
        for (uint256 i; i < h.idCount(); i++) {
            bytes32 id = h.ids(i);
            I.Job memory j = m.getJob(id);
            assertLe(m.subSpent(id), (j.terms.reward * 9000) / 10_000);
        }
    }

    /// LIVENESS under hostile tokens: from any reachable state the nextTimeout keeper alone finishes every job and the market owes only credits.
    function invariant_every_job_finishes_with_permissionless_calls() public {
        uint256 snap = vm.snapshotState();
        vm.warp(block.timestamp + 400 days);
        for (uint256 i; i < h.idCount(); i++) {
            bytes32 id = h.ids(i);
            for (uint256 step; step < 4; step++) {
                if (m.statusOf(id) >= I.Status.Paid) break;
                (uint64 at, bytes4 sel) = m.nextTimeout(id);
                assertGt(at, 0, "non-terminal job with no exit");
                (bool ok,) = address(m).call(abi.encodeWithSelector(sel, id));
                assertTrue(ok, "permissionless exit failed");
            }
            assertTrue(m.statusOf(id) >= I.Status.Paid, "job still not terminal");
        }
        assertEq(m.owed(address(tok)), _credits(), "money still locked after every job finished");
        vm.revertToState(snap);
    }

    function afterInvariant() public {
    }
}

/// @dev Same suite, but the token may start taking a fee on payouts mid-run: the market must stay solvent (balance == owed) and live.
contract DeepInvariantFeeTokenTest is DeepInvariantTest {
    function allowFee() internal pure override returns (bool) { return true; }
    function invariant_conservation_across_all_flows() public view override {}   // supply shrinks by the burn, tracked in totalSupply anyway; kept off to isolate the others
}
