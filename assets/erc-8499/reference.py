"""Reference derivation for ERC-8499: post-quantum key paths for Ethereum wallets.

Standard library only. It derives SLIP-0021 nodes from a BIP-39 seed and the SLIP-0027 input values
of a key pair at an Ethereum path. For ML-DSA-65 public keys, see check-public-keys.cjs.

Usage:
    python3 reference.py                       print the test vectors as JSON
    python3 reference.py vectors.json          check the test vectors
    python3 reference.py --slip27 FILE         check SLIP-0027's published vectors (all x12 seed)
"""
import hashlib
import hmac
import json
import re
import sys
import unicodedata

FIRST_LABEL = "SLIP-0028"
COIN_TYPE_EVM = 60         # every EVM chain


# ---------------------------------------------------------------- BIP-39 and SLIP-0021

def bip39_seed(words, passphrase=""):
    """64-byte BIP-39 seed. The caller has already checked the words and their checksum."""
    m = unicodedata.normalize("NFKD", words).encode()
    s = unicodedata.normalize("NFKD", "mnemonic" + passphrase).encode()
    return hashlib.pbkdf2_hmac("sha512", m, s, 2048)


def master(secret):
    """SLIP-0021 master node. The first half derives children; the second half is Key(m)."""
    return hmac.new(b"Symmetric key seed", secret, hashlib.sha512).digest()


def child(node, label):
    return hmac.new(node[:32], b"\x00" + label, hashlib.sha512).digest()


def label_bytes(label):
    return label if isinstance(label, bytes) else label.encode("ascii")


def node_at(secret, labels):
    node = master(secret)
    for label in labels:
        node = child(node, label_bytes(label))
    return node


def key(node):
    return node[32:64]


def int_label(i):
    """SLIP-0027 integer label: shortest decimal ASCII."""
    if not isinstance(i, int) or i < 0:
        raise ValueError("integer labels are non-negative integers")
    return str(i)


def wallet_identifier(secret):
    """Key(m / "SLIP-0021" / "Wallet identifier"); wallets display its first 4 bytes."""
    return key(node_at(secret, ["SLIP-0021", "Wallet identifier"]))


# ---------------------------------------------------------------- SLIP-0027 input values

def registry(scheme):
    """Input labels and lengths for the SLIP-0027 registry rows used in the examples."""
    if re.fullmatch(r"ML-DSA-(44|65|87)", scheme):
        return [("seed", 32)]
    if re.fullmatch(r"ML-KEM-(512|768|1024)", scheme):
        return [("d", 32), ("z", 32)]
    m = re.fullmatch(r"SLH-DSA-(SHA2|SHAKE)-(128|192|256)[sf]", scheme)
    if m:
        n = int(m.group(2)) // 8
        return [("SK.seed", n), ("SK.prf", n), ("PK.seed", n)]
    m = re.fullmatch(r"XMSS(MT)?-(SHA2|SHAKE256)_[0-9/]+_(192|256)", scheme)
    if m:
        n = int(m.group(3)) // 8
        return [("S_XMSS", n), ("SK_PRF", n), ("SEED", n)]
    m = re.fullmatch(r"LMS_(SHA256|SHAKE)_M(24|32)_H(5|10|15|20|25)_W[1248]", scheme)
    if m:
        return [("I", 16), ("SEED", int(m.group(2)))]
    raise KeyError(f"not in this table: {scheme}")


def input_values(secret, path, scheme):
    """Each input value is Key(path / input label)[0:length]; exactly one label of the path is the scheme."""
    if sum(1 for label in path if label_bytes(label) == scheme.encode("ascii")) != 1:
        raise ValueError("exactly one label of the path is the scheme label")
    base = node_at(secret, path)
    return {name: key(child(base, name.encode("ascii")))[:length] for name, length in registry(scheme)}


# ---------------------------------------------------------------- ERC-8499 paths

def ethereum_path(account, account_type, scheme, key_index):
    """m / "SLIP-0028" / "60" / <account> / <account type> / <scheme label> / <key index>"""
    return [FIRST_LABEL, int_label(COIN_TYPE_EVM), int_label(account), account_type, scheme, int_label(key_index)]


