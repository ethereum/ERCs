"""asof_candidate.py -- CANDIDATE rule for the ERC-8373 R < B question (trustless-ai WG, 2026-12-05), not the published rule.

Rule (generalised 12-05 22:4xZ after Echo's and CryptoGeekPT's questions): an artifact anchored at t is decided against the chain as it
stood at t -- the bindings and revocations anchored at or before t. A malformation therefore begins when the chain first contains it,
at the anchor time of the LATER of the statements that create it, and reaches only artifacts anchored at or after that time: R < B from
R; a revocation anchored before its own target (R < anchor) from the target's anchor; a later binding with activated_at before its anchor,
or activating before its predecessor's B, from that binding's anchor. Fail-closed from there, no new in-force state, no predecessor
fallback. Before it, the chain decides as it then stood. One exception keeps the published semantics: an artifact anchored before ANY
binding is pre_baseline (the baseline is read for that classification only, unrevoked and with its own anchor as B).
Same non-retroactivity as the v2 holder date (only statements anchored before the artifact are read).

Prints, for each case, the published whole-chain rule (cutoff_enforce.decide on the full chain) next to the candidate.
usage: python3 asof_candidate.py [pq-key-binding-v2.revocation-asof-vectors.json]"""
import json, os, sys
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
import cutoff_enforce as ce


def as_of(bindings, t):
    if bindings is None: return None
    out = []
    for b in bindings:
        if b.get("binding_anchor_time") is not None and b["binding_anchor_time"] > t: continue   # not yet on record at t
        b = dict(b)
        if b.get("revoked_at") is not None and b["revoked_at"] > t: b.pop("revoked_at")       # revocation not yet anchored at t
        out.append(b)
    if not out and bindings:   # before any binding: pre_baseline as published -- the baseline only, unrevoked, B = its anchor
        g = {k: v for k, v in bindings[0].items() if k not in ("revoked_at", "activated_at")}
        out = [g]
    return out


def decide_asof(bindings, consumer_cutoff, artifact, profile):
    return ce.decide(as_of(bindings, artifact["anchor_time"]), consumer_cutoff, artifact, profile)


if __name__ == "__main__":
    fx = json.load(open(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "pq-key-binding-v2.revocation-asof-vectors.json")))
    bad = 0
    for c in fx["cases"]:
        b = ce.apply_revocations(c["bindings"], c.get("revocations", []))
        whole = ce.decide(b, fx["consumer_cutoff"], c["artifact"], fx["profile"])
        cand = decide_asof(b, fx["consumer_cutoff"], c["artifact"], fx["profile"])
        ok = all(cand.get(k) == v for k, v in c["expected_asof"].items())
        bad += not ok
        print(f"{'OK ' if ok else 'BAD'} t={c['artifact']['anchor_time']:<3} whole-chain {whole['rule']:<26} as-of {cand['rule']:<26} {c['name']}")
    print(f"{len(fx['cases']) - bad}/{len(fx['cases'])} candidate expectations reproduced"); sys.exit(1 if bad else 0)
