#!/usr/bin/env python3
"""Recomputes the vectors of ERC-8507 from the formulas of the specification.

    python3 recompute.py

Run from this directory, or pass the directory of the vectors as the only argument. Uses the
Python 3 standard library only: keccak256, the ABI encoding of the values used here, the
canonical form of the documents and the outcome rules are implemented below, so that no value
is taken on trust from another implementation. Exits with status 1 if any value differs.
"""

import json
import pathlib
import sys

# ---------------------------------------------------------------- keccak256

MASK = (1 << 64) - 1


def _rol(value, shift):
    shift %= 64
    return ((value << shift) | (value >> (64 - shift))) & MASK


def _permute(lanes):
    r = 1
    for _ in range(24):
        c = [lanes[x][0] ^ lanes[x][1] ^ lanes[x][2] ^ lanes[x][3] ^ lanes[x][4] for x in range(5)]
        d = [c[(x + 4) % 5] ^ _rol(c[(x + 1) % 5], 1) for x in range(5)]
        lanes = [[lanes[x][y] ^ d[x] for y in range(5)] for x in range(5)]
        x, y = 1, 0
        current = lanes[x][y]
        for t in range(24):
            x, y = y, (2 * x + 3 * y) % 5
            current, lanes[x][y] = lanes[x][y], _rol(current, (t + 1) * (t + 2) // 2)
        for y in range(5):
            row = [lanes[x][y] for x in range(5)]
            for x in range(5):
                lanes[x][y] = row[x] ^ ((~row[(x + 1) % 5]) & row[(x + 2) % 5])
        for j in range(7):
            r = ((r << 1) ^ ((r >> 7) * 0x71)) % 256
            if r & 2:
                lanes[0][0] ^= 1 << ((1 << j) - 1)
    return lanes


def keccak256(data):
    rate = 136
    padded = bytearray(data)
    padded.append(0x01)
    while len(padded) % rate:
        padded.append(0)
    padded[-1] |= 0x80
    lanes = [[0] * 5 for _ in range(5)]
    for offset in range(0, len(padded), rate):
        block = padded[offset:offset + rate]
        for i in range(rate // 8):
            x, y = i % 5, i // 5
            lanes[x][y] ^= int.from_bytes(block[8 * i:8 * i + 8], "little")
        lanes = _permute(lanes)
    out = b"".join(lanes[i % 5][i // 5].to_bytes(8, "little") for i in range(4))
    return out


def k(text):
    return keccak256(text.encode("utf-8"))


# ---------------------------------------------------------------- ABI encoding of static values

def b32(value):
    """bytes32 from hex."""
    raw = bytes.fromhex(value[2:])
    assert len(raw) == 32, value
    return raw


def word(value):
    """One 32-byte word: an int, a bool, an address string or a bytes32 value."""
    if isinstance(value, bool):
        return int(value).to_bytes(32, "big")
    if isinstance(value, int):
        return value.to_bytes(32, "big")
    if isinstance(value, bytes):
        assert len(value) == 32
        return value
    if isinstance(value, str) and value.startswith("0x") and len(value) == 42:
        return bytes(12) + bytes.fromhex(value[2:])
    if isinstance(value, str) and value.startswith("0x") and len(value) == 66:
        return b32(value)
    raise ValueError(value)


def encode(*values):
    return b"".join(word(v) for v in values)


def hexs(raw):
    return "0x" + raw.hex()


# ---------------------------------------------------------------- canonical form of a document

def canonical(document):
    """RFC 8785 for the documents of this proposal: no fractional numbers, ASCII keys."""
    return json.dumps(document, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")


# ---------------------------------------------------------------- checks

failures = []
checked = 0


def expect(label, got, want):
    global checked
    checked += 1
    if isinstance(got, bytes):
        got = hexs(got)
    if isinstance(want, str):
        want = want.lower()
        got = got.lower() if isinstance(got, str) else got
    if got != want:
        failures.append(f"{label}: computed {got}, vector says {want}")


def main():
    here = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else pathlib.Path(__file__).resolve().parent
    load = lambda name: json.loads((here / name).read_text())
    constants = load("constants.json")
    identifiers = load("identifiers.json")
    sets = load("sets.json")
    outcomes = load("outcomes.json")
    interfaces = load("interfaces.json")

    expect("keccak256 of the empty byte string", keccak256(b""),
           "0xc5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470")

    # Tags, kinds, actions, relations: keccak256 of the name.
    preimages = {
        "SCOPE_TAG": "AAF.Scope.v1", "CRITERIA_TAG": "AAF.Criteria.v1", "LIST_TAG": "AAF.List.v1",
        "STATE_TAG": "AAF.ListState.v1", "SET_LEAF_TAG": "AAF.SetLeaf.v1", "BINDING_TAG": "AAF.Binding.v1",
        "DIGEST_TAG": "AAF.StateDigest.v1",
    }
    for name, value in constants["tags"].items():
        expect(f"tag {name}", k(preimages[name]), value)
    for group in ("subjectKinds", "actions", "relations"):
        for name, value in constants[group].items():
            expect(f"{group} {name}", k(name), value)
    # Reason codes: the ASCII string, left-aligned in 32 bytes.
    for name, value in constants["reasons"].items():
        expect(f"reason {name}", name.encode("ascii").ljust(32, b"\0"), value)

    tags = {name: b32(value) for name, value in constants["tags"].items()}
    kinds = {name: b32(value) for name, value in constants["subjectKinds"].items()}
    chain = identifiers["chainId"]

    # Documents: keccak256 of the canonical form.
    examples = here.parent / "examples"
    for path, value in identifiers["documents"].items():
        document = json.loads((examples / path).read_text())
        expect(f"document {path}", keccak256(canonical(document)), value)

    # Subject keys: keccak256(abi.encode(kind, chainId, namespace, id)).
    for subject in identifiers["subjects"]:
        ref = subject["ref"]
        key = keccak256(encode(kinds[ref["kind"]], ref["chainId"], ref["namespace"], ref["id"]))
        expect(f"subject key {subject['label']}", key, subject["key"])

    # Scope: keccak256(abi.encode(SCOPE_TAG, chainid, anchor, context, documentHash)).
    for scope in identifiers["scopes"]:
        s = scope["scope"]
        expect(f"scope {scope['name']}",
               keccak256(encode(tags["SCOPE_TAG"], chain, s["anchor"], s["context"], s["documentHash"])), scope["id"])

    # Criteria: keccak256(abi.encode(CRITERIA_TAG, chainid, documentHash, module, moduleCodeHash,
    # moduleConfig, rule, fanout)).
    for criteria in identifiers["criteria"]:
        c = criteria["criteria"]
        expect(f"criteria {criteria['name']}",
               keccak256(encode(tags["CRITERIA_TAG"], chain, c["documentHash"], c["module"], c["moduleCodeHash"],
                                c["moduleConfig"], c["rule"], c["fanout"])), criteria["id"])

    # List: keccak256(abi.encode(LIST_TAG, chainid, registry, creator, polarity, mode, source, salt)).
    # State at revision 1, created and not yet written: keccak256(abi.encode(STATE_TAG, listId,
    # revision, manager, closed, criteriaId, setRoot, sourcePin, sourceState)).
    registry = identifiers["registry"]
    states = {}
    for lst in identifiers["lists"]:
        c = lst["config"]
        list_id = keccak256(encode(tags["LIST_TAG"], chain, registry, lst["creator"], c["polarity"], c["mode"],
                                   c["source"], c["salt"]))
        expect(f"list {lst['name']}", list_id, lst["id"])
        source_state = states.get(c["source"].lower(), bytes(32))
        state = keccak256(encode(tags["STATE_TAG"], lst["id"], lst["revision"], lst["creator"], False,
                                 c["criteriaId"], bytes(32), c["sourcePin"], source_state))
        expect(f"state of {lst['name']} at revision {lst['revision']}", state, lst["stateHash"])
        states[lst["id"].lower()] = state

    # Binding: keccak256(abi.encode(BINDING_TAG, chainid, guard, consumer, scopeId, salt)); its
    # configuration hash is keccak256(abi.encode(config)).
    guard = identifiers["guard"]
    for binding in identifiers["bindings"]:
        expect(f"binding {binding['name']}",
               keccak256(encode(tags["BINDING_TAG"], chain, guard, binding["consumer"], binding["scopeId"],
                                binding["salt"])), binding["id"])
        if "configHash" in binding:
            expect(f"configuration hash of {binding['name']}",
                   keccak256(bytes.fromhex(binding["encoded"][2:])), binding["configHash"])

    # State digest: keccak256(abi.encode(DIGEST_TAG, bindingId, bindingVersion, stateHashes)) with
    # stateHashes a bytes32[]: head of four words, the array at offset 0x80.
    for digest in identifiers["digests"]:
        hashes = [b32(entry["stateHash"]) for entry in digest["lists"]]
        raw = encode(tags["DIGEST_TAG"], digest["bindingId"], digest["version"], 0x80, len(hashes)) + b"".join(hashes)
        expect(f"state digest {digest['name']}", keccak256(raw), digest["digest"])

    # Committed sets.
    check_sets(sets, tags["SET_LEAF_TAG"], constants["reasons"])

    # Interfaces: selector = first four bytes of keccak256 of the signature; identifier = XOR.
    for name, entry in interfaces.items():
        identifier = 0
        for signature, selector in entry["functions"].items():
            computed = k(signature)[:4]
            expect(f"selector {name}.{signature}", "0x" + computed.hex(), selector)
            identifier ^= int.from_bytes(computed, "big")
        expect(f"interface identifier {name}", f"0x{identifier:08x}", entry["interfaceId"])

    check_outcomes(outcomes)

    print(f"{checked} values recomputed, {len(failures)} differ")
    for failure in failures:
        print("FAIL " + failure)
    sys.exit(1 if failures else 0)


# ---------------------------------------------------------------- committed sets (Section 6.7)

def depth_of(size):
    depth = 0
    while (1 << depth) < size:
        depth += 1
    return depth


def leaf(tag, index, key):
    return keccak256(encode(tag, index, key))


def root_of(tag, keys):
    depth = depth_of(len(keys))
    level = [leaf(tag, i, keys[i]) for i in range(len(keys))] + [bytes(32)] * ((1 << depth) - len(keys))
    while len(level) > 1:
        level = [keccak256(level[j] + level[j + 1]) for j in range(0, len(level), 2)]
    return level[0]


def climb(node, index, path):
    """path[l] is the sibling at level l; bit l of index says on which side it is."""
    for sibling in path:
        node = keccak256(node + sibling) if index & 1 == 0 else keccak256(sibling + node)
        index >>= 1
    return node


def decode_proof(raw):
    """abi.encode(SetProof) with SetProof = (bool, uint256, bytes32[], bytes32, bytes32, bytes32[])."""
    w = lambda at: raw[at:at + 32]
    base = int.from_bytes(w(0), "big")
    head = lambda i: w(base + 32 * i)

    def array(i):
        at = base + int.from_bytes(head(i), "big")
        n = int.from_bytes(w(at), "big")
        return [w(at + 32 * (j + 1)) for j in range(n)]

    return {
        "member": int.from_bytes(head(0), "big") == 1,
        "index": int.from_bytes(head(1), "big"),
        "path": array(2),
        "lowKey": head(3),
        "highKey": head(4),
        "highPath": array(5),
    }


def verify(tag, root, kind, size, key, proof):
    """The rules of Section 6.7. kind: 1 MEMBERSHIP, 2 SORTED. Returns (match, reason)."""
    depth = depth_of(size)
    if proof["index"] >= size or len(proof["path"]) != depth:
        return 0, "PROOF_INVALID"
    if proof["member"]:
        if climb(leaf(tag, proof["index"], key), proof["index"], proof["path"]) != root:
            return 0, "PROOF_INVALID"
        return 1, "SET_MEMBER"
    if kind != 2:
        return 0, "NEGATIVE_UNSUPPORTED"
    if proof["index"] + 1 >= size or len(proof["highPath"]) != depth:
        return 0, "PROOF_INVALID"
    if not (proof["lowKey"] < key < proof["highKey"]):
        return 0, "PROOF_INVALID"
    if (climb(leaf(tag, proof["index"], proof["lowKey"]), proof["index"], proof["path"]) != root
            or climb(leaf(tag, proof["index"] + 1, proof["highKey"]), proof["index"] + 1, proof["highPath"]) != root):
        return 0, "PROOF_INVALID"
    return 2, "SET_NON_MEMBER"


def check_sets(sets, tag, reasons):
    expect("set leaf tag", tag, sets["leafTag"])
    keys = [b32(key) for key in sets["sortedKeys"]]
    expect("sorted set: keys strictly ascending, sentinels at both ends",
           keys == sorted(set(keys)) and keys[0] == bytes(32) and keys[-1] == b"\xff" * 32, True)
    expect("sorted set root", root_of(tag, keys), sets["sortedRoot"])
    for case in sets["cases"]:
        proof = decode_proof(bytes.fromhex(case["evidence"][2:]))
        result, reason = verify(tag, b32(case["root"]), case["kind"], case["size"], b32(case["key"]), proof)
        expect(f"set case '{case['label']}' result", result, case["expect"])
        expect(f"set case '{case['label']}' reason", reasons[reason], case["reason"])


# ---------------------------------------------------------------- outcome rules (Sections 8.5, 8.6)

UNDETERMINED, MATCH, NO_MATCH = 0, 1, 2
INDETERMINATE, ALLOW, DENY, NOT_APPLICABLE = 0, 1, 2, 3


def determined(allow, deny, on_conflict, on_no_match):
    if allow == MATCH and deny == MATCH:
        return on_conflict
    if allow == MATCH:
        return ALLOW
    if deny == MATCH:
        return DENY
    return on_no_match


def outcome(allow, deny, on_conflict, on_no_match):
    """An outcome stands only if it is the same for every resolution of an undetermined side."""
    allows = [MATCH, NO_MATCH] if allow == UNDETERMINED else [allow]
    denies = [MATCH, NO_MATCH] if deny == UNDETERMINED else [deny]
    results = {determined(a, d, on_conflict, on_no_match) for a in allows for d in denies}
    return results.pop() if len(results) == 1 else INDETERMINATE


def side(results, threshold):
    if not results:
        return NO_MATCH
    m = sum(1 for r in results if r == MATCH)
    u = sum(1 for r in results if r == UNDETERMINED)
    if m >= threshold:
        return MATCH
    if m + u < threshold:
        return NO_MATCH
    return UNDETERMINED


def check_outcomes(vectors):
    for i in range(vectors["count"]):
        got = outcome(vectors["allowSide"][i], vectors["denySide"][i], vectors["onConflict"][i], vectors["onNoMatch"][i])
        expect(f"outcome combination {i}", got, vectors["outcome"][i])
    t = vectors["thresholds"]
    for i in range(vectors["thresholdCount"]):
        got = side([t["first"][i], t["second"][i], t["third"][i]], t["threshold"][i])
        expect(f"side combination {i}", got, t["side"][i])


if __name__ == "__main__":
    main()
