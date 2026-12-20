// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {PQCutoffEnforcer} from "../src/PQCutoffEnforcer.sol";
import {PQCutoffEnforcerV2} from "../src/PQCutoffEnforcerV2.sol";
import {PQDecision, PQEvidence, PQReason, PQRule} from "../src/IPQKeyBindingConsumer.sol";
import {VectorAnchorSubstrate, VectorCompanionVerifier} from "./CutoffVectors.t.sol";
import {VectorChain, VectorBinding, ChainShape} from "./VectorChain.sol";

/// @notice Drives the v2 enforcer with the as-of resolution vectors `cutoff_enforce.py` reproduces.
/// @dev    The files are read, not restated. A binding's content-address is its `content_address`
///         where the vector names one, else its name, and a separate revocation names its target
///         by that content-address, so the order file (`cc01` for `baseline`) maps back to names
///         only when `resolved` is checked.
contract AsOfVectorsTest is Test {
    string constant ASOF = "pq-key-binding-v2.revocation-asof-vectors.json";
    string constant ORDER = "pq-key-binding-v2.revocation-order-vectors.json";
    address constant CLASSICAL = 0xFf9a176577Fb42b6bc9c19fd05a241e8fCd0ca14;

    string json;

    // ── The suite ────────────────────────────────────────────────────────────

    function test_asof_file_is_the_one_python_runs() public {
        json = vm.readFile(ASOF);
        assertTrue(_startsWith(vm.parseJsonString(json, ".profile"), "pq_key_binding.v2"), "not the v2 file");
        assertEq(_caseCount(), 30, "a different count means a stale copy");
    }

    function test_v2_enforcer_reproduces_the_asof_vectors() public {
        assertEq(_runFile(ASOF), 30, "every as-of case reproduces");
    }

    function test_v2_enforcer_reproduces_the_revocation_order_vectors() public {
        assertEq(_runFile(ORDER), 6, "every revocation-order case reproduces");
    }

    // ── Running a file ───────────────────────────────────────────────────────

    /// @dev Counts the cases that reproduce and logs the ones that do not, so a failure names every
    ///      miss rather than the first.
    function _runFile(string memory file) internal returns (uint256 matched) {
        json = vm.readFile(file);
        uint256 n = _caseCount();
        for (uint256 i = 0; i < n; i++) {
            if (_matches(i)) matched++;
            else emit log_named_uint("as-of mismatch, case", i);
        }
    }

    function _matches(uint256 i) internal returns (bool) {
        (PQCutoffEnforcer enf, bytes32 artifact, uint64 t) = _build(i);
        (PQDecision d, PQEvidence e, PQReason r, PQRule rule) = enf.verifyArtifact(artifact, "");
        return _eq(_expectedString(i, "decision"), "ADMIT") == (d == PQDecision.Admit)
            && e == _asEvidence(_expectedString(i, "evidence")) && r == _asReason(_expectedString(i, "resolution_reason"))
            && rule == _asRule(_expectedString(i, "rule")) && enf.inForceBindingAt(t) == _expectedResolved(i);
    }

    function _build(uint256 i) internal returns (PQCutoffEnforcer enf, bytes32 artifact, uint64 t) {
        VectorAnchorSubstrate sub = new VectorAnchorSubstrate();
        VectorCompanionVerifier ver = new VectorCompanionVerifier();
        uint64 cutoff = uint64(vm.parseJsonUint(json, _key(i, "consumer_cutoff", ".consumer_cutoff")));
        enf = new PQCutoffEnforcerV2(cutoff, sub, ver, CLASSICAL, address(0), 0);

        vm.startPrank(CLASSICAL);
        _buildChain(enf, sub, i);
        vm.stopPrank();

        t = uint64(vm.parseJsonUint(json, string.concat(_case(i), ".artifact.anchor_time")));
        artifact = keccak256(abi.encode("artifact", i));
        sub.anchor(artifact, t, CLASSICAL);
    }

    function _buildChain(PQCutoffEnforcer enf, VectorAnchorSubstrate sub, uint256 i) internal {
        ChainShape shape = VectorChain.shapeOf(json, i);
        require(shape != ChainShape.Unavailable && shape != ChainShape.Default, "as-of cases declare their chain");
        if (shape == ChainShape.Empty) {
            enf.declareChainEmpty();
            return;
        }
        uint256 n = VectorChain.countOf(json, i);
        bytes32 prev;
        for (uint256 k = 0; k < n; k++) {
            string memory base = string.concat(VectorChain.path(i), "[", vm.toString(k), "]");
            VectorBinding memory b = VectorChain.readAt(json, base);
            bytes32 ca = _ca(base);
            if (b.anchored) sub.anchor(ca, b.anchorTime, CLASSICAL);
            enf.registerBindingWithActivation(ca, prev, b.pqPubkey, b.hasActivatedAt, b.activatedAt);
            prev = ca;
            if (b.hasRevokedAt) _revoke(enf, sub, ca, b.revokedAt, k);
        }
        string memory rp = string.concat(_case(i), ".revocations");
        for (uint256 r = 0; vm.keyExistsJson(json, string.concat(rp, "[", vm.toString(r), "]")); r++) {
            string memory e = string.concat(rp, "[", vm.toString(r), "]");
            bytes32 target = keccak256(bytes(vm.parseJsonString(json, string.concat(e, ".revokes_content_address"))));
            _revoke(enf, sub, target, uint64(vm.parseJsonUint(json, string.concat(e, ".revocation_anchor_time"))), n + r);
        }
    }

    function _revoke(PQCutoffEnforcer enf, VectorAnchorSubstrate sub, bytes32 target, uint64 when, uint256 salt) internal {
        bytes32 rec = keccak256(abi.encode(target, "revocation", salt));
        sub.anchor(rec, when, CLASSICAL);
        enf.revokeBinding(target, rec);
    }

    // ── Reading ──────────────────────────────────────────────────────────────

    function _ca(string memory base) internal view returns (bytes32) {
        string memory p = string.concat(base, ".content_address");
        return keccak256(bytes(vm.parseJsonString(json, vm.keyExistsJson(json, p) ? p : string.concat(base, ".name"))));
    }

    /// `resolved` names a binding; `null` is no governing binding, which the enforcer reports as zero.
    function _expectedResolved(uint256 i) internal view returns (bytes32) {
        bytes memory raw = vm.parseJson(json, string.concat(_case(i), ".expected.resolved"));
        if (raw.length == 32 && bytes32(raw) == bytes32(0)) return bytes32(0);
        string memory name = _expectedString(i, "resolved");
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
        if (_eq(r, "no_bindings_in_chain")) return PQReason.NoBindingsInChain;
        if (_eq(r, "chain_malformed")) return PQReason.ChainMalformed;
        if (_eq(r, "binding_anchor_unavailable")) return PQReason.BindingAnchorUnavailable;
        revert(string.concat("reason not used by these vectors: ", r));
    }

    function _asRule(string memory r) internal pure returns (PQRule) {
        if (_eq(r, "anchored_before_cutoff")) return PQRule.AnchoredBeforeCutoff;
        if (_eq(r, "pre_baseline_legacy_admit")) return PQRule.PreBaselineLegacyAdmit;
        if (_eq(r, "no_in_force_binding")) return PQRule.NoInForceBinding;
        if (_eq(r, "no_bindings_in_chain")) return PQRule.NoBindingsInChain;
        if (_eq(r, "chain_malformed")) return PQRule.ChainMalformed;
        if (_eq(r, "binding_anchor_unavailable")) return PQRule.BindingAnchorUnavailable;
        revert(string.concat("rule not used by these vectors: ", r));
    }
}
