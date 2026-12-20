// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {Test, console} from "forge-std/Test.sol";
import {PQCutoffEnforcer} from "../src/PQCutoffEnforcer.sol";
import {PQDecision, PQEvidence, PQRule} from "../src/IPQKeyBindingConsumer.sol";
import {TerminalSubstrate, TerminalSigVerifier} from "./TerminalMocks.sol";

/// @notice The terminal-message, terminal-transfer and successor-paths files against the enforcer.
///         Counts are pinned so a case added to a file fails here until it is placed.
contract TerminalPathsVectorsTest is Test {
    address constant CLASSICAL = 0xFf9a176577Fb42b6bc9c19fd05a241e8fCd0ca14;
    address constant REGISTRY = 0x8004A169FB4a3325136EB29fA0ceB6D2e539a432;

    string json;

    // ── terminal-message ─────────────────────────────────────────────────────

    /// @dev The enforcer never takes a record's bytes: it builds the record from its members with the
    ///      fixed schema and recomputes C. So a record with another schema, or without
    ///      `authority_binding`, cannot be submitted as such. Submitting its signature with the members
    ///      the enforcer does take gives a message the signer never signed, which is refuted: the
    ///      decision matches, and the reason is the signature check, not a malformed-record check.
    function test_terminal_message_vectors() public {
        json = vm.readFile("pq-key-binding-v1.terminal-message-vectors.json");
        uint256 n;
        uint256 reasonsMatched;
        for (; vm.keyExistsJson(json, string.concat(_c(n), ".name")); n++) {
            (bool decisionOk, bool reasonOk) = _message(_c(n));
            assertTrue(decisionOk, vm.parseJsonString(json, string.concat(_c(n), ".name")));
            if (reasonOk) reasonsMatched++;
        }
        console.log("terminal-message: covered %d of %d, reason matched on %d", n, n, reasonsMatched);
        assertEq(n, 7);
        assertEq(reasonsMatched, 5);
    }

    function _message(string memory c) internal returns (bool decisionOk, bool reasonOk) {
        string memory r = string.concat(c, ".record");
        bytes32 tip = _b32(vm.parseJsonString(json, string.concat(c, ".tip_at_position")));
        bytes32 named = vm.keyExistsJson(json, string.concat(r, ".authority_binding"))
            ? _b32(vm.parseJsonString(json, string.concat(r, ".authority_binding")))
            : tip;
        string memory subtype = vm.parseJsonString(json, string.concat(r, ".subtype"));
        (PQCutoffEnforcer enf, bytes memory sig) = _messageEnforcer(c, tip);

        vm.prank(CLASSICAL);
        try enf.recordTerminal(named, subtype, sig) {
            decisionOk = _eq(vm.parseJsonString(json, string.concat(c, ".expected.result")), "verified");
            reasonOk = decisionOk
                && enf.terminalMessage(subtype, named)
                    == _b32(vm.parseJsonString(json, string.concat(c, ".expected.message")));
        } catch (bytes memory err) {
            decisionOk = _eq(vm.parseJsonString(json, string.concat(c, ".expected.result")), "refuted");
            reasonOk = decisionOk && _reasonMatches(c, bytes4(err));
        }
    }

    /// @dev An enforcer for the record's registry and agent, whose tip is `tip_at_position`, and the
    ///      tip key's signature over the message the case says was signed.
    function _messageEnforcer(string memory c, bytes32 tip) internal returns (PQCutoffEnforcer enf, bytes memory sig) {
        string memory r = string.concat(c, ".record");
        TerminalSubstrate sub = new TerminalSubstrate();
        TerminalSigVerifier ver = new TerminalSigVerifier();
        enf = new PQCutoffEnforcer(
            type(uint64).max,
            sub,
            ver,
            CLASSICAL,
            vm.parseAddress(vm.parseJsonString(json, string.concat(r, ".registry"))),
            vm.parseUint(vm.parseJsonString(json, string.concat(r, ".agent_id")))
        );
        sub.anchor(tip, 100, CLASSICAL);
        enf.registerBinding(tip, bytes32(0), "tip-key");
        vm.warp(200);
        sig = ver.sign(_b32(vm.parseJsonString(json, string.concat(c, ".signed_message_hex"))), "tip-key");
    }

    function _reasonMatches(string memory c, bytes4 sel) internal view returns (bool) {
        string memory reason = vm.parseJsonString(json, string.concat(c, ".expected.reason"));
        if (_eq(reason, "terminal_authority_not_tip")) return sel == PQCutoffEnforcer.TerminalAuthorityNotTip.selector;
        if (_eq(reason, "terminal_signature_message_mismatch")) {
            return sel == PQCutoffEnforcer.TerminalSignatureRefuted.selector;
        }
        return false; // terminal_record_malformed has no on-chain counterpart: see above
    }

    // ── terminal-transfer ────────────────────────────────────────────────────

    /// Every case is a binding after a transfer of the identity, ordered against it by position. This
    /// enforcer fixes the owner at deployment and has no transfers, so none is in scope.
    function test_terminal_transfer_vectors_are_out_of_scope() public {
        json = vm.readFile("pq-key-binding-v1.terminal-transfer-vectors.json");
        assertTrue(vm.keyExistsJson(json, ".transfer.position"), "every case runs against one transfer");
        uint256 n;
        while (vm.keyExistsJson(json, string.concat(_c(n), ".name"))) n++;
        console.log("terminal-transfer: covered 0, skipped %d (transfer of the identity)", n);
        assertEq(n, 13);
    }

    // ── successor-paths ──────────────────────────────────────────────────────

    function test_successor_paths_vectors() public {
        json = vm.readFile("pq-key-binding-v1.successor-paths-vectors.json");
        uint256 covered;
        uint256 skipped;

        string[3] memory admission = ["succession_cases", "recovery_distinct_key_cases", "held_rotation_admission_cases"];
        for (uint256 s = 0; s < admission.length; s++) {
            string memory sec = string.concat(".", admission[s]);
            for (uint256 i = 0; vm.keyExistsJson(json, string.concat(sec, "[", vm.toString(i), "].name")); i++) {
                string memory c = string.concat(sec, "[", vm.toString(i), "]");
                string memory why = _admissionSkip(c);
                if (bytes(why).length != 0) {
                    skipped++;
                    console.log("SKIP %s: %s", vm.parseJsonString(json, string.concat(c, ".name")), why);
                    continue;
                }
                covered++;
                assertTrue(_admit(c), vm.parseJsonString(json, string.concat(c, ".name")));
            }
        }

        uint256 finality;
        while (vm.keyExistsJson(json, string.concat(".anchor_finality_cases[", vm.toString(finality), "].name"))) {
            finality++;
        }
        skipped += finality;
        console.log("SKIP %d anchor_finality_cases: an on-chain consumer decides within its own chain", finality);

        for (uint256 i = 0; vm.keyExistsJson(json, string.concat(".rotation_resolution_cases[", vm.toString(i), "].name")); i++) {
            string memory c = string.concat(".rotation_resolution_cases[", vm.toString(i), "]");
            if (!_eq(vm.parseJsonString(json, string.concat(c, ".rotation.ownership")), "owner")) {
                skipped++;
                console.log("SKIP %s: ownership is fixed at deployment", vm.parseJsonString(json, string.concat(c, ".name")));
                continue;
            }
            covered++;
            assertTrue(_rotationResolution(c), vm.parseJsonString(json, string.concat(c, ".name")));
        }

        console.log("successor-paths: covered %d, skipped %d", covered, skipped);
        assertEq(covered, 4, "covered");
        assertEq(skipped, 58, "skipped");
    }

    /// @dev In scope: an ordinary rotation by the owner, with nothing this enforcer does not model.
    function _admissionSkip(string memory c) internal view returns (string memory) {
        string memory b = string.concat(c, ".binding");
        if (vm.keyExistsJson(json, string.concat(b, ".anchor_final"))
                && !vm.parseJsonBool(json, string.concat(b, ".anchor_final"))) {
            return "anchor finality is an off-chain read";
        }
        if (vm.keyExistsJson(json, string.concat(c, ".transfers[0]"))) return "transfer of the identity";
        if (vm.parseJson(json, string.concat(b, ".succession_transfer")).length > 32) return "succession";
        if (vm.parseJson(json, string.concat(c, ".recovery")).length > 32) return "fleet recovery";
        if (vm.keyExistsJson(json, string.concat(c, ".held_rotations[0]"))) return "held rotation";
        if (vm.parseJsonBool(json, string.concat(c, ".terminal.terminal_owner"))
                || vm.parseJsonBool(json, string.concat(c, ".terminal.unlifted_incident"))) {
            return "terminal state given as an input, not records";
        }
        if (!_eq(vm.parseJsonString(json, string.concat(b, ".possession")), "verified")
                || !_eq(vm.parseJsonString(json, string.concat(b, ".continuity_signature")), "predecessor_pq")) {
            return "PQ possession and continuity are delegated off-chain";
        }
        return "";
    }

    function _admit(string memory c) internal returns (bool) {
        TerminalSubstrate sub = new TerminalSubstrate();
        PQCutoffEnforcer enf =
            new PQCutoffEnforcer(type(uint64).max, sub, new TerminalSigVerifier(), CLASSICAL, REGISTRY, 1);
        bytes32 tip = keccak256(bytes(vm.parseJsonString(json, string.concat(c, ".tip.id"))));
        bytes32 b = keccak256(bytes(vm.parseJsonString(json, string.concat(c, ".binding.id"))));
        uint64 tipAt = uint64(vm.parseJsonUint(json, string.concat(c, ".tip.anchor_time")));
        uint64 bAt = uint64(vm.parseJsonUint(json, string.concat(c, ".binding.anchor_time")));
        sub.anchor(tip, tipAt, CLASSICAL);
        sub.anchor(b, bAt, CLASSICAL);
        enf.registerBinding(tip, bytes32(0), "tip-key");
        vm.warp((bAt > tipAt ? bAt : tipAt) + 1);

        bool admitWanted = _eq(vm.parseJsonString(json, string.concat(c, ".expected.decision")), "admit");
        bytes32 pred = keccak256(bytes(vm.parseJsonString(json, string.concat(c, ".binding.predecessor"))));
        try enf.registerBinding(b, pred, "b-key") {
            return admitWanted;
        } catch {
            return !admitWanted && _eq(vm.parseJsonString(json, string.concat(c, ".expected.evidence")), "refuted");
        }
    }

    function _rotationResolution(string memory c) internal returns (bool) {
        TerminalSubstrate sub = new TerminalSubstrate();
        PQCutoffEnforcer enf =
            new PQCutoffEnforcer(type(uint64).max, sub, new TerminalSigVerifier(), CLASSICAL, REGISTRY, 1);
        bytes32 prev;
        uint64 latest = uint64(vm.parseJsonUint(json, string.concat(c, ".artifact_anchor_time")));
        for (uint256 k = 0; vm.keyExistsJson(json, string.concat(c, ".chain[", vm.toString(k), "].id")); k++) {
            string memory p = string.concat(c, ".chain[", vm.toString(k), "]");
            bytes32 ca = keccak256(bytes(vm.parseJsonString(json, string.concat(p, ".id"))));
            uint64 at = uint64(vm.parseJsonUint(json, string.concat(p, ".B")));
            sub.anchor(ca, at, CLASSICAL);
            if (block.timestamp <= at) vm.warp(at + 1);
            enf.registerBinding(ca, prev, abi.encode(ca));
            prev = ca;
            if (at > latest) latest = at;
        }
        vm.warp(latest + 2);
        uint64 t = uint64(vm.parseJsonUint(json, string.concat(c, ".artifact_anchor_time")));
        bytes32 art = keccak256("artifact");
        sub.anchor(art, t, CLASSICAL);
        (PQDecision d, PQEvidence e,, PQRule rule) = enf.verifyArtifact(art, "");
        bytes32 want = keccak256(bytes(vm.parseJsonString(json, string.concat(c, ".expected.binding"))));
        return d == PQDecision.Admit && e == PQEvidence.Verified && rule == PQRule.AnchoredBeforeCutoff
            && enf.inForceBindingAt(t) == want;
    }

    // ── helpers ──────────────────────────────────────────────────────────────

    function _c(uint256 i) internal pure returns (string memory) {
        return string.concat(".cases[", vm.toString(i), "]");
    }

    function _b32(string memory hex64) internal pure returns (bytes32) {
        return vm.parseBytes32(string.concat("0x", hex64));
    }

    function _eq(string memory a, string memory b) internal pure returns (bool) {
        return keccak256(bytes(a)) == keccak256(bytes(b));
    }
}
