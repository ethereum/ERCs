#!/usr/bin/env python3
"""Reproduces pq-key-binding-v1.terminal-transfer-vectors.json. Standard library only.

The terminal gate for a binding by the new owner after a verified transfer of the identity (Successor admission under
terminality, steps 1, 6 and 7, with "Transfers of the identity and terminal-record authority"):
  1. every terminal record must be orderable against the transfer (same chain); incomparable -> unverifiable, never a
     tie-break;
  2. every terminal record must have verified authority; otherwise the history is not established -> unverifiable, and
     the record is neither applied nor dropped;
  3. terminal_owner -> refuted (absolute, survives the transfer);
  4. an unlifted terminal_incident is lifted only by a fleet recovery presented with the binding; a transfer or seller
     consent is not a lift -> refuted;
  5. otherwise pass.
The decision compares only `decision` and `evidence`; `reason` is informative.

usage: python3 terminal_transfer_check.py [vectors.json] [--mutants]
"""
import json, os, sys

HERE = os.path.dirname(os.path.abspath(__file__))


def order(a, b):
    """-1, 0, 1 for a before / equal / after b; None if incomparable (different chain or no on-chain position)."""
    if not a or not b or a["chainId"] != b["chainId"]:
        return None
    ka = (a["blockNumber"], a["transactionIndex"], a["logIndex"])
    kb = (b["blockNumber"], b["transactionIndex"], b["logIndex"])
    return (ka > kb) - (ka < kb)


def gate(records, transfer, presented, transfer_lifts=False, holder_scoped=False, tiebreak=None,
         unauth_valid=False, unauth_dropped=False):
    live = []
    for r in records:
        o = order(r["position"], transfer["position"])
        if o is None:
            if tiebreak == "terminal":
                o = -1                                  # mutant: incomparable read as "before the transfer"
            elif tiebreak == "transfer":
                continue                                # mutant: incomparable read as "the transfer wins"
            else:
                return ("refuse", "unverifiable")
        if holder_scoped and o < 0:
            continue                                    # mutant: the new holder's chain starts clean
        if r["authority"] != "verified":
            if unauth_dropped:
                continue                                # mutant: an unauthenticated record is ignored
            if not unauth_valid:
                return ("refuse", "unverifiable")       # history not established; state unchanged
        live.append(r)
    if any(r["kind"] == "terminal_owner" for r in live):
        return ("refuse", "refuted")
    unlifted = [r for r in live if r["kind"] == "terminal_incident" and not r.get("lifted")]
    if unlifted:
        if presented.get("fleet_recovery"):
            return ("pass", "verified")
        if transfer_lifts and presented.get("transfer_as_lift"):
            return ("pass", "verified")                 # mutant: the transfer accepted as a lift
        return ("refuse", "refuted")
    return ("pass", "verified")


def run(path, quiet=False, **mut):
    fx = json.load(open(path))
    fails = 0
    for c in fx["cases"]:
        got = gate(c["terminal_records"], fx["transfer"], c["presented"], **mut)
        exp = (c["expected"]["decision"], c["expected"]["evidence"])
        ok = got == exp
        fails += not ok
        if not quiet:
            print(f"{'OK ' if ok else 'BAD'} {c['name']:<92} {got[0]:<6} {got[1]}")
    if not quiet:
        print(f"{len(fx['cases']) - fails}/{len(fx['cases'])} cases reproduced")
    return fails


MUTANTS = (
    ("a transfer accepted as a lift", {"transfer_lifts": True}),
    ("terminal records before the transfer ignored (holder-scoped chain)", {"holder_scoped": True}),
    ("incomparable positions tie-broken: terminal first", {"tiebreak": "terminal"}),
    ("incomparable positions tie-broken: transfer wins", {"tiebreak": "transfer"}),
    ("an unauthenticated terminal record honoured", {"unauth_valid": True}),
    ("an unauthenticated terminal record dropped", {"unauth_dropped": True}),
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
