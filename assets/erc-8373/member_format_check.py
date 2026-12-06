#!/usr/bin/env python3
# SPDX-License-Identifier: CC0-1.0
"""pq_key_binding.v1/member-formats: the string forms of a statement's members (decision D3), stdlib only.

The content-address hashes member values byte for byte, so two issuers that write the same key in different
forms produce different identities. These are the forms the profile admits; a statement that uses any other
form for a member below is refused with reject:malformed_member:<member>. Checked after canonicalization
admission, on the parsed statement. Members not listed here are not read by this check.

  secp256k1_pubkey   either an Ethereum address, "0x" + 40 hex digits in any letter case (possession is proven
                     by the anchoring transaction; the case is part of the hashed bytes and is never rewritten),
                     or a BIP-340 x-only key, 64 lowercase hex digits without a prefix.
  pq_pubkey          lowercase hex without a prefix, exactly the public-key length of `algorithm`.
  algorithm          one of the identifiers in ALGORITHMS.
  bound_at           integer Unix seconds, if present (informative, never used for authority).
  activated_at       integer Unix seconds, if present.
  rotation_index     non-negative integer, if present.
  predecessor_content_address, revokes_content_address
                     64 lowercase hex digits without a prefix, if present.

A binding statement requires secp256k1_pubkey, pq_pubkey and algorithm; a revocation statement requires
secp256k1_pubkey and revokes_content_address.

usage: python3 member_format_check.py pq-key-binding-v1.member-format-vectors.json [--corpus FILE ...]
"""
import json, re, sys

# Public-key lengths in bytes: FIPS 204 (ML-DSA) and FIPS 205 (SLH-DSA).
ALGORITHMS = {"ML-DSA-44": 1312, "ML-DSA-65": 1952, "ML-DSA-87": 2592}
for h in ("SHA2", "SHAKE"):
    for n, size in (("128", 32), ("192", 48), ("256", 64)):
        for v in ("s", "f"):
            ALGORITHMS[f"SLH-DSA-{h}-{n}{v}"] = size

ADDRESS = re.compile(r"0x[0-9a-fA-F]{40}")
XONLY = re.compile(r"[0-9a-f]{64}")
LOWHEX = re.compile(r"(?:[0-9a-f]{2})+")
DIGEST = re.compile(r"[0-9a-f]{64}")

def _int(v):
    return isinstance(v, int) and not isinstance(v, bool)

def check(st):
    bad = lambda m: f"reject:malformed_member:{m}"
    kind = "revocation" if "revokes_content_address" in st else "binding"
    required = ("secp256k1_pubkey", "revokes_content_address") if kind == "revocation" else ("secp256k1_pubkey", "pq_pubkey", "algorithm")
    for m in required:
        if m not in st:
            return bad(m)
    k = st["secp256k1_pubkey"]
    if not (isinstance(k, str) and (ADDRESS.fullmatch(k) or XONLY.fullmatch(k))):
        return bad("secp256k1_pubkey")
    if kind == "binding":
        if st["algorithm"] not in ALGORITHMS:
            return bad("algorithm")
        p = st["pq_pubkey"]
        if not (isinstance(p, str) and LOWHEX.fullmatch(p) and len(p) == 2 * ALGORITHMS[st["algorithm"]]):
            return bad("pq_pubkey")
    for m in ("bound_at", "activated_at"):
        if m in st and not _int(st[m]):
            return bad(m)
    if "rotation_index" in st and not (_int(st["rotation_index"]) and st["rotation_index"] >= 0):
        return bad("rotation_index")
    for m in ("predecessor_content_address", "revokes_content_address"):
        if m in st and not (isinstance(st[m], str) and DIGEST.fullmatch(st[m])):
            return bad(m)
    return "admit"

def statements(o, path="$"):
    """Every object in a JSON document that is a binding or revocation statement."""
    if isinstance(o, dict):
        # an enforcement record (it carries binding_anchor_time) wraps statement facts; it is not a statement
        # a recovery leaf (erc8373.recovery_leaf.v1) names its identity by registry and agent id and carries no
        # classical key; its member forms are checked by recovery_commitment.py, not here
        if ("schema" in o and ("pq_pubkey" in o or "revokes_content_address" in o) and "binding_anchor_time" not in o
                and o.get("schema") != "erc8373.recovery_leaf.v1"):
            yield path, o
        for k, v in o.items():
            yield from statements(v, f"{path}.{k}")
    elif isinstance(o, list):
        for i, v in enumerate(o):
            yield from statements(v, f"{path}[{i}]")

def main(argv):
    vec = json.load(open(argv[0]))
    bad = 0
    corpus_bad = 0
    for c in vec["cases"]:
        st = c["statement"] if "statement" in c else json.loads(bytes.fromhex(c["statement_hex"]))
        got = check(st)
        ok = got == c["expect"]
        bad += not ok
        print(("PASS " if ok else "FAIL ") + c["id"] + " -> " + got + ("" if ok else "  (expected " + c["expect"] + ")"))
    n = len(vec["cases"])
    if "--corpus" in argv:
        files = argv[argv.index("--corpus") + 1:]
        seen = 0
        for f in files:
            for path, st in statements(json.load(open(f))):
                seen += 1
                got = check(st)
                if got != "admit":
                    corpus_bad += 1; print(f"FAIL corpus {f} {path} -> {got}")
        print(f"corpus: {seen} statements in {len(files)} files, {seen - corpus_bad} conform")
    print("%d/%d" % (n - min(bad, n), n) if bad <= n else f"{bad} failures")
    return 1 if bad or corpus_bad else 0

if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
