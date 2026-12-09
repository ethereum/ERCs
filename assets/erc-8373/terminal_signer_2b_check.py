#!/usr/bin/env python3
"""Reproduces pq-key-binding-v1.terminal-signer-2b-conditional-vectors.json (CONDITIONAL on signer option 2b) with the
unchanged gate() of terminal_transfer_check.py. Under 2b a terminal_owner record not signed by the binding's PQ key is
refuted before its position is considered. Standard library only.

usage: python3 terminal_signer_2b_check.py [vectors.json] [--mutants]
"""
import json, os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from terminal_transfer_check import gate
from terminal_resolution_check import resolve


def records(c, rule, owner_pq_ignored=False, pq_owner_refuted=False, incident_pq_required=False):
    out = []
    for r in c["terminal_records"]:
        r = dict(r)
        needs_pq = (r["kind"] == "terminal_owner" and not owner_pq_ignored) or \
                   (r["kind"] == "terminal_incident" and incident_pq_required)
        if rule == "2b" and needs_pq and (r["signed_by"] != "binding_pq" or pq_owner_refuted):
            r["authority"] = "refuted"
        out.append(r)
    return out


def run(path, quiet=False, **mut):
    fx = json.load(open(path))
    fails = n = 0
    for c in fx["cases"]:
        for rule in ("current", "2b"):
            got = gate(records(c, rule, **mut), c["transfer"], c["binding"], {})
            exp = (c[f"expected_{rule}"]["decision"], c[f"expected_{rule}"]["evidence"])
            n += 1; fails += got != exp
            if not quiet:
                print(f"{'OK ' if got == exp else 'BAD'} [{rule:<7}] {c['name']:<92} {got[0]:<6} {got[1]}")
    for c in fx.get("resolution_cases", []):
        for rule in ("current", "2b"):
            got = resolve(dict(c, terminal_records=records(c, rule, **mut)))
            exp = c[f"expected_{rule}"]
            n += 1; fails += got != exp
            if not quiet:
                print(f"{'OK ' if got == exp else 'BAD'} [{rule:<7}] {c['name']:<92} {json.dumps(got)}")
    if not quiet:
        print(f"{n - fails}/{n} checks reproduced (conditional on {fx['conditional_on']})")
    return fails


MUTANTS = (
    ("2b not applied: a classical-only terminal_owner still counts", {"owner_pq_ignored": True}),
    ("a PQ-signed terminal_owner refuted too", {"pq_owner_refuted": True}),
    ("2b extended to terminal_incident", {"incident_pq_required": True}),
)

if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    path = args[0] if args else os.path.join(HERE, "pq-key-binding-v1.terminal-signer-2b-conditional-vectors.json")
    rc = 1 if run(path) else 0
    if "--mutants" in sys.argv:
        for name, m in MUTANTS:
            killed = run(path, quiet=True, **m) > 0
            print(f"mutant {'killed' if killed else 'SURVIVED'}: {name}")
            rc |= 0 if killed else 1
    sys.exit(rc)
