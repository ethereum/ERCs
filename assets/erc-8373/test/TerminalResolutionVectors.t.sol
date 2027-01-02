// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {Test, console} from "forge-std/Test.sol";
import {PQCutoffEnforcer} from "../src/PQCutoffEnforcer.sol";
import {PQDecision, PQEvidence, PQReason, PQRule} from "../src/IPQKeyBindingConsumer.sol";
import {TerminalSubstrate, TerminalSigVerifier} from "./TerminalMocks.sol";

/// @notice Drives the enforcer with `terminal_resolution_check.py`'s file and the resolution cases of
///         `terminal_signer_check.py`'s file, and requires the reference decision on every case in
///         scope. A case out of scope is skipped by a named rule, and the counts are pinned, so a
///         case added to a file fails here until it is placed.
/// @dev    Each case is built as it would happen on the chain: bindings anchored at their times and
///         admitted once the terminal history covers them, terminal records recorded at their anchor
///         times with the tip's signature, then the artifact decided with the block at the case's
///         checkpoint. A record the registry chain does not show (`anchor` not `verified`) is never
///         recorded here, which is what it means on-chain. Authority: `verified` is the tip's valid
///         signature, `refuted` a failing one, `unverifiable` a verifier that cannot answer.
contract TerminalResolutionVectorsTest is Test {
    string constant RESOLUTION = "pq-key-binding-v1.terminal-resolution-vectors.json";
    string constant SIGNER = "pq-key-binding-v1.terminal-signer-vectors.json";
    address constant CLASSICAL = 0xFf9a176577Fb42b6bc9c19fd05a241e8fCd0ca14;
    address constant REGISTRY = 0x8004A169FB4a3325136EB29fA0ceB6D2e539a432;
    uint256 constant AGENT_ID = 8;

    string json;
    string[] numericThrough; // case names whose history_through is a number, not null

    struct Binding {
        bytes32 ca;
        uint64 anchorTime;
        uint64 B;
        bool hasR;
        uint64 R;
        bytes key;
        bool admitted;
    }

    struct Rec {
        string kind;
        uint64 anchorTime;
        bool shown; // anchor verified on the registry chain
        string authority;
        string signedBy; // "" when the file stipulates authority instead
        bool namesOther;
        bool done;
    }

    // ── Suites ───────────────────────────────────────────────────────────────

    function test_terminal_resolution_vectors() public {
        json = vm.readFile(RESOLUTION);
        _loadNumericThrough(".cases");
        (uint256 covered, uint256 skipped, uint256 bad) = _runAll(".cases");
        console.log("terminal-resolution: covered %d, skipped %d, mismatched %d", covered, skipped, bad);
        assertEq(bad, 0, "the enforcer differs from terminal_resolution_check.py");
        assertEq(covered, 37, "covered");
        assertEq(skipped, 26, "skipped");
    }

    function test_terminal_signer_resolution_vectors() public {
        json = vm.readFile(SIGNER);
        _loadNumericThrough(".resolution_cases");
        (uint256 covered, uint256 skipped, uint256 bad) = _runAll(".resolution_cases");
        console.log("terminal-signer resolution: covered %d, skipped %d, mismatched %d", covered, skipped, bad);
        assertEq(bad, 0, "the enforcer differs from terminal_signer_check.py");
        assertEq(covered, 5, "covered");
        assertEq(skipped, 4, "skipped");
    }

    /// The admission half of the signer file runs gate() against a transfer of the identity at a
    /// position. This enforcer fixes the owner at deployment and has no transfers, so every case is
    /// out of scope. They are counted so a new one cannot slip in unseen.
    function test_terminal_signer_admission_vectors_are_out_of_scope() public {
        json = vm.readFile(SIGNER);
        uint256 n;
        while (vm.keyExistsJson(json, string.concat(".cases[", vm.toString(n), "].transfer.position"))) n++;
        console.log("terminal-signer admission: covered 0, skipped %d (transfer of the identity)", n);
        assertEq(n, 14);
    }

    // ── Driver ───────────────────────────────────────────────────────────────

    function _runAll(string memory section) internal returns (uint256 covered, uint256 skipped, uint256 bad) {
        for (uint256 i = 0; vm.keyExistsJson(json, string.concat(section, "[", vm.toString(i), "].name")); i++) {
            string memory c = string.concat(section, "[", vm.toString(i), "]");
            string memory name = vm.parseJsonString(json, string.concat(c, ".name"));
            string memory why = _skipReason(c);
            if (bytes(why).length != 0) {
                skipped++;
                console.log("SKIP %s: %s", name, why);
                continue;
            }
            covered++;
            if (!_decide(c, name)) {
                bad++;
                console.log("BAD  %s", name);
            }
        }
    }

    /// @dev The rules that put a case out of scope, in the order checked.
    function _skipReason(string memory c) internal view returns (string memory) {
        if (_len(c, ".recoveries", ".lift_mark") != 0) {
            return "fleet recovery and its lift are not implemented; an incident here never lifts";
        }
        if (vm.keyExistsJson(json, string.concat(c, ".held_rotations[0]"))) {
            return "held rotation: ownership is fixed at deployment, so no rotation is ever held";
        }
        if (vm.keyExistsJson(json, string.concat(c, ".monotonic_timestamps"))
                && !vm.parseJsonBool(json, string.concat(c, ".monotonic_timestamps"))) {
            return "the chain's timestamp rule is a deployment property, not an input the contract reads";
        }
        if (vm.keyExistsJson(json, string.concat(c, ".fleet_route"))
                && vm.parseJsonBool(json, string.concat(c, ".fleet_route"))) {
            return "fleet recovery route not implemented";
        }
        for (uint256 k = 0; k < _len(c, ".terminal_records", ".kind"); k++) {
            string memory a = vm.parseJsonString(json, string.concat(c, ".terminal_records[", vm.toString(k), "].anchor"));
            if (_eq(a, "unverifiable")) return "anchor finality is an off-chain read; on-chain the record is in the chain or not";
        }
        return "";
    }

    function _decide(string memory c, string memory name) internal returns (bool) {
        bool registry = !vm.keyExistsJson(json, string.concat(c, ".registry"))
            || vm.parseJsonBool(json, string.concat(c, ".registry"));
        TerminalSubstrate sub = new TerminalSubstrate();
        TerminalSigVerifier ver = new TerminalSigVerifier();
        PQCutoffEnforcer enf =
            new PQCutoffEnforcer(type(uint64).max, sub, ver, CLASSICAL, registry ? REGISTRY : address(0), AGENT_ID);

        Binding[] memory chain = _readChain(c);
        Rec[] memory recs = _readRecords(c);
        uint64 t = uint64(vm.parseJsonUint(json, string.concat(c, ".artifact_anchor_time")));
        uint64 latest = t;
        for (uint256 k = 0; k < chain.length; k++) {
            sub.anchor(chain[k].ca, chain[k].anchorTime, CLASSICAL);
            if (chain[k].B > latest) latest = chain[k].B;
            if (chain[k].hasR && chain[k].R > latest) latest = chain[k].R;
        }
        for (uint256 k = 0; k < recs.length; k++) {
            if (recs[k].anchorTime > latest) latest = recs[k].anchorTime;
        }

        _replay(enf, ver, chain, recs);
        _revoke(enf, sub, chain);

        // The checkpoint: the block the decision is made in.
        vm.warp(_isNumericThrough(name) ? vm.parseJsonUint(json, string.concat(c, ".history_through")) : latest + 2);
        bytes32 art = keccak256(abi.encode("artifact", name));
        sub.anchor(art, t, CLASSICAL);
        return _matches(enf, art, t, string.concat(c, ".expected"));
    }

    /// @dev Bindings are admitted one second after their anchor (the history must cover t_b) and
    ///      records at their anchor time, in time order, a record first on a tie.
    function _replay(PQCutoffEnforcer enf, TerminalSigVerifier ver, Binding[] memory chain, Rec[] memory recs)
        internal
    {
        uint256 nextB;
        bytes32 prev;
        while (true) {
            uint256 r = type(uint256).max;
            uint64 rt = type(uint64).max;
            for (uint256 k = 0; k < recs.length; k++) {
                if (!recs[k].done && recs[k].anchorTime < rt) (r, rt) = (k, recs[k].anchorTime);
            }
            uint64 bt = nextB < chain.length ? chain[nextB].anchorTime + 1 : type(uint64).max;
            if (r == type(uint256).max && nextB == chain.length) break;
            if (r != type(uint256).max && rt <= bt) {
                vm.warp(rt);
                _record(enf, ver, chain, recs[r]);
                recs[r].done = true;
            } else {
                Binding memory b = chain[nextB];
                if (block.timestamp < bt) vm.warp(bt);
                vm.prank(CLASSICAL);
                try enf.registerBindingWithActivation(b.ca, prev, b.key, b.B != b.anchorTime, b.B) {
                    chain[nextB].admitted = true;
                    prev = b.ca;
                } catch {}
                nextB++;
            }
        }
    }

    function _record(PQCutoffEnforcer enf, TerminalSigVerifier ver, Binding[] memory chain, Rec memory r)
        internal
    {
        if (!r.shown) return; // the registry chain does not show it: nothing is anchored here
        (bool hasTip, uint256 tip) = _tipNow(chain);
        if (!hasTip) return;
        bytes32 named = r.namesOther ? keccak256("a superseded binding") : chain[tip].ca;
        bytes memory sig;
        if (_eq(r.authority, "unverifiable")) {
            sig = ver.UNAVAILABLE();
        } else if (bytes(r.signedBy).length != 0) {
            if (_eq(r.signedBy, "binding_pq")) sig = ver.sign(enf.terminalMessage(r.kind, named), chain[tip].key);
            else if (_eq(r.signedBy, "binding_pq_invalid")) sig = hex"bad5";
            // "classical": no signature at all
        } else if (_eq(r.authority, "verified")) {
            sig = ver.sign(enf.terminalMessage(r.kind, named), chain[tip].key);
        } else {
            sig = hex"bad5"; // refuted: a signature that fails
        }
        vm.prank(CLASSICAL);
        try enf.recordTerminal(named, r.kind, sig) {} catch {}
    }

    function _revoke(PQCutoffEnforcer enf, TerminalSubstrate sub, Binding[] memory chain) internal {
        for (uint256 k = 0; k < chain.length; k++) {
            if (!chain[k].hasR || !chain[k].admitted) continue;
            bytes32 rec = keccak256(abi.encode("revocation", chain[k].ca));
            sub.anchor(rec, chain[k].R, CLASSICAL);
            enf.revokeBinding(chain[k].ca, rec);
        }
    }

    /// @dev The state is never read from a reason string: in_force and pre_baseline are told apart by
    ///      the cutoff rule that admitted, and the binding by inForceBindingAt.
    function _matches(PQCutoffEnforcer enf, bytes32 art, uint64 t, string memory e) internal view returns (bool) {
        (PQDecision d, PQEvidence ev, PQReason r, PQRule rule) = enf.verifyArtifact(art, "");
        bytes32 inForce = enf.inForceBindingAt(t);
        string memory state = vm.parseJsonString(json, string.concat(e, ".state"));
        if (_eq(state, "in_force")) {
            bytes32 want = keccak256(bytes(vm.parseJsonString(json, string.concat(e, ".binding"))));
            return d == PQDecision.Admit && ev == PQEvidence.Verified && rule == PQRule.AnchoredBeforeCutoff
                && inForce == want;
        }
        if (_eq(state, "pre_baseline")) {
            return d == PQDecision.Admit && rule == PQRule.PreBaselineLegacyAdmit && inForce == bytes32(0);
        }
        if (_eq(state, "authority_revoked")) {
            return d == PQDecision.Refuse && ev == PQEvidence.Refuted && inForce == bytes32(0)
                && (rule == PQRule.NoInForceBinding || rule == PQRule.TerminalAuthorityEnded);
        }
        if (_eq(state, "unverifiable")) {
            string memory reason = vm.parseJsonString(json, string.concat(e, ".reason"));
            return d == PQDecision.Refuse && ev == PQEvidence.Unverifiable && inForce == bytes32(0)
                && r == _reasonOf(reason);
        }
        revert(string.concat("unknown expected state ", state));
    }

    function _reasonOf(string memory s) internal pure returns (PQReason) {
        if (_eq(s, "terminal_history_unverifiable")) return PQReason.TerminalHistoryUnverifiable;
        if (_eq(s, "terminal_authority_unverifiable")) return PQReason.TerminalAuthorityUnverifiable;
        if (_eq(s, "terminal_subtype_unknown")) return PQReason.TerminalSubtypeUnknown;
        revert(string.concat("no on-chain reason for ", s));
    }

    // ── Reading a case ───────────────────────────────────────────────────────

    function _readChain(string memory c) internal view returns (Binding[] memory chain) {
        chain = new Binding[](_len(c, ".chain", ".id"));
        for (uint256 k = 0; k < chain.length; k++) {
            string memory p = string.concat(c, ".chain[", vm.toString(k), "]");
            string memory id = vm.parseJsonString(json, string.concat(p, ".id"));
            chain[k].ca = keccak256(bytes(id));
            chain[k].B = uint64(vm.parseJsonUint(json, string.concat(p, ".B")));
            // `anchor` is given only where activation is delayed; otherwise B is the anchor time.
            chain[k].anchorTime = vm.keyExistsJson(json, string.concat(p, ".anchor"))
                ? uint64(vm.parseJsonUint(json, string.concat(p, ".anchor")))
                : chain[k].B;
            if (vm.keyExistsJson(json, string.concat(p, ".R"))) {
                chain[k].hasR = true;
                chain[k].R = uint64(vm.parseJsonUint(json, string.concat(p, ".R")));
            }
            chain[k].key = vm.keyExistsJson(json, string.concat(p, ".key"))
                ? bytes(vm.parseJsonString(json, string.concat(p, ".key")))
                : bytes(string.concat("pq-", id));
        }
    }

    function _readRecords(string memory c) internal view returns (Rec[] memory recs) {
        recs = new Rec[](_len(c, ".terminal_records", ".kind"));
        for (uint256 k = 0; k < recs.length; k++) {
            string memory p = string.concat(c, ".terminal_records[", vm.toString(k), "]");
            recs[k].kind = vm.parseJsonString(json, string.concat(p, ".kind"));
            recs[k].anchorTime = uint64(vm.parseJsonUint(json, string.concat(p, ".anchor_time")));
            recs[k].shown = _eq(vm.parseJsonString(json, string.concat(p, ".anchor")), "verified");
            recs[k].authority = vm.parseJsonString(json, string.concat(p, ".authority"));
            if (vm.keyExistsJson(json, string.concat(p, ".signed_by"))) {
                recs[k].signedBy = vm.parseJsonString(json, string.concat(p, ".signed_by"));
            }
            recs[k].namesOther = vm.keyExistsJson(json, string.concat(p, ".authority_binding"))
                && !_eq(vm.parseJsonString(json, string.concat(p, ".authority_binding")), "tip");
        }
    }

    /// @dev Foundry decodes JSON null and 0 alike, and `history_through: 0` is a real checkpoint, so
    ///      the numeric ones are found by a filter that null does not pass.
    function _loadNumericThrough(string memory section) internal {
        delete numericThrough;
        bytes memory raw = vm.parseJson(json, string.concat("$", section, "[?(@.history_through >= 0)].name"));
        // No match decodes as a single null word, not as an empty list.
        if (raw.length <= 32) return;
        string[] memory names = abi.decode(raw, (string[]));
        for (uint256 i = 0; i < names.length; i++) numericThrough.push(names[i]);
    }

    function _isNumericThrough(string memory name) internal view returns (bool) {
        for (uint256 i = 0; i < numericThrough.length; i++) if (_eq(numericThrough[i], name)) return true;
        return false;
    }

    function _tipNow(Binding[] memory chain) internal view returns (bool, uint256) {
        for (uint256 k = chain.length; k > 0; k--) {
            if (chain[k - 1].admitted && chain[k - 1].anchorTime <= block.timestamp) return (true, k - 1);
        }
        return (false, 0);
    }

    function _len(string memory c, string memory arr, string memory member) internal view returns (uint256 n) {
        while (vm.keyExistsJson(json, string.concat(c, arr, "[", vm.toString(n), "]", member))) n++;
    }

    function _eq(string memory a, string memory b) internal pure returns (bool) {
        return keccak256(bytes(a)) == keccak256(bytes(b));
    }
}
