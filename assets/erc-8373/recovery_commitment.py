# SPDX-License-Identifier: CC0-1.0
"""ERC-8373 D5 recovery commitment (draft): reference encoder and verifier.

A fleet `seed_epoch_rotation` commits to one leaf per recovered identity:

    leaf      = JCS({schema, registry, agent_id, seed_epoch,
                     predecessor_content_address, algorithm, pq_pubkey})
    leaf_hash = SHA-256(0x00 || leaf)                     (RFC 9162 section 2.1.1)
    node      = SHA-256(0x01 || left || right)
    root      = MTH over the leaves, ordered by ascending leaf_hash

The record carries `recovery_root` (64 lowercase hex digits) and `leaf_count`. The commitment proof
for one identity is its leaf bytes, `leaf_index` and an inclusion path; it is checked with the
RFC 9162 section 2.1.3.2 algorithm. Standard library only.

    python3 -I recovery_commitment.py --generate      # writes the vectors file
    python3 -I recovery_commitment.py vectors.json    # checks every case
"""
import hashlib, json, re, sys

SCHEMA = "erc8373.recovery_leaf.v1"
MEMBERS = {"schema", "registry", "agent_id", "seed_epoch", "predecessor_content_address", "algorithm", "pq_pubkey"}
HEX64 = re.compile(r"[0-9a-f]{64}")
ADDR = re.compile(r"0x[0-9a-f]{40}")
DEC = re.compile(r"0|[1-9][0-9]*")
LOWHEX = re.compile(r"[0-9a-f]+")
# Public-key lengths in bytes, as Member formats gives them (FIPS 204, FIPS 205). Same table as
# member_format_check.py, repeated so this file stays standalone under python3 -I.
ALGORITHMS = {"ML-DSA-44": 1312, "ML-DSA-65": 1952, "ML-DSA-87": 2592}
for _h in ("SHA2", "SHAKE"):
    for _n, _size in (("128", 32), ("192", 48), ("256", 64)):
        for _v in ("s", "f"):
            ALGORITHMS[f"SLH-DSA-{_h}-{_n}{_v}"] = _size
V, F, U = "verified", "refuted", "unverifiable"

def sha(b): return hashlib.sha256(b).digest()

