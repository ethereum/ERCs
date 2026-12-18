#!/usr/bin/env python3
"""Writes pq-key-binding-v1.terminal-resolution-vectors.json. Expected values are written by hand from the text of
"Terminal records in resolution" and "Where terminal records are anchored"; this script only lays them out.

Three independent evidence inputs per case:
  - anchor, per record: "verified" (the registry chain shows it at its position), "refuted" (it doesn't, or the
    record is on another chain / has no on-chain position);
  - authority, per record: "verified" | "unverifiable" | "refuted" (signer entitlement at the position; stipulated;
    the signer rule has its own vectors, pq-key-binding-v1.terminal-signer-vectors.json);
  - completeness, per case: "history_through", the timestamp of the authenticated finalized checkpoint block at which
    the consumer established the terminal history; it covers artifacts anchored strictly before that timestamp. null =
    established for any t. "registry": false marks an identity whose subject names no registry (history empty by
    construction). "monotonic_timestamps": false marks a registry chain without a non-decreasing-timestamp guarantee, on
    which completeness cannot be established. Standard library.
"""
import json, os
G = [{"id": "g0", "B": 100}, {"id": "g1", "B": 200}]
def chain(*extra): return G + list(extra)
B = {"id": "b", "B": 500}; C = {"id": "c", "B": 800}
def T(kind, t, auth="verified", anchor="verified"): return {"kind": kind, "anchor_time": t, "anchor": anchor, "authority": auth}
def art(t, state, binding=None, reason=None):
    e = {"state": state}
    if binding: e["binding"] = binding
    if reason: e["reason"] = reason
    return {"t": t, "expected": e}
