#!/usr/bin/env python3
"""Reproduces pq-key-binding-v1.terminal-resolution-vectors.json: the in-force state of Rotation, revocation, and
in-force resolution, then Terminal records in resolution on top, with three independent evidence checks: anchor (per
record), signer authority (per record) and terminal-history completeness (history_through). Standard library only.

usage: python3 terminal_resolution_check.py [vectors.json] [--mutants]
"""
import json, os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
KNOWN = ("terminal_owner", "terminal_incident")


def base(chain, t):
    if t < chain[0]["B"]:
        return {"state": "pre_baseline"}
    gov = [b for b in chain if b["B"] <= t][-1]
    if "R" in gov and gov["R"] <= t:
        return {"state": "authority_revoked"}
    return {"state": "in_force", "binding": gov["id"]}


def resolve(c, key_equality=False, monotonicity_assumed=False, checkpoint_inclusive=False, no_registry_fails=False, completeness_ignored=False, prior_state_ignored=False, anchor_refuted_applies=False,
            anchor_unverified_holds=False, pin_successor=False, tie_exclusive=False, window_reopens=False,
            hold_earlier=False, refuted_applies=False, owner_liftable=False, late_incident_lifted=False,
            verified_first=False, ignore_terminality=False, subtype_ignored=False, subtype_as_owner=False,
            subtype_first=False, hold_ignored=False, hold_first=False, hold_strict=False):
    t, chain = c["artifact_anchor_time"], c["chain"]
    through = c.get("history_through")
    if not c.get("registry", True) and not no_registry_fails:
        through = None                                           # no registry chain: history empty by construction
    covered = through is None or (t <= through if checkpoint_inclusive else t < through)
    if c.get("registry", True) and not c.get("monotonic_timestamps", True) and not monotonicity_assumed:
        covered = False                                          # no timestamp guarantee: completeness can't be established
    if not covered and not completeness_ignored:
        return {"state": "unverifiable", "reason": "terminal_history_unverifiable"}
    if through is not None and prior_state_ignored:              # mutant: prior verified state is not an input
        return {"state": "unverifiable", "reason": "terminal_history_unverifiable"}
    if ignore_terminality:                                       # mutant: option (b)
        return base(chain, t)
    recs = []
    for r in c["terminal_records"]:
        if r["anchor"] != "verified":
            if anchor_unverified_holds and r["authority"] == "unverifiable":
                recs.append(r)                                    # mutant: an unanchored record still holds
            elif anchor_refuted_applies:
                recs.append(dict(r, authority="verified"))        # mutant: claimed anchor time used as if proven
            continue
        recs.append(r)
    Bof = {b["id"]: b["B"] for b in chain}
    def applies(r):
        if hold_earlier and r["authority"] == "unverifiable":
            return True
        return r["anchor_time"] < t if tie_exclusive else r["anchor_time"] <= t
    live = [r for r in recs if applies(r)]
    if not refuted_applies:
        live = [r for r in live if r["authority"] != "refuted"]
    else:
        live = [dict(r, authority="verified") if r["authority"] == "refuted" else r for r in live]
    unver = any(r["authority"] == "unverifiable" for r in live)
    owner = any(r["authority"] == "verified" and r["kind"] == "terminal_owner" for r in live)
    if unver and not (verified_first and owner):
        return {"state": "unverifiable", "reason": "terminal_authority_unverifiable"}
    def lifted(r):
        return any((rec["lift_mark"] >= r["anchor_time"] or late_incident_lifted) and
                   (Bof[rec["successor"]] <= t or window_reopens) for rec in c["recoveries"])
    # Rule 5 (held rotations, Rotation after a transfer): anchor times of rotations whose ownership at their
    # position is not established; one at or before t makes the artifact unverifiable (CryptoGeekPT's G1).
    held = [h for h in c.get("held_rotations", []) if (h < t if hold_strict else h <= t)]
    if held and hold_first and not hold_ignored:                 # mutant: the hold decides before terminal_owner
        return {"state": "unverifiable", "reason": "rotation_ownership_unverifiable"}
    ver = [r for r in live if r["authority"] == "verified"]
    unknown = any(r["kind"] not in KNOWN for r in ver)
    if unknown and subtype_first and not subtype_ignored:        # mutant: unknown subtype decides before terminal_owner
        return {"state": "unverifiable", "reason": "terminal_subtype_unknown"}
    for r in ver:
        if (r["kind"] == "terminal_owner" or (subtype_as_owner and r["kind"] not in KNOWN)) and not (owner_liftable and lifted(r)):
            return {"state": "authority_revoked"}
    if unknown and not subtype_ignored:
        return {"state": "unverifiable", "reason": "terminal_subtype_unknown"}
    for r in ver:
        if r["kind"] == "terminal_incident" and not lifted(r):
            if key_equality:                                     # mutant: endpoint equality erases the window
                keyof = {b["id"]: b.get("key") for b in chain}
                prev = base(chain, r["anchor_time"] - 1).get("binding")
                if any(keyof.get(rec["successor"]) is not None and keyof.get(rec["successor"]) == keyof.get(prev)
                       for rec in c["recoveries"]):
                    return base([b for b in chain if b["id"] not in {x["successor"] for x in c["recoveries"]}], t)
            return {"state": "authority_revoked"}
    if held and not hold_ignored:
        return {"state": "unverifiable", "reason": "rotation_ownership_unverifiable"}
    if pin_successor:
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
            print(f"{'OK ' if ok else 'BAD'} {c['name']:<40} t={c['artifact_anchor_time']:<4} {json.dumps(got)}")
    if not quiet:
        print(f"{len(fx['cases']) - fails}/{len(fx['cases'])} cases reproduced")
    return fails


