// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {PQCutoffEnforcer} from "../src/PQCutoffEnforcer.sol";
import {PQCutoffEnforcerV2} from "../src/PQCutoffEnforcerV2.sol";
import {PQDecision, PQEvidence, PQReason, PQRule} from "../src/IPQKeyBindingConsumer.sol";
import {VectorAnchorSubstrate, VectorCompanionVerifier} from "./CutoffVectors.t.sol";
import {VectorChain, VectorBinding} from "./VectorChain.sol";

/// @notice Drives both profiles with the holder-date vectors `cutoff_enforce.py` reproduces.
/// @dev    The files are read, not restated. One class of case is not run: a `holder_cutoff` that
///         is not an integer (`malformed_holder_cutoff`). On-chain the member is a `uint64`, so that
///         shape cannot be presented. The runner skips exactly those cases by their expected rule
///         and the tests pin how many there are, so a new case of any other kind is always run.
contract HolderDateVectorsTest is Test {
    string constant V2 = "pq-key-binding-v2.holder-cutoff-vectors.json";
    string constant V1_IGNORED = "pq-key-binding-v1.holder-cutoff-ignored-vectors.json";
    address constant CLASSICAL = 0xFf9a176577Fb42b6bc9c19fd05a241e8fCd0ca14;

    string json;
    bool v2;
    uint256 ran;
    uint256 skipped;
    uint256 malformedOutOfScope;

    // ── The suite ────────────────────────────────────────────────────────────

    function test_v2_file_is_the_one_python_runs() public {
        json = vm.readFile(V2);
        assertTrue(_startsWith(vm.parseJsonString(json, ".profile"), "pq_key_binding.v2"), "not the v2 file");
        assertEq(_caseCount(), 25, "a different count means a stale copy");
    }

    function test_v2_enforcer_reproduces_the_holder_date_vectors() public {
        _runFile(V2, true);
        assertEq(ran, 19, "every representable case runs");
        assertEq(skipped, 6, "only the non-integer holder_cutoff cases are skipped");
        assertEq(malformedOutOfScope, 1, "a malformed date anchored after the artifact still runs");
    }

    /// v1 is frozen: the same statements, holder dates registered, decide on `C` alone.
    function test_v1_enforcer_ignores_the_holder_date() public {
        _runFile(V1_IGNORED, false);
        assertEq(ran, 3);
        assertEq(skipped, 0);
    }

    function test_profiles_name_themselves() public {
        VectorAnchorSubstrate sub = new VectorAnchorSubstrate();
        VectorCompanionVerifier ver = new VectorCompanionVerifier();
        assertEq(new PQCutoffEnforcer(1000, sub, ver, CLASSICAL, address(0), 0).profile(), "pq_key_binding.v1");
        assertEq(new PQCutoffEnforcerV2(1000, sub, ver, CLASSICAL, address(0), 0).profile(), "pq_key_binding.v2");
    }

    // ── Running a file ───────────────────────────────────────────────────────

    function _runFile(string memory file, bool isV2) internal {
        json = vm.readFile(file);
        v2 = isV2;
        uint256 n = _caseCount();
        for (uint256 i = 0; i < n; i++) {
            if (_eq(_expectedString(i, "rule"), "malformed_holder_cutoff")) {
                skipped++;
                continue;
            }
            _runCase(i);
            ran++;
        }
    }

    function _runCase(uint256 i) internal {
        uint64 cutoff = uint64(vm.parseJsonUint(json, _key(i, "consumer_cutoff", ".consumer_cutoff")));
        VectorAnchorSubstrate sub = new VectorAnchorSubstrate();
        VectorCompanionVerifier ver = new VectorCompanionVerifier();
        PQCutoffEnforcer enf = v2
            ? PQCutoffEnforcer(new PQCutoffEnforcerV2(cutoff, sub, ver, CLASSICAL, address(0), 0))
            : new PQCutoffEnforcer(cutoff, sub, ver, CLASSICAL, address(0), 0);

        uint64 t = uint64(vm.parseJsonUint(json, string.concat(_case(i), ".artifact.anchor_time")));
        vm.startPrank(CLASSICAL);
        _buildChain(enf, sub, i, t);
        vm.stopPrank();

        bytes32 artifact = keccak256(abi.encode("artifact", i));
        sub.anchor(artifact, t, CLASSICAL);
        string memory tag = string.concat("case ", vm.toString(i), " ");
        _checkVerdict(enf, artifact, _companion(i, ver), i, tag);
        assertEq(enf.inForceBindingAt(t), _expectedResolved(i), string.concat(tag, "resolved"));
        _checkCutoffs(enf, i, t, tag);
    }

    function _checkVerdict(PQCutoffEnforcer enf, bytes32 artifact, bytes memory companion, uint256 i, string memory tag)
        internal
        view
    {
        (PQDecision d, PQEvidence e, PQReason r, PQRule rule) = enf.verifyArtifact(artifact, companion);
        assertEq(_eq(_expectedString(i, "decision"), "ADMIT"), d == PQDecision.Admit, string.concat(tag, "decision"));
        assertEq(uint256(e), uint256(_asEvidence(_expectedString(i, "evidence"))), string.concat(tag, "evidence"));
        assertEq(uint256(r), uint256(_asReason(_expectedString(i, "resolution_reason"))), string.concat(tag, "reason"));
        assertEq(uint256(rule), uint256(_asRule(_expectedString(i, "rule"))), string.concat(tag, "rule"));
    }

    /// The decision states `C`, `H` when one applies, and `C_eff`.
    function _checkCutoffs(PQCutoffEnforcer enf, uint256 i, uint64 t, string memory tag) internal view {
        assertEq(enf.cutoff(), _expectedUint(i, "C"), string.concat(tag, "C"));
        assertEq(enf.effectiveCutoffAt(t), _expectedUint(i, "C_eff"), string.concat(tag, "C_eff"));
        (bool hasH, uint64 h) = v2 ? PQCutoffEnforcerV2(address(enf)).holderDateAt(t) : (false, uint64(0));
        string memory hk = string.concat(_case(i), ".expected.H");
        try vm.parseJsonUint(json, hk) returns (uint256 want) {
            assertTrue(hasH, string.concat(tag, "H applies"));
            assertEq(h, want, string.concat(tag, "H"));
        } catch {
            assertFalse(hasH, string.concat(tag, "no H"));
        }
    }

    function _buildChain(PQCutoffEnforcer enf, VectorAnchorSubstrate sub, uint256 i, uint64 t) internal {
        uint256 n = VectorChain.countOf(json, i);
        bytes32 prev;
        for (uint256 k = 0; k < n; k++) {
            string memory base = string.concat(VectorChain.path(i), "[", vm.toString(k), "]");
            VectorBinding memory b = VectorChain.readAt(json, base);
            bytes32 ca = _ca(base);
            if (b.anchored) sub.anchor(ca, b.anchorTime, CLASSICAL);
            (bool hd, uint64 hc) = _holderCutoff(base, b, t);
            enf.registerBindingWithHolderDate(ca, prev, b.pqPubkey, b.hasActivatedAt, b.activatedAt, hd, hc);
            prev = ca;
        }
        string memory rp = string.concat(_case(i), ".revocations");
        for (uint256 r = 0; vm.keyExistsJson(json, string.concat(rp, "[", vm.toString(r), "]")); r++) {
            string memory e = string.concat(rp, "[", vm.toString(r), "]");
            bytes32 target = keccak256(bytes(vm.parseJsonString(json, string.concat(e, ".revokes_content_address"))));
            bytes32 rec = keccak256(abi.encode(target, "revocation", r));
            sub.anchor(rec, uint64(vm.parseJsonUint(json, string.concat(e, ".revocation_anchor_time"))), CLASSICAL);
            enf.revokeBinding(target, rec);
        }
    }

    /// @dev A non-integer `holder_cutoff` in a case that is run is only allowed where it cannot
    ///      matter: under v1, where the member is opaque, or under v2 in a statement anchored at or
    ///      after the artifact. Anywhere else the runner fails rather than guessing.
    function _holderCutoff(string memory base, VectorBinding memory b, uint64 t) internal returns (bool, uint64) {
        string memory p = string.concat(base, ".holder_cutoff");
        if (!vm.keyExistsJson(json, p)) return (false, 0);
        try vm.parseJsonUint(json, p) returns (uint256 v) {
            return (true, uint64(v));
        } catch {
            if (v2) {
                assertTrue(b.anchored && b.anchorTime >= t, "malformed holder_cutoff in scope of a run case");
                malformedOutOfScope++;
            }
            return (false, 0);
        }
    }

    function _companion(uint256 i, VectorCompanionVerifier ver) internal returns (bytes memory) {
        string memory p = string.concat(_case(i), ".artifact.pq_companion.valid");
        if (!vm.keyExistsJson(json, p)) return "";
        ver.set(vm.parseJsonBool(json, p), true, false);
        return hex"5165";
    }

    // ── Reading ──────────────────────────────────────────────────────────────

    /// A binding's content-address is its `content_address` where the vector names one, else its name.
    function _ca(string memory base) internal view returns (bytes32) {
        string memory p = string.concat(base, ".content_address");
        return keccak256(bytes(vm.parseJsonString(json, vm.keyExistsJson(json, p) ? p : string.concat(base, ".name"))));
    }

    /// `resolved: null` is no governing binding, which the enforcer reports as zero.
    function _expectedResolved(uint256 i) internal view returns (bytes32) {
        bytes memory raw = vm.parseJson(json, string.concat(_case(i), ".expected.resolved"));
        if (raw.length == 32 && bytes32(raw) == bytes32(0)) return bytes32(0);
        return _caOfName(i, _expectedString(i, "resolved"));
    }

    function _caOfName(uint256 i, string memory name) internal view returns (bytes32) {
        uint256 n = VectorChain.countOf(json, i);
        for (uint256 k = 0; k < n; k++) {
            string memory base = string.concat(VectorChain.path(i), "[", vm.toString(k), "]");
            if (_eq(vm.parseJsonString(json, string.concat(base, ".name")), name)) return _ca(base);
        }
        revert(string.concat("expected binding not in the chain: ", name));
    }

    function _caseCount() internal view returns (uint256 n) {
        while (vm.keyExistsJson(json, string.concat(_case(n), ".artifact"))) n++;
    }

    function _case(uint256 i) internal pure returns (string memory) {
        return string.concat(".cases[", vm.toString(i), "]");
    }

    function _key(uint256 i, string memory field, string memory fallback_) internal view returns (string memory) {
        string memory p = string.concat(_case(i), ".", field);
        return vm.keyExistsJson(json, p) ? p : fallback_;
    }

    function _expectedString(uint256 i, string memory field) internal view returns (string memory) {
        return vm.parseJsonString(json, string.concat(_case(i), ".expected.", field));
    }

    function _expectedUint(uint256 i, string memory field) internal view returns (uint256) {
        return vm.parseJsonUint(json, string.concat(_case(i), ".expected.", field));
    }

    function _eq(string memory a, string memory b) internal pure returns (bool) {
        return keccak256(bytes(a)) == keccak256(bytes(b));
    }

    function _startsWith(string memory s, string memory prefix) internal pure returns (bool) {
        bytes memory a = bytes(s);
        bytes memory p = bytes(prefix);
        if (a.length < p.length) return false;
        for (uint256 i = 0; i < p.length; i++) {
            if (a[i] != p[i]) return false;
        }
        return true;
    }

    function _asEvidence(string memory e) internal pure returns (PQEvidence) {
        if (_eq(e, "verified")) return PQEvidence.Verified;
        if (_eq(e, "refuted")) return PQEvidence.Refuted;
        if (_eq(e, "unverifiable")) return PQEvidence.Unverifiable;
        revert(string.concat("unknown evidence: ", e));
    }

    function _asReason(string memory r) internal pure returns (PQReason) {
        if (_eq(r, "resolved_at_anchor_time")) return PQReason.ResolvedAtAnchorTime;
        if (_eq(r, "pre_baseline")) return PQReason.PreBaseline;
        if (_eq(r, "no_in_force_binding")) return PQReason.NoInForceBinding;
        revert(string.concat("reason not used by these vectors: ", r));
    }

    function _asRule(string memory r) internal pure returns (PQRule) {
        if (_eq(r, "anchored_before_cutoff")) return PQRule.AnchoredBeforeCutoff;
        if (_eq(r, "valid_pq_companion")) return PQRule.ValidPqCompanion;
        if (_eq(r, "post_cutoff_no_valid_companion")) return PQRule.PostCutoffNoValidCompanion;
        if (_eq(r, "pre_baseline_legacy_admit")) return PQRule.PreBaselineLegacyAdmit;
        if (_eq(r, "no_in_force_binding")) return PQRule.NoInForceBinding;
        revert(string.concat("rule not used by these vectors: ", r));
    }
}
