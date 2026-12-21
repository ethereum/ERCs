#!/usr/bin/env python3
"""Reproduces pq-key-binding-v1.terminal-transfer-vectors.json. Standard library only.

The terminal steps (2, 6, 7) of Successor admission under terminality for a binding after a verified transfer, with
"Transfers of the identity and terminal-record authority":
  - authority, judged at the record's position: verified -> in the terminal history; refuted -> not in it, affects
    nothing; unverifiable -> history not established, refuse with `unverifiable` (step 2), state unchanged.
    {entitled_if: before_transfer} resolves by the record's position against the transfer; a record not anchored on
    the registry's chain (another chainId, or no position) is not a terminal record and is refuted;
  - a record applies to the binding by anchor time, ties included (block numbers stand in for anchor times);
  - terminal_owner -> refuse/refuted; an unlifted terminal_incident -> refuse/refuted unless a fleet recovery is
    presented (a transfer or seller consent is never a lift); otherwise admit (these steps do not block).

usage: python3 terminal_transfer_check.py [vectors.json] [--mutants]
"""
import json, os, sys

HERE = os.path.dirname(os.path.abspath(__file__))


def order(a, b):
    if not a or not b or a["chainId"] != b["chainId"]:
        return None
    ka = (a["blockNumber"], a["transactionIndex"], a["logIndex"])
    kb = (b["blockNumber"], b["transactionIndex"], b["logIndex"])
    return (ka > kb) - (ka < kb)


def authority(rec, transfer, tiebreak=None, off_registry_allowed=False):
    p, q = rec.get("position"), transfer["position"]
    if not off_registry_allowed and (not p or p["chainId"] != q["chainId"]):
        return "refuted"                                # not anchored on the registry's chain: not a terminal record
    a = rec["authority"]
    if isinstance(a, dict):
        o = order(rec["position"], transfer["position"])
        if o is None:
            if tiebreak == "terminal": o = -1           # mutant: incomparable read as before
            elif tiebreak == "transfer": o = 1          # mutant: incomparable read as after
            else: return "unverifiable"
        return "verified" if o < 0 else "refuted"
    return a


def applies(rec, binding, by_position=False):
    if by_position:                                     # mutant: strict position order instead of anchor time
        o = order(rec["position"], binding["position"])
        return o is not None and o < 0
    return rec["position"]["blockNumber"] <= binding["position"]["blockNumber"]


def gate(records, transfer, binding, presented, transfer_lifts=False, holder_scoped=False, tiebreak=None, off_registry_allowed=False,
         unverifiable_dropped=False, refuted_blocks=False, by_position=False, apply_all=False):
    history = []
    for r in records:
        if holder_scoped:
            o = order(r["position"], transfer["position"])
            if o is not None and o < 0:
                continue                                # mutant: the new holder's chain starts clean
        a = authority(r, transfer, tiebreak, off_registry_allowed)
        if a == "unverifiable":
            if unverifiable_dropped: continue           # mutant: the record that cannot be checked is ignored
            return ("refuse", "unverifiable")
        if a == "refuted":
            if refuted_blocks: return ("refuse", "unverifiable")   # mutant: the morning's DoS reading
            continue
        history.append(r)
    live = [r for r in history if apply_all or applies(r, binding, by_position)]
    if any(r["kind"] == "terminal_owner" for r in live):
        return ("refuse", "refuted")
    if any(r["kind"] == "terminal_incident" and not r.get("lifted") for r in live):
        if presented.get("fleet_recovery") or (transfer_lifts and presented.get("transfer_as_lift")):
            return ("admit", "verified")
        return ("refuse", "refuted")
    return ("admit", "verified")


def run(path, quiet=False, **mut):
    fx = json.load(open(path))
    fails = 0
    for c in fx["cases"]:
        got = gate(c["terminal_records"], fx["transfer"], c["binding"], c["presented"], **mut)
        exp = (c["expected"]["decision"], c["expected"]["evidence"])
        fails += got != exp
        if not quiet:
            print(f"{'OK ' if got == exp else 'BAD'} {c['name']:<100} {got[0]:<6} {got[1]}")
    if not quiet:
        print(f"{len(fx['cases']) - fails}/{len(fx['cases'])} cases reproduced")
    return fails


MUTANTS = (
    ("a transfer accepted as a lift", {"transfer_lifts": True}),
    ("terminal records before the transfer ignored (holder-scoped chain)", {"holder_scoped": True}),
    ("a record off the registry's chain is ordered by a tie-break: terminal first", {"off_registry_allowed": True, "tiebreak": "terminal"}),
    ("a record off the registry's chain holds admission as unverifiable (the old permanent hold)", {"off_registry_allowed": True}),
    ("a record whose authority cannot be checked is ignored", {"unverifiable_dropped": True}),
    ("a record whose authority is refuted still holds admission", {"refuted_blocks": True}),
    ("records applied by strict position instead of anchor time with ties", {"by_position": True}),
    ("records applied regardless of when they were anchored", {"apply_all": True}),
)

if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    path = args[0] if args else os.path.join(HERE, "pq-key-binding-v1.terminal-transfer-vectors.json")
    rc = 1 if run(path) else 0
    if "--mutants" in sys.argv:
        for name, m in MUTANTS:
            killed = run(path, quiet=True, **m) > 0
            print(f"mutant {'killed' if killed else 'SURVIVED'}: {name}")
            rc |= 0 if killed else 1
    sys.exit(rc)
