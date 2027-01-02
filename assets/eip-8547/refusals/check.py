"""Second implementation of the ERC-8547 refusal-entry profile: python check.py

Keccak-256 and the evaluation rules need only the standard library. The ML-DSA-65 signature check needs
`cryptography` 48 or later; without it that one check is reported as SKIPPED, never as passed.
"""
import json
import pathlib
import re
import sys
from datetime import datetime, timedelta

MASK = (1 << 64) - 1


def _rotl(x, n):
    return ((x << n) | (x >> (64 - n))) & MASK if n else x


def keccak256(data: bytes) -> bytes:
    """Keccak-256 as Ethereum uses it (padding 0x01), not NIST SHA3-256."""
    state = [[0] * 5 for _ in range(5)]
    padded = bytearray(data) + b"\x01" + b"\x00" * (135 - len(data) % 136)
    padded[-1] |= 0x80
    for block in range(0, len(padded), 136):
        for i in range(17):
            state[i % 5][i // 5] ^= int.from_bytes(padded[block + 8 * i:block + 8 * i + 8], "little")
        lfsr = 1
        for _ in range(24):
            parity = [state[x][0] ^ state[x][1] ^ state[x][2] ^ state[x][3] ^ state[x][4] for x in range(5)]
            for x in range(5):
                mix = parity[(x - 1) % 5] ^ _rotl(parity[(x + 1) % 5], 1)
                for y in range(5):
                    state[x][y] ^= mix
            x, y, lane = 1, 0, state[1][0]
            for t in range(24):
                x, y = y, (2 * x + 3 * y) % 5
                lane, state[x][y] = state[x][y], _rotl(lane, (t + 1) * (t + 2) // 2 % 64)
            for y in range(5):
                row = [state[x][y] for x in range(5)]
                for x in range(5):
                    state[x][y] = row[x] ^ (~row[(x + 1) % 5] & row[(x + 2) % 5] & MASK)
            for j in range(7):
                lfsr = ((lfsr << 1) ^ ((lfsr >> 7) * 0x71)) % 256
                if lfsr & 2:
                    state[0][0] ^= 1 << ((1 << j) - 1)
    return b"".join(state[i % 5][i // 5].to_bytes(8, "little") for i in range(4))


def entries_root(entries):
    level = [keccak256(b"\x00" + e.encode()) for e in entries]
    if not level:
        return "0x" + keccak256(b"\x02").hex()
    while len(level) > 1:
        level = [keccak256(b"\x01" + level[i] + level[i + 1]) if i + 1 < len(level) else level[i]
                 for i in range(0, len(level), 2)]
    return "0x" + level[0].hex()


def expected_message(att):
    wallet_set = keccak256(json.dumps(att["wallets"], separators=(",", ":")).encode()).hex()
    return (f'{{"v":2,"standard":"pq-agent-log","agentRegistry":"{att["agentRegistry"]}",'
            f'"agentId":{att["agentId"]},"day":"{att["day"]}","wallets":"0x{wallet_set}",'
            f'"entries":{len(att["entries"])},"root":"{entries_root(att["entries"])}"}}')


def signature_ok(att):
    """True or False, or None when no ML-DSA implementation is installed."""
    try:
        from cryptography.exceptions import InvalidSignature
        from cryptography.hazmat.primitives.asymmetric.mldsa import MLDSA65PublicKey
    except ImportError:
        return None
    try:
        MLDSA65PublicKey.from_public_bytes(bytes.fromhex(att["publicKey"][2:])).verify(
            bytes.fromhex(att["signature"][2:]), att["message"].encode())
        return True
    except InvalidSignature:
        return False


def when(text):
    return datetime.fromisoformat(text.replace("Z", "+00:00"))


ADDRESS = r"0x[0-9a-f]{40}"
ENTRY = re.compile(
    r"([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]+)?Z)\|refusal\|(eip155:[0-9]+)\|"
    rf"({ADDRESS}|native)\|({ADDRESS})\|([1-9][0-9]*)\|[^|\r\n]*\|")


TIME = r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]+)?Z"


def valid_time(text):
    """A UTC time of the required form that exists: no minute 61, no hour 24."""
    if not isinstance(text, str) or not re.fullmatch(TIME, text):
        return False
    try:
        datetime.strptime(text[:19], "%Y-%m-%dT%H:%M:%S")
    except ValueError:
        return False
    return True


def evaluate(day, entries, signed, source, transfers):
    start = when(day + "T00:00:00Z")
    end = start + timedelta(days=1)
    cited = {e.split("|")[-1] for e in entries if e.split("|")[1:2] != ["refusal"]} - {""}
    # The window stands for block times: whole seconds, so no fraction.
    if not all(valid_time(t) and len(t) == 20 for t in (source["from"], source["to"])):
        raise ValueError("rejected: from and to are not UTC times in whole seconds")
    if not when(source["from"]) < when(source["to"]):
        raise ValueError("rejected: from is not before to")
    results = []
    for index, text in enumerate(entries):
        if text.split("|")[1:2] != ["refusal"]:
            continue
        match = ENTRY.fullmatch(text)
        # Block times are whole seconds, so a fraction in the entry's time is ignored.
        at = when(match[1][:19] + "Z") if match and valid_time(match[1]) else None
        if at is None or not start <= at < end:
            results.append({"entry": index, "outcome": "malformed"})
            continue
        chain, token, recipient, amount = match[2], match[3], match[4], match[5]
        checked = set(signed or []) | set(source["wallets"])
        later = sorted(
            (t for t in transfers if (t["chain"], t["token"]) == (chain, token)
             and t["from"] in checked and at <= when(t["time"]) < when(source["to"])),
            key=lambda t: t["tx"])
        exact = lambda t: (t["to"], t["amount"]) == (recipient, amount)
        sent = {}
        for t in later:
            sent[t["tx"], t["from"]] = sent.get((t["tx"], t["from"]), 0) + int(t["amount"])
        gross = {t["tx"] for t in later if t["to"] == recipient and sent[t["tx"], t["from"]] == int(amount)}
        gross -= {t["tx"] for t in later if exact(t)}
        found = [{"tx": tx, "logged": tx in cited, **({"basis": "total"} if tx in gross else {})}
                 for tx in dict.fromkeys(t["tx"] for t in later if exact(t) or t["tx"] in gross)]
        near = [t for t in later if not exact(t) and t["tx"] not in gross and (t["to"] == recipient or t["tx"] not in cited)]
        extra = {}
        if near:
            extra["related"] = [{"tx": t["tx"], "to": t["to"], "amount": t["amount"], "logged": t["tx"] in cited}
                                for t in near]
        same = [int(t["amount"]) for t in near if t["to"] == recipient]
        if same:
            extra["sameRecipientTotal"] = str(sum(same))
        if found:
            results.append({"entry": index, "outcome": "observed", "matches": found, **extra})
            continue
        native = token == "native"
        kind = "tx-from" if native else "transfer-from"
        reasons = [
            ("no_signed_wallet_set", lambda: signed is None),
            ("wallet_not_covered", lambda: not set(signed) <= set(source["wallets"])),
            ("chain_not_covered", lambda: not source["source"].startswith(chain + "/")),
            ("wrong_source_kind", lambda: source["source"] != f"{chain}/{kind}"),
            ("token_not_listed", lambda: not native and token not in source.get("tokens", [])),
            ("contract_wallet", lambda: native and bool(set(signed) & set(source.get("contractWallets", [])))),
            ("window_not_covered", lambda: not (when(source["from"]) <= at and when(source["to"]) >= end)),
            ("evidence_not_available", lambda: source["evidence"] != "available"),
        ]
        reason = next((name for name, applies in reasons if applies()), None)
        results.append({"entry": index, "outcome": "unknown", "reason": reason, **extra} if reason
                       else {"entry": index, "outcome": "not_observed", **extra})
    return results


def main():
    data = json.loads((pathlib.Path(__file__).parent / "refusal-vectors.json").read_text(encoding="utf-8"))
    att = data["attestation"]
    failed = total = skipped = 0

    def check(ok, name):
        nonlocal failed, total, skipped
        if ok is None:
            skipped += 1
            print("SKIPPED", name)
            return
        total += 1
        failed += not ok
        print("PASS" if ok else "FAIL", name)

    check(keccak256(b"").hex() == "c5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470", "keccak-256 known answer")
    check(expected_message(att) == att["message"], "signed message is canonical for the refusal entry")
    check(signature_ok(att), "ML-DSA-65 signature verifies")
    altered = dict(att, entries=[att["entries"][0].replace("|5000000|", "|5000001|")])
    check(expected_message(altered) != att["message"], "altered amount no longer matches the signed message")
    check(all(c["entries"] == att["entries"] for c in data["cases"] if c.get("signed")), "A to C use the signed entry")
    for case in data["cases"]:
        try:
            got = evaluate(case["day"], case["entries"], case["signedWallets"], case["source"], case["transfers"])
        except ValueError as error:
            if not str(error).startswith("rejected"):
                raise
            got = "rejected"
        check(got == case["expected"], f'{case["id"]} {case["title"]}')
    print(f"{total - failed}/{total} pass" + (f", {skipped} skipped" if skipped else ""))
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