def stateful_path(account, account_type, scheme, context, instance):
    """m / "SLIP-0028" / "60" / <account> / <account type> / <scheme label> / <context> / <instance>"""
    if len(context) != 32 or len(instance) != 32:
        raise ValueError("context and instance are 32 bytes each")
    return [FIRST_LABEL, int_label(COIN_TYPE_EVM), int_label(account), account_type, scheme, context, instance]


def account_secret(secret, account, application_label, secret_label):
    """Key(m / "SLIP-0028" / "60" / <account> / <application label> / <secret label>), 32 bytes."""
    return key(node_at(secret, [FIRST_LABEL, int_label(COIN_TYPE_EVM), int_label(account),
                                application_label, secret_label]))


# ---------------------------------------------------------------- test vectors

PHRASES = [
    {"mnemonic": " ".join(["abandon"] * 23 + ["art"]), "passphrase": ""},
    {"mnemonic": " ".join(["all"] * 12), "passphrase": ""},
    {"mnemonic": " ".join(["abandon"] * 23 + ["art"]), "passphrase": "TREZOR"},
    {"mnemonic": " ".join(["abandon"] * 23 + ["art"]), "passphrase": "Contrase\u00f1a n\u00ba 1"},  # needs NFKD
]

KEYS = [
    (0, "mldsa65-v1", "ML-DSA-65", 0),
    (0, "mldsa65-v1", "ML-DSA-65", 1),
    (1, "mldsa65-v1", "ML-DSA-65", 0),
    (0, "pace-mldsa65-v1", "ML-DSA-65", 0),
    (1, "pace-mldsa65-v1", "ML-DSA-65", 0),
    (0, "example.org/account", "SLH-DSA-SHAKE-128s", 0),
    (0, "example.org/stealth", "ML-KEM-768", 0),
]

PASSPHRASE_KEYS = [(10, "mldsa65-v1", "ML-DSA-65", 12)]

STATEFUL = (0, "example.org/account", "LMS_SHA256_M32_H10_W4", bytes(range(32)), bytes(range(32, 64)))


def show(label):
    return label.hex() if isinstance(label, bytes) else label


def vectors():
    out = []
    for p in PHRASES:
        seed = bip39_seed(p["mnemonic"], p["passphrase"])
        identifier = wallet_identifier(seed).hex()
        entry = {
            "mnemonic": p["mnemonic"],
            "passphrase": p["passphrase"],
            "bip39_seed": seed.hex(),
            "wallet_identifier": identifier,
            "wallet_identifier_display": identifier[:8],
            "keys": [],
        }
        for account, account_type, scheme, index in PASSPHRASE_KEYS if p["passphrase"] else KEYS:
            path = ethereum_path(account, account_type, scheme, index)
            values = input_values(seed, path, scheme)
            entry["keys"].append({"path": path, "scheme": scheme,
                                  "input_values": {k: v.hex() for k, v in values.items()}})
        account, account_type, scheme, context, instance = STATEFUL
        path = stateful_path(account, account_type, scheme, context, instance)
        values = input_values(seed, path, scheme)
        entry["keys"].append({"path": [show(x) for x in path], "scheme": scheme,
                              "binary_labels": [i for i, label in enumerate(path) if isinstance(label, bytes)],
                              "input_values": {k: v.hex() for k, v in values.items()}})
        entry["account_secrets"] = [{
            "path": [FIRST_LABEL, int_label(COIN_TYPE_EVM), "0", "example.org/app", "secret"],
            "secret": account_secret(seed, 0, "example.org/app", "secret").hex()}]
        out.append(entry)
    return out


def check_vectors(file):
    want = json.load(open(file))
    ok = want == vectors()
    print("vectors match" if ok else "vectors DIFFER")
    return ok


def check_slip27(file):
    """SLIP-0027's vectors use the phrase "all" x12 with an empty passphrase."""
    seed = bip39_seed(" ".join(["all"] * 12))
    cases = json.load(open(file))
    bad = [c for c in cases
           if {k: v.hex() for k, v in input_values(seed, c["path"], c["scheme"]).items()} != c["input_values"]]
    print(f"SLIP-0027: {len(cases) - len(bad)} of {len(cases)} vectors match")
    return not bad


if __name__ == "__main__":
    if len(sys.argv) == 1:
        print(json.dumps(vectors(), indent=2))
    elif sys.argv[1] == "--slip27":
        sys.exit(0 if check_slip27(sys.argv[2]) else 1)
    else:
        sys.exit(0 if check_vectors(sys.argv[1]) else 1)
