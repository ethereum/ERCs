"""ERC-8547 coordination-entry profile, first implementation: python check.py

Standard library only. The ML-DSA-65 signature check needs `cryptography` 48 or later; without it that one check is
reported as SKIPPED, never as passed.
"""
import json
import pathlib
import re
import sys
from datetime import datetime, timezone

MASK = (1 << 64) - 1
RHO = [1, 3, 6, 10, 15, 21, 28, 36, 45, 55, 2, 14, 27, 41, 56, 8, 25, 43, 62, 18, 39, 61, 20, 44]
PI = [10, 7, 11, 17, 18, 3, 5, 16, 8, 21, 24, 4, 15, 23, 19, 13, 12, 2, 20, 14, 22, 9, 6, 1]


def _round_constants():
    out, r = [], 1
    for _ in range(24):
        c = 0
        for j in range(7):
            if r & 1:
                c |= 1 << ((1 << j) - 1)
            r = (r << 1) ^ (0x171 if r & 0x80 else 0)
        out.append(c)
    return out


RC = _round_constants()


def keccak256(data):
    """Keccak-256 as Ethereum uses it (padding 0x01), not NIST SHA3-256."""
    s = [0] * 25
    p = bytearray(data) + b"\x01" + bytes(135 - len(data) % 136)
    p[-1] |= 0x80
    for at in range(0, len(p), 136):
        for i in range(17):
            s[i] ^= int.from_bytes(p[at + 8 * i:at + 8 * i + 8], "little")
        for rc in RC:
            c = [s[x] ^ s[x + 5] ^ s[x + 10] ^ s[x + 15] ^ s[x + 20] for x in range(5)]
            for x in range(5):
                d = c[(x + 4) % 5] ^ ((c[(x + 1) % 5] << 1 | c[(x + 1) % 5] >> 63) & MASK)
                for y in range(0, 25, 5):
                    s[x + y] ^= d
            t = s[1]
            for r, i in zip(RHO, PI):
                s[i], t = (t << r | t >> (64 - r)) & MASK, s[i]
            for y in range(0, 25, 5):
                a = s[y:y + 5]
                for x in range(5):
                    s[x + y] = a[x] ^ (~a[(x + 1) % 5] & a[(x + 2) % 5] & MASK)
            s[0] ^= rc
    return b"".join(x.to_bytes(8, "little") for x in s[:4])


def hexed(b):
    return "0x" + b.hex()


