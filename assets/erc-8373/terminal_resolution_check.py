#!/usr/bin/env python3
"""Reproduces pq-key-binding-v1.terminal-resolution-vectors.json: the in-force state of Rotation, revocation, and
in-force resolution, then Terminal records in resolution (rules 1-4) on top. Standard library only.

usage: python3 terminal_resolution_check.py [vectors.json] [--mutants]
"""
import json, os, sys
HERE = os.path.dirname(os.path.abspath(__file__))


def base(chain, t):
    if t < chain[0]["B"]:
        return {"state": "pre_baseline"}
    gov = [b for b in chain if b["B"] <= t][-1]
    if "R" in gov and gov["R"] <= t:
        return {"state": "authority_revoked"}
    return {"state": "in_force", "binding": gov["id"]}


def resolve(c, established_as_candidate=False, pin_successor=False, candidate_by_claim=False, candidate_holds_all=False, candidate_unreported=False,
            history_ignored=False, tie_exclusive=False, window_reopens=False, hold_earlier=False, refuted_applies=False,
            owner_liftable=False, late_incident_lifted=False, verified_first=False, ignore_terminality=False):
    t, chain = c["artifact_anchor_time"], c["chain"]
    if c.get("history", "verified") != "verified" and not history_ignored:
        return {"state": "unverifiable", "reason": "terminal_history_unverifiable"}
    recs_all = [dict(r, authority=("candidate" if established_as_candidate else "verified"))
                if r["authority"] == "established" else r for r in c["terminal_records"]]
    cands = [r for r in recs_all if r["authority"] == "candidate"]
    if candidate_holds_all and cands:                         # mutant (option C): an unplaceable record holds everything
        return {"state": "unverifiable", "reason": "terminal_authority_unverifiable"}
    if candidate_by_claim:                                    # mutant: the claimed anchor time is used as if proven
        recs_all = [dict(r, authority="verified") if r["authority"] == "candidate" else r for r in recs_all]
        cands = []
    c = dict(c, terminal_records=[r for r in recs_all if r["authority"] != "candidate"])
    out = _resolve(c, t, chain, pin_successor, tie_exclusive, window_reopens, hold_earlier, refuted_applies,
                   owner_liftable, late_incident_lifted, verified_first, ignore_terminality)
    if cands and not candidate_unreported and out.get("reason") != "terminal_history_unverifiable":
        out["unresolved_candidates"] = len(cands)
    return out


def _resolve(c, t, chain, pin_successor, tie_exclusive, window_reopens, hold_earlier, refuted_applies,
             owner_liftable, late_incident_lifted, verified_first, ignore_terminality):
    if ignore_terminality:                                    # mutant: option (b), terminal records gate successors only
        return base(chain, t)
    Bof = {b["id"]: b["B"] for b in chain}
    def applies(r):
        if hold_earlier and r["authority"] == "unverifiable":  # mutant: an unverifiable record holds every artifact
            return True
        return r["anchor_time"] < t if tie_exclusive else r["anchor_time"] <= t
    live = [r for r in c["terminal_records"] if applies(r)]
    if not refuted_applies:
        live = [r for r in live if r["authority"] != "refuted"]
    else:
        live = [dict(r, authority="verified") if r["authority"] == "refuted" else r for r in live]
    unver = any(r["authority"] == "unverifiable" for r in live)
    owner = any(r["authority"] == "verified" and r["kind"] == "terminal_owner" for r in live)
    if unver and not (verified_first and owner):
        return {"state": "unverifiable", "reason": "terminal_authority_unverifiable"}
    def lifted(r):
        for rec in c["recoveries"]:
            if (rec["lift_mark"] >= r["anchor_time"] or late_incident_lifted) and \
               (Bof[rec["successor"]] <= t or window_reopens):
                return True
        return False
    for r in live:
        if r["authority"] != "verified":
            continue
        if r["kind"] == "terminal_owner" and not (owner_liftable and lifted(r)):
            return {"state": "authority_revoked"}
        if r["kind"] == "terminal_incident" and not lifted(r):
            return {"state": "authority_revoked"}
    if pin_successor:                                         # mutant: a recovery successor governs for good
        for rec in c["recoveries"]:
            if Bof[rec["successor"]] <= t and any(r["authority"] == "verified" and r["kind"] == "terminal_incident" for r in live):
                return {"state": "in_force", "binding": rec["successor"]}
    return base(chain, t)


def run(path, quiet=False, **mut):
    fx = json.load(open(path))
    fails = 0
    for c in fx["cases"]:
        got = resolve(c, **mut)
        ok = got == c["expected"]
        fails += not ok
        if not quiet:
            print(f"{'OK ' if ok else 'BAD'} {c['name']:<32} t={c['artifact_anchor_time']:<4} {json.dumps(got)}")
    if not quiet:
        print(f"{len(fx['cases']) - fails}/{len(fx['cases'])} cases reproduced")
    return fails


MUTANTS = (
    ("a record verified earlier becomes a candidate when its proof can't be re-fetched", {"established_as_candidate": True}),
    ("a recovery successor governs for good (later rotations ignored)", {"pin_successor": True}),
    ("an unresolved candidate is applied at its claimed anchor time", {"candidate_by_claim": True}),
    ("an unresolved candidate holds every artifact (option C)", {"candidate_holds_all": True}),
    ("an unresolved candidate is dropped without being reported", {"candidate_unreported": True}),
    ("a terminal history that cannot be read is ignored", {"history_ignored": True}),
    ("terminality ignored in resolution (option b)", {"ignore_terminality": True}),
    ("a record at exactly t does not apply (tie exclusive)", {"tie_exclusive": True}),
    ("a recovery reopens the incident window back to T_i", {"window_reopens": True}),
    ("an unverifiable record holds earlier artifacts too", {"hold_earlier": True}),
    ("a refuted record still applies", {"refuted_applies": True}),
    ("a recovery lifts terminal_owner", {"owner_liftable": True}),
    ("an incident after the lift mark counts as lifted", {"late_incident_lifted": True}),
    ("a verified terminal_owner decides before an unverifiable record", {"verified_first": True}),
)

if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    path = args[0] if args else os.path.join(HERE, "pq-key-binding-v1.terminal-resolution-vectors.json")
    rc = 1 if run(path) else 0
    if "--mutants" in sys.argv:
        for name, m in MUTANTS:
            killed = run(path, quiet=True, **m) > 0
            print(f"mutant {'killed' if killed else 'SURVIVED'}: {name}")
            rc |= 0 if killed else 1
    sys.exit(rc)