MUTANTS = (
    ("endpoint equality: a recovery to the pre-incident key reopens the window", {"key_equality": True}),
    ("completeness established on a chain without a timestamp guarantee", {"monotonicity_assumed": True}),
    ("an artifact at exactly the checkpoint timestamp counted as covered", {"checkpoint_inclusive": True}),
    ("an identity with no registry fails the history step", {"no_registry_fails": True}),
    ("incomplete terminal history ignored (fails open)", {"completeness_ignored": True}),
    ("prior verified state not used: established history read as incomplete", {"prior_state_ignored": True}),
    ("a record the registry chain does not show is applied at its claimed time", {"anchor_refuted_applies": True}),
    ("an unanchored record with unverifiable authority still holds", {"anchor_unverified_holds": True}),
    ("a recovery successor governs for good (later rotations ignored)", {"pin_successor": True}),
    ("terminality ignored in resolution (option b)", {"ignore_terminality": True}),
    ("a record at exactly t does not apply (tie exclusive)", {"tie_exclusive": True}),
    ("a recovery reopens the incident window back to T_i", {"window_reopens": True}),
    ("an authority-unverifiable record holds earlier artifacts too", {"hold_earlier": True}),
    ("an authority-refuted record still applies", {"refuted_applies": True}),
    ("a recovery lifts terminal_owner", {"owner_liftable": True}),
    ("an incident after the lift mark counts as lifted", {"late_incident_lifted": True}),
    ("a verified terminal_owner decides before an unverifiable record", {"verified_first": True}),
    ("an unknown subtype is ignored (the state resolved above stands)", {"subtype_ignored": True}),
    ("an unknown subtype is read as terminal_owner", {"subtype_as_owner": True}),
    ("an unknown subtype decides before a verified terminal_owner", {"subtype_first": True}),
    ("a held rotation is ignored (the artifact resolves to the binding before it)", {"hold_ignored": True}),
    ("a held rotation decides before terminal_owner and incident", {"hold_first": True}),
    ("a held rotation applies only strictly before t (ties excluded)", {"hold_strict": True}),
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
