#!/usr/bin/env python3
"""Reproduces pq-key-binding-v1.custody-vectors.json (ownership changes). Standard library only.

ERC-8373 column: each case's `expected` through cutoff_enforce.decide, which never reads the case's `identity`
(a transfer of the identity is not an input to in-force resolution).

ERC-8547 column (informative): anchor-time authority of the binding's key over the agent, under ERC-8547's rule as its
author confirmed it on ethereum/ERCs#2319 (2026-12-08): a binding governs from its activation boundary B until the first
Transfer of the identity away from the bound key at or after its anchoring transaction A, and never again; a cancelled listing does not restore it; a returning owner binds
again and is governed from the new B. The binding's classical key must own the identity at A (the anchoring block). No binding -> "unknown".
What ends it is a transfer AWAY from the bound key at or after A (ERC-8547 at #2319 b7cc87b counts from the anchoring transaction); the transfer into the bound key that made it the owner never
does, including in the binding's own block.

usage: python3 custody_check.py [vectors.json] [--mutants]
"""
import json, os, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import cutoff_enforce as ce  # noqa: E402


def owner_at(identity, t):
    owner = identity["initial_owner"]
    for tr in sorted(identity["transfers"], key=lambda x: x["time"]):
        if tr["time"] <= t:
            owner = tr["to"]
    return owner


def erc8547_authority(bindings, identity, t, transfer_ends=True, return_restores=False, inbound_ends=False):
    gov = [b for b in bindings if max(b["binding_anchor_time"], b.get("activated_at", 0)) <= t]
    if not bindings:
        return "unknown"
    if not gov:
        return False
    b = gov[-1]
    B = max(b["binding_anchor_time"], b.get("activated_at", 0))
    A = b["binding_anchor_time"]
    if owner_at(identity, A).lower() != b["secp256k1_pubkey"].lower():
        return False
    # A transfer INTO the binding's own key is how that key came to own the identity, so it never ends that key's
    # authority, even in the binding's own block (ethereum/ERCs#2338 review: buyer receives and binds at the same time).
    ended = [tr for tr in identity["transfers"] if A <= tr["time"] <= t
             and (inbound_ends or tr["to"].lower() != b["secp256k1_pubkey"].lower())]
    if not transfer_ends or not ended:
        return True
    if return_restores and owner_at(identity, t).lower() == b["secp256k1_pubkey"].lower():
        return True
    return False


def _bypass(art, bindings, mode):
    """consumer mutants for the companion check (review on #2338): 'skip' treats any artifact as carrying a valid companion;
    'anykey' accepts a valid companion under any PQ key, not only the in-force binding's"""
    c = dict(art.get("pq_companion") or {})
    if mode == "skip":
        return {**art, "pq_companion": {"present": True, "valid": True, "pq_pubkey": bindings[-1]["pq_pubkey"]}}
    if mode == "anykey" and c.get("present") and c.get("valid"):
        return {**art, "pq_companion": {**c, "pq_pubkey": bindings[-1]["pq_pubkey"]}}
    return art


def check_succession_links(bindings, identity):
    """Verify Succession (a) linkage (aligned with #2361): any binding declaring `succession_transfer` must name
    an earlier predecessor in `bindings` (`predecessor_content_address`), reference a transfer in `identity` to its
    own classical key between the predecessor's anchor and its own anchor block, with no later transfer away before it."""
    by_ca = {}
    for b in bindings:
        if "succession_transfer" in b:
            pred_id = b.get("predecessor_content_address")
            if not pred_id or pred_id not in by_ca:
                return False
            pred = by_ca[pred_id]
            st = b["succession_transfer"]
            trs = identity["transfers"]
            t_hit = next((x for x in trs if x["time"] == st and x["to"].lower() == b["secp256k1_pubkey"].lower()), None)
            if t_hit is None or not (pred["binding_anchor_time"] < st <= b["binding_anchor_time"]):
                return False
            if any(st < x["time"] <= b["binding_anchor_time"] and x["from"].lower() == b["secp256k1_pubkey"].lower() for x in trs):
                return False
        by_ca[b.get("content_address", b["name"])] = b
    return True


def run(path, transfer_revokes=False, companion_bypass=None, drop_succession=False, **mut):
    fx = json.load(open(path))
    fails = 0
    for c in fx["cases"]:
        bindings = c.get("bindings", fx["bindings"])
        b73 = bindings
        if drop_succession:  # mutant: ignore succession bindings (treat only seller's chain as valid)
            b73 = [b for b in b73 if "succession_transfer" not in b]
        if transfer_revokes:  # mutant: read each Transfer as a revocation of every binding anchored before it
            b73 = [{**b, "revoked_at": min([t["time"] for t in c["identity"]["transfers"] if t["time"] >= b["binding_anchor_time"]], default=None)}
                   if any(t["time"] >= b["binding_anchor_time"] for t in c["identity"]["transfers"]) else b for b in bindings]
            b73 = [{**b, "content_address": b["name"]} if "revoked_at" in b else b for b in b73]
        art = _bypass(c["artifact"], b73, companion_bypass) if companion_bypass else c["artifact"]
        got = ce.decide(b73, c.get("consumer_cutoff", fx["consumer_cutoff"]), art, c.get("profile", fx["profile"]))
        ok73 = all(got.get(k) == v for k, v in c["expected"].items()) and check_succession_links(b73, c["identity"])
        a = erc8547_authority(bindings, c["identity"], c["artifact"]["anchor_time"], **mut)
        ok47 = a == c["erc8547_anchor_time_authority"]
        fails += not (ok73 and ok47)
        if not mut and not transfer_revokes and not companion_bypass and not drop_succession:
            print(f"{'OK ' if ok73 and ok47 else 'BAD'} {c['name']:<70} 8373 {got['resolved'] or '-':<17} {got['decision']:<6} | 8547 {a}")
    if not mut and not transfer_revokes and not companion_bypass and not drop_succession:
        print(f"{len(fx['cases']) - fails}/{len(fx['cases'])} cases reproduced (ERC-8373 result and informative ERC-8547 authority)")
    return fails


if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    path = args[0] if args else os.path.join(HERE, "pq-key-binding-v1.custody-vectors.json")
    rc = 1 if run(path) else 0
    if "--mutants" in sys.argv:
        for name, m in (("ERC-8373 reads a transfer as a revocation", {"transfer_revokes": True}),
                        ("a transfer does not end authority", {"transfer_ends": False}),
                        ("a cancelled listing restores authority", {"return_restores": True}),
                        ("the transfer that made the owner ends its own binding", {"inbound_ends": True}),
                        ("a consumer that skips the companion check", {"companion_bypass": "skip"}),
                        ("a consumer that accepts a companion under any PQ key", {"companion_bypass": "anykey"}),
                        ("a succession binding is ignored (seller binding stays in force)", {"drop_succession": True})):
            killed = run(path, **m) > 0
            print(f"mutant {'killed' if killed else 'SURVIVED'}: {name}")
            rc |= 0 if killed else 1
    sys.exit(rc)
