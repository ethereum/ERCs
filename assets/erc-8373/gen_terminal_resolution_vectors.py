#!/usr/bin/env python3
"""Writes pq-key-binding-v1.terminal-resolution-vectors.json. Expected values are written by hand from the text of
"Terminal records in resolution"; this script only lays them out. Standard library only."""
import json, os
G = [{"id": "g0", "B": 100}, {"id": "g1", "B": 200}]
def chain(*extra): return G + list(extra)
B = {"id": "b", "B": 500}
def T(kind, t, auth="verified"): return {"kind": kind, "anchor_time": t, "authority": auth}
def art(t, state, binding=None, reason=None, cand=0):
    e = {"state": state}
    if binding: e["binding"] = binding
    if reason: e["reason"] = reason
    if cand: e["unresolved_candidates"] = cand
    return {"t": t, "expected": e}
C = {"id": "c", "B": 800}
U = ("unverifiable", None, "terminal_authority_unverifiable")
groups = [
 ("owner_verified", "verified terminal_owner at 300: before, at (tie) and after", chain(), [T("terminal_owner", 300)], [],
  [art(250, "in_force", "g1"), art(300, "authority_revoked"), art(400, "authority_revoked")]),
 ("owner_then_successor", "a binding after a verified terminal_owner never governs", chain(B), [T("terminal_owner", 300)], [],
  [art(600, "authority_revoked")]),
 ("owner_not_liftable", "a recovery record next to a verified terminal_owner lifts nothing", chain(B), [T("terminal_owner", 300)],
  [{"lift_mark": 300, "successor": "b"}],
  [art(600, "authority_revoked")]),
 ("incident_no_recovery", "verified terminal_incident at 300, never lifted", chain(), [T("terminal_incident", 300)], [],
  [art(150, "in_force", "g0"), art(400, "authority_revoked")]),
 ("incident_recovered", "incident at 300, recovery with lift mark 300 admits b (B 500)", chain(B), [T("terminal_incident", 300)],
  [{"lift_mark": 300, "successor": "b"}],
  [art(250, "in_force", "g1"), art(300, "authority_revoked"), art(450, "authority_revoked"), art(500, "in_force", "b"), art(600, "in_force", "b")]),
 ("incident_after_lift", "a second incident at 700, after the lift mark, closes the identity again", chain(B),
  [T("terminal_incident", 300), T("terminal_incident", 700)], [{"lift_mark": 300, "successor": "b"}],
  [art(650, "in_force", "b"), art(700, "authority_revoked")]),
 ("unverifiable_record", "terminal_owner at 300 whose authority cannot be checked", chain(), [T("terminal_owner", 300, "unverifiable")], [],
  [art(250, "in_force", "g1"), art(300, *U[:2], reason=U[2]), art(400, *U[:2], reason=U[2])]),
 ("refuted_record", "terminal_owner at 300 whose authority is refuted", chain(), [T("terminal_owner", 300, "refuted")], [],
  [art(400, "in_force", "g1")]),
 ("unverifiable_beats_verified", "verified terminal_owner at 200 and an unverifiable record at 300", chain(),
  [T("terminal_owner", 200), T("terminal_incident", 300, "unverifiable")], [],
  [art(250, "authority_revoked"), art(400, *U[:2], reason=U[2])]),
 ("rotation_after_recovery", "after a recovery, ordinary resolution governs: a later rotation c (B 800) of b takes over",
  chain(B, C), [T("terminal_incident", 300)], [{"lift_mark": 300, "successor": "b"}],
  [art(600, "in_force", "b"), art(900, "in_force", "c")]),
 ("unresolved_candidate", "a terminal_owner whose anchor proof cannot be obtained (claimed 300): not placed, reported on every decision",
  chain(), [T("terminal_owner", 300, "candidate")], [],
  [art(250, "in_force", "g1", cand=1), art(400, "in_force", "g1", cand=1)]),
 ("candidate_next_to_verified", "an unresolved candidate does not mask a verified incident", chain(),
  [T("terminal_incident", 300), T("terminal_owner", 200, "candidate")], [],
  [art(400, "authority_revoked", cand=1)]),
 ("established_unavailable", "a terminal_owner verified earlier whose anchor proof cannot be fetched again: still in the history",
  chain(), [T("terminal_owner", 300, "established")], [],
  [art(250, "in_force", "g1"), art(400, "authority_revoked")]),
 ("history_unestablished", "the terminal records cannot be read at all", chain(), [], [],
  [art(150, "unverifiable", reason="terminal_history_unverifiable"), art(400, "unverifiable", reason="terminal_history_unverifiable")]),
 ("revocation_unchanged", "g1 revoked at 250, terminal_owner at 300: revocation still decides before the terminal",
  [{"id": "g0", "B": 100}, {"id": "g1", "B": 200, "R": 250}], [T("terminal_owner", 300)], [],
  [art(240, "in_force", "g1"), art(260, "authority_revoked"), art(400, "authority_revoked")]),
]
cases = []
for gid, desc, ch, terms, recs, arts in groups:
    for i, a in enumerate(arts):
        cases.append({"name": f"{gid}#{i}", "description": desc, "history": "unverifiable" if gid == "history_unestablished" else "verified",
                      "chain": ch, "terminal_records": terms, "recoveries": recs, "artifact_anchor_time": a["t"], "expected": a["expected"]})
out = {"description": "ERC-8373 Terminal records in resolution (proposed, on #2339): how verified, refuted and unverifiable "
       "terminal records change the in-force state an artifact resolves to. Anchor times stand in for proven anchors; "
       "authority is stipulated per record (which key authenticates an agent_terminal record is OPEN).",
       "profile": "pq_key_binding.v1", "cases": cases}
p = os.path.join(os.path.dirname(os.path.abspath(__file__)), "pq-key-binding-v1.terminal-resolution-vectors.json")
json.dump(out, open(p, "w"), indent=1); open(p, "a").write("\n")
print(f"{len(cases)} cases -> {os.path.basename(p)}")
