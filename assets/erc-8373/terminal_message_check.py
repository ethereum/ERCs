#!/usr/bin/env python3
"""Reproduces pq-key-binding-v1.terminal-message-vectors.json: the Terminal-record route of Signature verification.
A terminal-record authorization signs SHA-256(UTF-8("erc8373.agent_terminal.v1") || 0x00 || C), C = sha256(JCS(record)),
and the record names its signer in `authority_binding`, which must be the identity's tip at the record's position.
This checks the message and the authority binding, not the PQ signature itself (the signature step is the same
FIPS 204/205 verification as every other role, over these 32 bytes). Standard library only.

usage: python3 terminal_message_check.py [vectors.json] [--mutants]
"""
import hashlib, json, os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
DOMAIN = b"erc8373.agent_terminal.v1"
REQUIRED = ("schema", "registry", "agent_id", "subtype", "authority_binding")


def jcs(o):  # RFC 8785 for these records: strings and integers only, keys sorted by code point
    return json.dumps(o, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode()


def message(record, no_prefix=False):
    c = hashlib.sha256(jcs(record)).digest()
    return c if no_prefix else hashlib.sha256(DOMAIN + b"\x00" + c).digest()


def verify(case, no_prefix=False, authority_ignored=False, schema_ignored=False):
    r = case["record"]
    if not schema_ignored:
        if any(k not in r for k in REQUIRED):
            return {"result": "refuted", "reason": "terminal_record_malformed"}
        if r["schema"] != "erc8373.agent_terminal.v1":
            return {"result": "refuted", "reason": "terminal_record_malformed"}
    if not authority_ignored and r.get("authority_binding") != case["tip_at_position"]:
        return {"result": "refuted", "reason": "terminal_authority_not_tip"}
    m = message(r, no_prefix)
    if bytes.fromhex(case["signed_message_hex"]) != m:
        return {"result": "refuted", "reason": "terminal_signature_message_mismatch"}
    return {"result": "verified", "message": m.hex()}


def run(path, quiet=False, **mut):
    fx = json.load(open(path)); fails = 0
    for c in fx["cases"]:
        got = verify(c, **mut); ok = got == c["expected"]; fails += not ok
        if not quiet:
            print(f"{'OK ' if ok else 'BAD'} {c['name']:<92} {json.dumps(got)[:90]}")
    if not quiet:
        print(f"{len(fx['cases']) - fails}/{len(fx['cases'])} cases reproduced")
    return fails


MUTANTS = (
    ("the domain prefix is dropped (a signature over the bare content-address is accepted)", {"no_prefix": True}),
    ("authority_binding is not compared with the tip at the record's position", {"authority_ignored": True}),
    ("the record's schema and required members are not checked", {"schema_ignored": True}),
)

if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    path = args[0] if args else os.path.join(HERE, "pq-key-binding-v1.terminal-message-vectors.json")
    rc = 1 if run(path) else 0
    if "--mutants" in sys.argv:
        for name, m in MUTANTS:
            killed = run(path, quiet=True, **m) > 0
            print(f"mutant {'killed' if killed else 'SURVIVED'}: {name}")
            rc |= 0 if killed else 1
    sys.exit(rc)
