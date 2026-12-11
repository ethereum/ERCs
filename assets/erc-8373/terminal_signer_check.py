#!/usr/bin/env python3
"""Reproduces pq-key-binding-v1.terminal-signer-vectors.json with the unchanged gate() of terminal_transfer_check.py and
resolve() of terminal_resolution_check.py. The signer rule is applied first: a terminal_owner record not signed by the
PQ key of the binding in force at its position is refuted; a terminal_incident record signed by the classical key alone
is refuted unless an independently established fleet recovery route covers the identity (`fleet_route`). A record that
passes keeps its other authority checks. Standard library only.

usage: python3 terminal_signer_check.py [vectors.json] [--mutants]
"""
import json, os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from terminal_transfer_check import gate
from terminal_resolution_check import resolve


def signer_ok(r, route, owner_pq_ignored=False, route_ignored=False, route_for_owner=False, incident_pq_required=False):
    pq = r["signed_by"] == "binding_pq"
    if r["kind"] == "terminal_owner":
        return pq or owner_pq_ignored or (route_for_owner and route)
    if r["kind"] == "terminal_incident":
        if incident_pq_required:
            return pq
        return pq or route or route_ignored
    return True


def records(c, **mut):
    return [r if signer_ok(r, c["fleet_route"], **mut) else dict(r, authority="refuted") for r in c["terminal_records"]]


def run(path, quiet=False, **mut):
    fx = json.load(open(path))
    fails = n = 0
    for c in fx["cases"]:
        got = gate(records(c, **mut), c["transfer"], c["binding"], c["presented"])
        exp = (c["expected"]["decision"], c["expected"]["evidence"])
        n += 1; fails += got != exp
        if not quiet:
            print(f"{'OK ' if got == exp else 'BAD'} {c['name']:<100} {got[0]:<6} {got[1]}")
    for c in fx["resolution_cases"]:
        got = resolve(dict(c, terminal_records=records(c, **mut)))
        n += 1; fails += got != c["expected"]
        if not quiet:
            print(f"{'OK ' if got == c['expected'] else 'BAD'} {c['name']:<100} {json.dumps(got)}")
    if not quiet:
        print(f"{n - fails}/{n} checks reproduced")
    return fails


MUTANTS = (
    ("a classical-only terminal_owner still counts (2b not applied)", {"owner_pq_ignored": True}),
    ("a classical-only terminal_incident counts without a fleet route (S4 rule not applied)", {"route_ignored": True}),
    ("a fleet route also authorizes a classical-only terminal_owner", {"route_for_owner": True}),
    ("terminal_incident requires the PQ key even with a fleet route", {"incident_pq_required": True}),
)

if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    path = args[0] if args else os.path.join(HERE, "pq-key-binding-v1.terminal-signer-vectors.json")
    rc = 1 if run(path) else 0
    if "--mutants" in sys.argv:
        for name, m in MUTANTS:
            killed = run(path, quiet=True, **m) > 0
            print(f"mutant {'killed' if killed else 'SURVIVED'}: {name}")
            rc |= 0 if killed else 1
    sys.exit(rc)