UV = dict(reason="terminal_authority_unverifiable"); HU = dict(reason="terminal_history_unverifiable"); SU = dict(reason="terminal_subtype_unknown")
groups = [
 ("owner_verified", "verified terminal_owner at 300: before, at (tie) and after", chain(), [T("terminal_owner", 300)], [], None,
  [art(250, "in_force", "g1"), art(300, "authority_revoked"), art(400, "authority_revoked")]),
 ("owner_then_successor", "a binding after a verified terminal_owner never governs", chain(B), [T("terminal_owner", 300)], [], None,
  [art(600, "authority_revoked")]),
 ("owner_not_liftable", "a recovery record next to a verified terminal_owner lifts nothing", chain(B), [T("terminal_owner", 300)],
  [{"lift_mark": 300, "successor": "b"}], None, [art(600, "authority_revoked")]),
 ("incident_no_recovery", "verified terminal_incident at 300, never lifted", chain(), [T("terminal_incident", 300)], [], None,
  [art(150, "in_force", "g0"), art(400, "authority_revoked")]),
 ("incident_recovered", "incident at 300, recovery with lift mark 300 admits b (B 500)", chain(B), [T("terminal_incident", 300)],
  [{"lift_mark": 300, "successor": "b"}], None,
  [art(250, "in_force", "g1"), art(300, "authority_revoked"), art(450, "authority_revoked"), art(500, "in_force", "b"), art(600, "in_force", "b")]),
 ("rotation_after_recovery", "after a recovery, ordinary resolution governs: a later rotation c (B 800) of b takes over",
  chain(B, C), [T("terminal_incident", 300)], [{"lift_mark": 300, "successor": "b"}], None,
  [art(600, "in_force", "b"), art(900, "in_force", "c")]),
 ("incident_after_lift", "a second incident at 700, after the lift mark, closes the identity again", chain(B),
  [T("terminal_incident", 300), T("terminal_incident", 700)], [{"lift_mark": 300, "successor": "b"}], None,
  [art(650, "in_force", "b"), art(700, "authority_revoked")]),
 ("authority_unverifiable", "anchor verified at 300, signer authority cannot be checked: decides from its anchor time", chain(),
  [T("terminal_owner", 300, "unverifiable")], [], None,
  [art(250, "in_force", "g1"), art(300, "unverifiable", **UV), art(400, "unverifiable", **UV)]),
 ("authority_refuted", "anchor verified, authority refuted", chain(), [T("terminal_owner", 300, "refuted")], [], None,
  [art(400, "in_force", "g1")]),
 ("unverifiable_beats_verified", "verified terminal_owner at 200 and an authority-unverifiable record at 300", chain(),
  [T("terminal_owner", 200), T("terminal_incident", 300, "unverifiable")], [], None,
  [art(250, "authority_revoked"), art(400, "unverifiable", **UV)]),
 ("subtype_unknown", "a verified record with a subtype this ERC does not define: unverifiable, neither ended nor in force", chain(),
  [T("terminal_retired_v2", 300)], [], None,
  [art(250, "in_force", "g1"), art(300, "unverifiable", **SU), art(400, "unverifiable", **SU)]),
 ("subtype_unknown_refuted", "an unknown subtype whose authority is refuted has no effect", chain(),
  [T("terminal_retired_v2", 300, "refuted")], [], None, [art(400, "in_force", "g1")]),
 ("owner_beats_subtype_unknown", "a verified terminal_owner decides before an unknown subtype (admission 6(a) before 6(b))", chain(),
  [T("terminal_owner", 200), T("terminal_retired_v2", 300)], [], None,
  [art(250, "authority_revoked"), art(400, "authority_revoked")]),
 ("subtype_unknown_beats_incident", "an unknown subtype decides before an unlifted terminal_incident (admission 6(b) before 6(c))", chain(),
  [T("terminal_incident", 200), T("terminal_retired_v2", 300)], [], None,
  [art(250, "authority_revoked"), art(400, "unverifiable", **SU)]),
 ("anchor_refuted", "a terminal_owner the registry chain does not show (or anchored on another chain): refuted, no effect", chain(),
  [T("terminal_owner", 300, anchor="refuted")], [], None, [art(400, "in_force", "g1")]),
 ("anchor_refuted_authority_unverifiable", "an anchor-refuted record is dropped before its authority matters", chain(),
  [T("terminal_owner", 300, "unverifiable", anchor="refuted")], [], None, [art(400, "in_force", "g1")]),
 ("history_incomplete", "the terminal history cannot be established at all", chain(), [], [], 0,
  [art(150, "unverifiable", **HU), art(400, "unverifiable", **HU)]),
 ("history_through_prior_state", "history established through 500 (prior verified state); chain unreadable beyond it", chain(),
  [T("terminal_owner", 300)], [], 500,
  [art(250, "in_force", "g1"), art(400, "authority_revoked"), art(600, "unverifiable", **HU)]),
 ("checkpoint_boundary", "checkpoint block timestamp 500: an artifact at exactly 500 needs a later checkpoint (a later block may share the timestamp)",
  chain(), [T("terminal_owner", 300)], [], 500,
  [art(499, "authority_revoked"), art(500, "unverifiable", **HU)]),
 ("timestamps_unguaranteed", "a registry chain whose consensus does not guarantee non-decreasing timestamps: completeness cannot be established",
  chain(), [T("terminal_owner", 300)], [], 500, [art(250, "unverifiable", **HU), art(400, "unverifiable", **HU)]),
 ("no_registry", "an identity whose subject names no registry: terminal history empty by construction, artifacts resolve normally",
  chain(), [], [], 0, [art(150, "in_force", "g0"), art(400, "in_force", "g1")]),
 # A1 (CryptoGeekPT at faf01463): a recovery to the predecessor's PQ key is refused at admission (7)(i), so a lift
 # needs a distinct key. Positive fixture: distinct-key recovery admitted, the window still decides. Negative: the
 # same-key recovery is refused, so nothing is lifted and b is never in the admitted chain.
 ("distinct_key_recovery", "an admitted recovery commits to a PQ key different from g1's ((7)(i)): the window [300, 500) still decides",
  [{"id": "g0", "B": 100, "key": "k0"}, {"id": "g1", "B": 200, "key": "k1"}, {"id": "b", "B": 500, "key": "k2"}],
  [T("terminal_incident", 300)], [{"lift_mark": 300, "successor": "b"}], None,
  [art(250, "in_force", "g1"), art(450, "authority_revoked"), art(600, "in_force", "b")]),
 ("same_key_recovery_refused", "a recovery to g1's own PQ key is refused at (7)(i): no successor is admitted and the incident is never lifted",
  [{"id": "g0", "B": 100, "key": "k0"}, {"id": "g1", "B": 200, "key": "k1"}],
  [T("terminal_incident", 300)], [], None,
  [art(250, "in_force", "g1"), art(450, "authority_revoked"), art(600, "authority_revoked")]),
 ("recovery_before_activation", "b is admitted by recovery at 400 with activated_at 500: the incident still decides until b's activation boundary",
  chain({"id": "b", "anchor": 400, "B": 500}), [T("terminal_incident", 300)], [{"lift_mark": 300, "successor": "b"}], None,
  [art(400, "authority_revoked"), art(499, "authority_revoked"), art(500, "in_force", "b")]),
 ("revocation_unchanged", "g1 revoked at 250, terminal_owner at 300: revocation still decides before the terminal",
  [{"id": "g0", "B": 100}, {"id": "g1", "B": 200, "R": 250}], [T("terminal_owner", 300)], [], None,
  [art(240, "in_force", "g1"), art(260, "authority_revoked"), art(400, "authority_revoked")]),
 # Rule 5, held rotations (Rotation after a transfer; CryptoGeekPT's G1 at e958a75f): a rotation whose ownership at
 # its position is not established is never admitted, and holds artifacts at or after its anchor time.
 ("held_rotation", "a rotation anchored at 200 whose ownership is not established: artifacts at or after 200 are unverifiable, never resolved to g0",
  [{"id": "g0", "B": 100}], [], [], None,
  [art(150, "in_force", "g0"), art(200, "unverifiable", reason="rotation_ownership_unverifiable"), art(300, "unverifiable", reason="rotation_ownership_unverifiable")], [200]),
 ("held_rotation_after_terminal_owner", "terminal_owner at 150, held rotation at 200: rule 2 decides first, the identity stays retired",
  [{"id": "g0", "B": 100}], [T("terminal_owner", 150)], [], None,
  [art(120, "in_force", "g0"), art(250, "authority_revoked")], [200]),
 ("held_rotation_position_not_final", "a held rotation whose ownership depends on a position not yet final keeps that reason (A6)",
  [{"id": "g0", "B": 100}], [], [], None,
  [art(150, "in_force", "g0"), art(250, "unverifiable", reason="position_not_final")], [200], "position_not_final"),
 ("held_rotation_under_incident", "unlifted terminal_incident at 150, held rotation at 200: rule 4 decides first",
  [{"id": "g0", "B": 100}], [T("terminal_incident", 150)], [], None,
  [art(250, "authority_revoked")], [200]),
]
cases = []
for g in groups:
    gid, desc, ch, terms, recs, through, arts = g[:7]
    held = g[7] if len(g) > 7 else None
    held_reason = g[8] if len(g) > 8 else None
    for i, a in enumerate(arts):
        case = {"name": f"{gid}#{i}", "description": desc, "registry": gid != "no_registry", "monotonic_timestamps": gid != "timestamps_unguaranteed", "history_through": through, "chain": ch,
                "terminal_records": terms, "recoveries": recs, "artifact_anchor_time": a["t"], "expected": a["expected"]}
        if held is not None:
            case["held_rotations"] = held
        if held_reason is not None:
            case["held_rotation_reason"] = held_reason
        cases.append(case)
out = {"description": "ERC-8373 Terminal records in resolution (on #2361): how terminal records change the in-force "
       "state an artifact resolves to. Three independent inputs: anchor evidence per record (terminal records are anchored "
       "on the registry's chain), signer authority per record (stipulated here; the signer rule is set by Signer of a terminal record and has its own vectors), and the consumer's "
       "terminal-history completeness (history_through). Anchor times stand in for proven, final anchors. "
       "held_rotations, when present, lists the anchor times of rotations whose ownership at their position is not established (rule 5); "
       "held_rotation_reason, when present, is the reason their ownership check gave (otherwise rotation_ownership_unverifiable).",
       "profile": "pq_key_binding.v1", "cases": cases}
p = os.path.join(os.path.dirname(os.path.abspath(__file__)), "pq-key-binding-v1.terminal-resolution-vectors.json")
json.dump(out, open(p, "w"), indent=1); open(p, "a").write("\n")
print(f"{len(cases)} cases -> {os.path.basename(p)}")