def jcs(obj):
    # The leaf admits only ASCII strings and integers within +-(2^53-1); for that profile, sorted keys
    # and compact separators are exactly RFC 8785.
    return json.dumps(obj, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode()

def leaf_hash(leaf_bytes): return sha(b"\x00" + leaf_bytes)
def node(l, r): return sha(b"\x01" + l + r)

def mth(hashes):  # RFC 9162 section 2.1.1, over leaf hashes already computed
    n = len(hashes)
    if n == 1: return hashes[0]
    k = 1
    while k * 2 < n: k *= 2
    return node(mth(hashes[:k]), mth(hashes[k:]))

def path(hashes, m):  # RFC 9162 section 2.1.3.1 inclusion path for leaf m
    n = len(hashes)
    if n == 1: return []
    k = 1
    while k * 2 < n: k *= 2
    return path(hashes[:k], m) + [mth(hashes[k:])] if m < k else path(hashes[k:], m - k) + [mth(hashes[:k])]

def verify_path(index, size, lh, proof, root):  # RFC 9162 section 2.1.3.2
    if index >= size: return False
    fn, sn, r = index, size - 1, lh
    for p in proof:
        if sn == 0: return False
        if fn & 1 or fn == sn:
            r = node(p, r)
            if not fn & 1:
                while True:
                    fn >>= 1; sn >>= 1
                    if fn & 1 or fn == 0: break
        else:
            r = node(r, p)
        fn >>= 1; sn >>= 1
    return sn == 0 and r == root

def leaf_ok(leaf):
    return (set(leaf) == MEMBERS and leaf["schema"] == SCHEMA and ADDR.fullmatch(leaf["registry"])
            and isinstance(leaf["agent_id"], str) and DEC.fullmatch(leaf["agent_id"])
            and isinstance(leaf["seed_epoch"], int) and not isinstance(leaf["seed_epoch"], bool) and 0 < leaf["seed_epoch"] <= 2**53 - 1
            and HEX64.fullmatch(leaf["predecessor_content_address"])
            and isinstance(leaf["algorithm"], str) and leaf["algorithm"] in ALGORITHMS
            and isinstance(leaf["pq_pubkey"], str) and LOWHEX.fullmatch(leaf["pq_pubkey"])
            and len(leaf["pq_pubkey"]) == 2 * ALGORITHMS[leaf["algorithm"]])

def build(leaves):
    """Returns (root_hex, ordered leaf bytes, paths) for a fleet's leaf list."""
    raw = sorted((jcs(l) for l in leaves), key=leaf_hash)
    hs = [leaf_hash(b) for b in raw]
    return mth(hs).hex(), raw, [path(hs, i) for i in range(len(hs))]

def check_commitment(record, proof):
    """Check (7)(d): the commitment proof over the replacement keys. Returns (evidence, reason, leaf)."""
    if proof is None or "leaf" not in proof or "path" not in proof: return U, "proof_unavailable", None
    if not (isinstance(record.get("recovery_root"), str) and HEX64.fullmatch(record["recovery_root"])): return F, "root_format", None
    try:
        raw = bytes.fromhex(proof["leaf"]); leaf = json.loads(raw)
    except (ValueError, TypeError):
        return F, "leaf_not_json", None
    if not isinstance(leaf, dict) or jcs(leaf) != raw: return F, "leaf_not_canonical", None
    if not leaf_ok(leaf): return F, "leaf_members", None
    if leaf["seed_epoch"] != record["seed_epoch"]: return F, "leaf_epoch", None
    if record.get("leaves") is not None:                     # full list published: recompute, check uniqueness
        ids = [(l["registry"], l["agent_id"]) for l in record["leaves"]]
        if len(ids) != len(set(ids)): return F, "duplicate_identity", None
        root, _, _ = build(record["leaves"])
        if root != record["recovery_root"] or len(ids) != record["leaf_count"]: return F, "root_mismatch", None
    lp = [bytes.fromhex(h) for h in proof["path"]]
    if not verify_path(proof["leaf_index"], record["leaf_count"], leaf_hash(raw), lp, bytes.fromhex(record["recovery_root"])):
        return F, "path_mismatch", None
    return V, None, leaf

def check_fields(leaf, identity, b):
    """Check (7)(h): the committed fields equal the identity and b's members."""
    return (leaf["registry"] == identity["registry"] and leaf["agent_id"] == identity["agent_id"]
            and leaf["predecessor_content_address"] == b["predecessor_content_address"]
            and leaf["algorithm"] == b["algorithm"] and leaf["pq_pubkey"] == b["pq_pubkey"])

def run_case(c):
    ev, reason, leaf = check_commitment(c["record"], c.get("proof"))
    if ev != V: return ev, reason
    if not check_fields(leaf, c["identity"], c["successor"]): return F, "committed_fields"
    return V, None

# ── vector generation ────────────────────────────────────────────────────────────────────────────
REG = "0x8b5af3a59f81c7e16617e8eb824bc6ffb792a2c3"
def placeholder_key(seed, alg="ML-DSA-65"):
    """Deterministic stand-in of exactly the key length of `alg`. Not a key: the commitment check
    reads the format, never the key itself."""
    n = ALGORITHMS[alg]
    out = b"".join(hashlib.sha256(f"{seed}-{i}".encode()).digest() for i in range((n + 31) // 32))
    return out[:n].hex()

def mk_leaf(aid, epoch=1, alg="ML-DSA-65", pk=None, pred=None):
    return {"schema": SCHEMA, "registry": REG, "agent_id": str(aid), "seed_epoch": epoch,
            "predecessor_content_address": pred or hashlib.sha256(f"pred-{aid}".encode()).hexdigest(),
            "algorithm": alg, "pq_pubkey": pk or placeholder_key(f"pk-{aid}-e{epoch}", alg)}

def generate(out):
    import copy
    fleet = [mk_leaf(a) for a in (7, 8, 9, 10, 11)]
    root, raw, paths = build(fleet)
    rec = {"class": "seed_epoch_rotation", "scope": "fleet", "seed_epoch": 1, "recovery_root": root, "leaf_count": len(raw)}
    def idx(aid): return next(i for i, b in enumerate(raw) if json.loads(b)["agent_id"] == str(aid))
    def proof(aid, **o):
        i = idx(aid); p = {"leaf": raw[i].hex(), "leaf_index": i, "path": [h.hex() for h in paths[i]]}; p.update(o); return p
    def succ(aid, **o):
        l = mk_leaf(aid); s = {"predecessor_content_address": l["predecessor_content_address"], "algorithm": l["algorithm"], "pq_pubkey": l["pq_pubkey"]}; s.update(o); return s
    ident = lambda aid: {"registry": REG, "agent_id": str(aid)}
    cases = []
    def case(cid, note, want, reason, record=None, prf=None, aid=8, successor=None, identity=None):
        cases.append({"case_id": cid, "note": note, "record": record or rec, "proof": prf, "identity": identity or ident(aid),
                      "successor": successor or succ(aid), "expected_evidence": want, "expected_reason": reason})
    case("rc_01", "valid inclusion, every committed field matches", V, None, prf=proof(8))
    last = int(json.loads(raw[-1])["agent_id"])                  # leaf index 4: the rightmost leaf
    assert idx(8) != len(raw) - 1, "rc_01 and rc_02 should exercise different leaves"
    case("rc_02", "valid inclusion for the last leaf (leaf_index 4) of a 5-leaf tree (unbalanced right edge)", V, None, prf=proof(last), aid=last)
    full = dict(rec, leaves=fleet)
    case("rc_03", "full leaf list published: root recomputes, identities unique", V, None, record=full, prf=proof(9), aid=9)
    single_root, single_raw, _ = build([mk_leaf(8)])
    case("rc_04", "one-leaf tree: root is the leaf hash, empty path", V, None,
         record=dict(rec, recovery_root=single_root, leaf_count=1), prf={"leaf": single_raw[0].hex(), "leaf_index": 0, "path": []})
    # (7)(d) commitment proof failures
    case("rc_05", "no proof presented", U, "proof_unavailable", prf=None)
    p = proof(8); p["path"][0] = "00" * 32
    case("rc_06", "inclusion path altered", F, "path_mismatch", prf=p)
    case("rc_07", "leaf_index points at another leaf", F, "path_mismatch", prf=proof(8, leaf_index=(idx(8) + 1) % 5))
    case("rc_08", "leaf_count understated", F, "path_mismatch", record=dict(rec, leaf_count=4), prf=proof(8))
    case("rc_09", "leaf_index outside the tree", F, "path_mismatch", prf=proof(8, leaf_index=5))
    l8 = mk_leaf(8); other = jcs(dict(l8, pq_pubkey=mk_leaf(99)["pq_pubkey"])).hex()
    case("rc_10", "leaf bytes replaced, path kept", F, "path_mismatch", prf=proof(8, leaf=other))
    i8 = idx(8); hs = [leaf_hash(b) for b in raw]
    # second-preimage attempt: present the two children of an interior node as a 64-byte "leaf"
    k = 4; left = mth(hs[:2]); right = mth(hs[2:4])
    case("rc_11", "interior node presented as a leaf (domain separation)", F, "leaf_not_json",
         prf={"leaf": (left + right).hex(), "leaf_index": 0, "path": [mth(hs[4:]).hex()]})
    case("rc_12", "leaf not in JCS form (spaces)", F, "leaf_not_canonical",
         prf=proof(8, leaf=json.dumps(l8, sort_keys=True).encode().hex()))
    case("rc_13", "leaf with an extra member", F, "leaf_members", prf=proof(8, leaf=jcs(dict(l8, note="x")).hex()))
    case("rc_14", "leaf with the wrong schema", F, "leaf_members", prf=proof(8, leaf=jcs(dict(l8, schema="erc8373.recovery_leaf.v0")).hex()))
    case("rc_15", "leaf agent_id as an integer", F, "leaf_members", prf=proof(8, leaf=jcs(dict(l8, agent_id=8)).hex()))
    case("rc_16", "leaf registry in mixed case", F, "leaf_members", prf=proof(8, leaf=jcs(dict(l8, registry=REG.upper().replace("0X", "0x"))).hex()))
    e2 = [mk_leaf(a, epoch=2) for a in (7, 8, 9, 10, 11)]; r2, raw2, p2 = build(e2)
    j = next(i for i, b in enumerate(raw2) if json.loads(b)["agent_id"] == "8")
    case("rc_17", "leaf from another epoch's tree, presented under epoch 1", F, "leaf_epoch",
         prf={"leaf": raw2[j].hex(), "leaf_index": j, "path": [h.hex() for h in p2[j]]})
    dup = fleet + [mk_leaf(8, pk="ab" * ALGORITHMS["ML-DSA-65"])]; rd, rawd, pd = build(dup)
    jd = next(i for i, b in enumerate(rawd) if json.loads(b) == mk_leaf(8))
    case("rc_18", "full list has two leaves for one identity", F, "duplicate_identity",
         record={"class": "seed_epoch_rotation", "scope": "fleet", "seed_epoch": 1, "recovery_root": rd, "leaf_count": len(rawd), "leaves": dup},
         prf={"leaf": rawd[jd].hex(), "leaf_index": jd, "path": [h.hex() for h in pd[jd]]})
    case("rc_19", "published leaf list does not match recovery_root", F, "root_mismatch",
         record=dict(rec, leaves=fleet[:4] + [mk_leaf(12)]), prf=proof(8))
    case("rc_20", "recovery_root not 64 lowercase hex digits", F, "root_format", record=dict(rec, recovery_root=root.upper()), prf=proof(8))
    # (7)(h) committed-field failures: the proof verifies, the content does not match b
    case("rc_21", "committed pq_pubkey differs from b's", F, "committed_fields", prf=proof(8), successor=succ(8, pq_pubkey="cd" * ALGORITHMS["ML-DSA-65"]))
    case("rc_22", "committed algorithm differs from b's", F, "committed_fields", prf=proof(8), successor=succ(8, algorithm="ML-DSA-87"))
    case("rc_23", "committed predecessor differs from b's", F, "committed_fields", prf=proof(8), successor=succ(8, predecessor_content_address="ee" * 32))
    case("rc_24", "leaf for agent 9 presented for agent 8", F, "committed_fields", prf=proof(9), identity=ident(8), successor=succ(9))
    case("rc_25", "one-leaf tree, leaf_index 1: outside the tree although the empty path would match", F, "path_mismatch",
         record=dict(rec, recovery_root=single_root, leaf_count=1), prf={"leaf": single_raw[0].hex(), "leaf_index": 1, "path": []})
    four = [mk_leaf(a) for a in (7, 8, 9, 10)]; r4, raw4, p4 = build(four)
    j4 = next(i for i, b in enumerate(raw4) if json.loads(b)["agent_id"] == "8")
    case("rc_26", "4-leaf tree with leaf_count overstated as 8: the path is too short for the claimed size", F, "path_mismatch",
         record=dict(rec, recovery_root=r4, leaf_count=8), prf={"leaf": raw4[j4].hex(), "leaf_index": j4, "path": [h.hex() for h in p4[j4]]})
    case("rc_27", "same 4-leaf tree with the true leaf_count", V, None,
         record=dict(rec, recovery_root=r4, leaf_count=4), prf={"leaf": raw4[j4].hex(), "leaf_index": j4, "path": [h.hex() for h in p4[j4]]})
    def in_tree(bad):
        """A fleet whose leaf for agent 8 is `bad`: the record and path verify, only the leaf format is wrong."""
        lv = [bad if l["agent_id"] == "8" else l for l in fleet]
        rt = sorted((jcs(l) for l in lv), key=leaf_hash); h = [leaf_hash(b) for b in rt]
        i = rt.index(jcs(bad))
        return dict(rec, recovery_root=mth(h).hex(), leaf_count=len(rt)), {"leaf": rt[i].hex(), "leaf_index": i, "path": [path(h, i)[k].hex() for k in range(len(path(h, i)))]}
    short = dict(l8, pq_pubkey=hashlib.sha256(b"short").hexdigest() * 2)
    r, p = in_tree(short)
    case("rc_28", "pq_pubkey of 128 hex digits under ML-DSA-65 (requires 3904): leaf format, though the path verifies", F, "leaf_members",
         record=r, prf=p, successor=succ(8, pq_pubkey=short["pq_pubkey"]))
    other_len = dict(l8, pq_pubkey=placeholder_key("pk-8-e1", "ML-DSA-87"))
    r, p = in_tree(other_len)
    case("rc_29", "pq_pubkey of ML-DSA-87 length under algorithm ML-DSA-65", F, "leaf_members",
         record=r, prf=p, successor=succ(8, pq_pubkey=other_len["pq_pubkey"]))
    unknown = dict(l8, algorithm="ML-DSA-99")
    r, p = in_tree(unknown)
    case("rc_30", "algorithm not in Member formats", F, "leaf_members", record=r, prf=p, successor=succ(8, algorithm="ML-DSA-99"))
    nl = dict(l8, registry=REG + "\n")
    r, p = in_tree(nl)
    case("rc_31", "registry with a trailing newline (JCS escapes it, so the bytes are canonical)", F, "leaf_members",
         record=r, prf=p, identity={"registry": REG + "\n", "agent_id": "8"})
    upper = dict(l8, pq_pubkey=l8["pq_pubkey"].upper())
    r, p = in_tree(upper)
    case("rc_32", "pq_pubkey in uppercase hex", F, "leaf_members", record=r, prf=p, successor=succ(8, pq_pubkey=upper["pq_pubkey"]))
    doc = {"description": "ERC-8373 D5 recovery commitment (draft): JCS leaf per identity, SHA-256, RFC 9162 Merkle tree ordered by leaf hash. "
                          "Each case checks (7)(d) the commitment proof and, if that verifies, (7)(h) the committed fields.",
           "schema": SCHEMA, "fleet": {"leaves": fleet, "recovery_root": root, "ordered_leaf_hashes": [leaf_hash(b).hex() for b in raw]},
           "cases": cases}
    json.dump(doc, open(out, "w"), indent=1); print(f"{len(cases)} cases -> {out}; root {root}")

if __name__ == "__main__":
    if "--generate" in sys.argv:
        generate("recovery-commitment-vectors.json"); sys.exit(0)
    doc = json.load(open(sys.argv[1] if len(sys.argv) > 1 else "recovery-commitment-vectors.json"))
    bad = 0
    for c in doc["cases"]:
        got = run_case(c); want = (c["expected_evidence"], c["expected_reason"])
        bad += got != want
        print(f"{'OK ' if got == want else 'BAD'} {c['case_id']} {got[0]}/{got[1]}" + ("" if got == want else f"  WANT {want}"))
    print(f"{len(doc['cases']) - bad}/{len(doc['cases'])} cases reproduced")
    sys.exit(1 if bad else 0)
