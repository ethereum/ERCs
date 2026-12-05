"""asof_candidate.py -- CANDIDATE rule for the ERC-8373 R < B question (trustless-ai WG, 2026-12-05), not the published rule.

Rule: a revocation anchored after the artifact (R > t) never changes the decision for that artifact. R < B is created by the
revocation, so the malformation reaches only artifacts anchored at or after R: those are unverifiable, fail-closed, with no new in-force
state and no fallback to a predecessor. An artifact anchored before R is decided by the chain as it then stood, exactly as today (an
unrevoked chain). Bindings are NOT filtered by anchor time: the pre_baseline classification needs the baseline, as published. Same
non-retroactivity as the v2 holder date (only statements anchored before the artifact are read).

Prints, for each case, the published whole-chain rule (cutoff_enforce.decide on the full chain) next to the candidate.
usage: python3 asof_candidate.py [pq-key-binding-v2.revocation-asof-vectors.json]"""
import json, os, sys
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
import cutoff_enforce as ce


def as_of(bindings, t):
    if bindings is None: return None
    out = []
    for b in bindings:
        b = dict(b)
        if b.get("revoked_at") is not None and b["revoked_at"] > t: b.pop("revoked_at")       # revocation not yet anchored at t
        out.append(b)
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