def raw(text, size=None):
    if not re.fullmatch("0x(?:[0-9a-f]{2})*", text) or size not in (None, len(text) // 2 - 1):
        raise ValueError("hex")
    return bytes.fromhex(text[2:])


def word(n):
    return int(n).to_bytes(32, "big")


def decimal(text):
    if not re.fullmatch("0|[1-9][0-9]*", text):
        raise ValueError("decimal")
    return word(text)


def address_word(a):
    return bytes(12) + raw(a, 20)


def tail(b):
    return word(len(b)) + b + bytes(-len(b) % 32)


EXECUTED = hexed(keccak256(b"CoordinationExecuted(bytes32,address,bool,uint256,bytes)"))
ACCEPTED = hexed(keccak256(b"CoordinationAccepted(bytes32,address,bytes32,uint256,uint256)"))
PROPOSED = hexed(keccak256(b"CoordinationProposed(bytes32,address,bytes32,uint256,uint256)"))
TRANSFER = hexed(keccak256(b"Transfer(address,address,uint256)"))
INTENT_TYPE = keccak256(b"AgentIntent(bytes32 payloadHash,uint64 expiry,uint64 nonce,address agentId,bytes32 coordinationType,"
                        b"uint256 coordinationValue,address[] participants)")
PAYLOAD_TYPE = keccak256(b"CoordinationPayload(bytes32 version,bytes32 coordinationType,bytes coordinationData,bytes32 conditionsHash,"
                         b"uint256 timestamp,bytes metadata)")


def intent_hash(i):
    if not isinstance(i["participants"], list):
        raise ValueError("participants")
    return hexed(keccak256(b"".join([
        INTENT_TYPE, raw(i["payloadHash"], 32), decimal(i["expiry"]), decimal(i["nonce"]), address_word(i["agentId"]), raw(i["coordinationType"], 32),
        decimal(i["coordinationValue"]), keccak256(b"".join(address_word(p) for p in i["participants"]))])))


def payload_hash(p, form):
    """ERC-8001 fixes no encoding: `form` is what the listed coordinator computes. ValueError for a form this program does not know."""
    data, meta = raw(p["coordinationData"]), raw(p["metadata"])
    head = [raw(p["version"], 32), raw(p["coordinationType"], 32)], [raw(p["conditionsHash"], 32), decimal(p["timestamp"])]
    if form == "abi":
        parts = [*head[0], word(192), *head[1], word(192 + len(tail(data))), tail(data), tail(meta)]
    elif form in ("abi-hashed", "eip712"):
        parts = [*([PAYLOAD_TYPE] if form == "eip712" else []), *head[0], keccak256(data), *head[1], keccak256(meta)]
    else:
        raise ValueError("payloadHash form")
    return hexed(keccak256(b"".join(parts)))


def checked(function, value, want):
    """`value` if its hash is `want`; None if it is missing, malformed or another one."""
    try:
        return value if value and function(value) == want else None
    except (KeyError, TypeError, ValueError, OverflowError, AttributeError):
        return None


def seconds(text):
    return datetime.strptime(text[:19], "%Y-%m-%dT%H:%M:%S").replace(tzinfo=timezone.utc).timestamp()


HASH, ADDRESS = "0x[0-9a-f]{64}", "0x[0-9a-f]{40}"
ENTRY = re.compile(rf"([0-9]{{4}}-[0-9]{{2}}-[0-9]{{2}}T[0-9]{{2}}:[0-9]{{2}}:[0-9]{{2}}(?:\.[0-9]+)?Z)\|erc8001\|(eip155:[0-9]+)\|"
                   rf"(?:({HASH})\|({ADDRESS})\|({HASH})\||(?:{ADDRESS})?\|({ADDRESS})\|({HASH})\|({HASH}))")


def parse(text, day):
    """(chain, tx, coordinator, intentHash) or None when malformed."""
    m = ENTRY.fullmatch(text)
    try:
        if not m or not 0 <= seconds(m[1]) - seconds(day + "T00:00:00Z") < 86400:
            return None
    except ValueError:
        return None
    return (m[2], m[3], m[4], m[5]) if m[3] else (m[2], m[8], m[6], m[7])


def executions(tx, listed):
    """(logIndex, coordinator, intentHash) of the successful executions by listed coordinators."""
    return [(l["logIndex"], l["address"], l["topics"][1]) for l in tx["logs"]
            if l["address"] in listed and is_execution(l) and int(l["data"][2:66], 16) == 1]


def is_execution(l):
    return len(l["topics"]) == 3 and l["topics"][0] == EXECUTED


def topic_address(t):
    return "0x" + t[26:]


def preimage(evidence, coordinator, ih):
    """(intent, payload) as far as they are available and match their hashes."""
    pre = evidence["preimages"].get(ih)
    if not isinstance(pre, dict):
        return None, None
    intent = checked(intent_hash, pre.get("intent"), ih)
    return intent, intent and checked(lambda p: payload_hash(p, coordinator.get("payloadHash")), pre.get("payload"), intent["payloadHash"])


def payment(evidence, listed, coordinator, ih):
    """(terms, None) of an executed payment.v1 coordination, or (None, why it was not read)."""
    intent, payload = preimage(evidence, listed[coordinator], ih)
    if not payload:
        return None, {"reason": "payload_not_available"}
    reader = next((f["reader"] for f in listed[coordinator]["formats"]
                   if (f["coordinationType"], f["version"]) == (payload["coordinationType"], payload["version"])), None)
    if reader != "payment.v1":
        return None, {"reason": "format_not_listed"}
    d = raw(payload["coordinationData"])
    if len(d) != 96 or any(d[:12]) or any(d[32:44]) or not any(d[64:]):
        return None, {"reader": reader, "reason": "undecodable"}
    return (hexed(d[12:32]), intent["agentId"], hexed(d[44:64]), int.from_bytes(d[64:], "big")), None


def read_payload(evidence, listed, coordinator, ih, tx):
    terms, why = payment(evidence, listed, coordinator, ih)
    if why:
        return {**why, "effect": "unread"}
    seen = sum((l["address"], topic_address(l["topics"][1]), topic_address(l["topics"][2]), int(l["data"], 16)) == terms for l in tx["logs"]
               if len(l["topics"]) == 3 and l["topics"][0] == TRANSFER and len(l["data"]) == 66)
    runs = [payment(evidence, listed, c, h)[0] for _, c, h in executions(tx, listed)]
    effect = "not_observed" if not seen else "observed" if None not in runs and runs.count(terms) == seen else "ambiguous"
    return {"reader": "payment.v1", "effect": effect}


def judge(entry, day, signed, source, evidence):
    chain, tx_hash, coordinator, ih = entry
    listed = {c["address"]: c for c in source["coordinators"]}
    unknown, refuted = (lambda r: {"outcome": "unknown", "reason": r}), (lambda r: {"outcome": "refuted", "reason": r})
    if signed is None:
        return unknown("no_signed_wallet_set")
    if chain != source["chain"]:
        return unknown("chain_not_read")
    if coordinator not in listed:
        return unknown("coordinator_not_recognised")
    tx = evidence["transactions"].get(tx_hash)
    if tx is None:
        return unknown("transaction_not_found")
    if tx["block"] > source["finalizedBlock"]:
        return unknown("not_final")
    if tx["status"] != 1:
        return refuted("reverted")
    if not 0 <= tx["blockTimestamp"] - seconds(day + "T00:00:00Z") < 86400:
        return refuted("block_outside_day")
    if not any(is_execution(l) and (l["address"], l["topics"][1]) == (coordinator, ih) for l in tx["logs"]):
        return refuted("not_executed")
    at = [n for n, c, h in executions(tx, listed) if (c, h) == (coordinator, ih)]
    if not at:
        return refuted("execution_failed")
    intent, payload = preimage(evidence, listed[coordinator], ih)
    if not intent:
        return unknown("intent_not_available")
    if not set(signed) & set(intent["participants"]):
        return refuted("not_a_party")
    if tx["blockTimestamp"] >= int(intent["expiry"]):
        return refuted("expired")
    here = (tx["block"], tx["transactionIndex"], min(at))
    accepted = {topic_address(l["topics"][2]) for t in evidence["transactions"].values() for l in t["logs"]
                if len(l["topics"]) == 3 and l["topics"][1] == ih and l["address"] == coordinator
                and (l["topics"][0] == ACCEPTED or l["topics"][0] == PROPOSED and topic_address(l["topics"][2]) == intent["agentId"])
                and (t["block"], t["transactionIndex"], l["logIndex"]) < here}
    if not set(intent["participants"]) <= accepted:
        return unknown("acceptance_not_found")
    out = {"outcome": "confirmed", "role": "proposer" if intent["agentId"] in signed else "participant", "participants": intent["participants"],
           "payload": read_payload(evidence, listed, coordinator, ih, tx)}
    if payload:
        out["conditionsHash"] = payload["conditionsHash"]
    return out


def evaluate(day, entries, signed, source, evidence):
    results, first = [], {}
    for n, text in enumerate(entries):
        if text.split("|")[1:2] != ["erc8001"]:
            continue
        entry = parse(text, day)
        if entry is None:
            results.append({"entry": n, "outcome": "malformed"})
            continue
        same = {"sameAs": first[entry]} if entry in first else {}
        first.setdefault(entry, n)
        results.append({"entry": n, **judge(entry, day, signed, source, evidence), **same})
    return results


def report(att, source, results):
    """RFC 8785 bytes. Every key and string here is ASCII and every number a small integer, so sorting is enough."""
    return json.dumps({"v": 1, "standard": "pq-agent-log-coordination-report", "messageHash": hexed(keccak256(att["message"].encode())),
                       "source": source, "coordinations": results}, sort_keys=True, separators=(",", ":")).encode()


def expected_message(att):
    level = [keccak256(b"\x00" + e.encode()) for e in att["entries"]]
    while len(level) > 1:
        level = [keccak256(b"\x01" + level[i] + level[i + 1]) if i + 1 < len(level) else level[i] for i in range(0, len(level), 2)]
    wallets = hexed(keccak256(json.dumps(att["wallets"], separators=(",", ":")).encode()))
    return (f'{{"v":2,"standard":"pq-agent-log","agentRegistry":"{att["agentRegistry"]}","agentId":{att["agentId"]},"day":"{att["day"]}",'
            f'"wallets":"{wallets}","entries":{len(att["entries"])},"root":"{hexed(level[0])}"}}')


def signature_ok(att):
    try:
        from cryptography.exceptions import InvalidSignature
        from cryptography.hazmat.primitives.asymmetric.mldsa import MLDSA65PublicKey
    except ImportError:
        return None
    try:
        MLDSA65PublicKey.from_public_bytes(raw(att["publicKey"])).verify(raw(att["signature"]), att["message"].encode())
        return True
    except InvalidSignature:
        return False


def main():
    data = json.loads((pathlib.Path(__file__).parent / "coordination-vectors.json").read_text(encoding="utf-8"))
    att, rows = data["attestation"], []
    rows.append((hexed(keccak256(b"")) == "0xc5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470", "keccak-256 known answer"))
    rows.append((expected_message(att) == att["message"], "signed message is canonical"))
    rows.append((signature_ok(att), "ML-DSA-65 signature verifies"))
    rows.append((all(c["entries"] == att["entries"] for c in data["cases"] if c.get("signed")), "case A uses the signed entry"))
    for c in data["cases"]:
        got = evaluate(c["day"], c["entries"], c["signedWallets"], c["source"], c["evidence"])
        rows.append((got == c["expected"], f'{c["id"]} {c["title"]}'))
        if c["id"] == data["report"]["case"]:
            b = report(att, c["source"], got)
            rows.append((b.decode() == data["report"]["bytes"] and hexed(keccak256(b)) == data["report"]["keccak256"], "report bytes and hash"))
    for ok, name in rows:
        print("SKIPPED" if ok is None else "PASS" if ok else "FAIL", name)
    count = lambda v: sum(ok is v for ok, _ in rows)
    print(f"{count(True)}/{count(True) + count(False)} pass" + (f", {count(None)} skipped" if count(None) else ""))
    sys.exit(bool(count(False)))


if __name__ == "__main__":
    main()
