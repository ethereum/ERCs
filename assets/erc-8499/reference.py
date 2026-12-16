import hashlib
import hmac
import unicodedata

from mnemonic import Mnemonic  # the BIP-39 reference implementation

ENGLISH = Mnemonic("english")
ENGLISH_WORDS = frozenset(ENGLISH.wordlist)
SALT = b"HBKD/v1"
STATELESS, STATEFUL, APPLICATION, SUB_ROOT, FINGERPRINT = 1, 2, 3, 4, 5
CHAIN = "slip44:"
# the hash length n of each SLH-DSA parameter set, by its name in FIPS 205
SLH_DSA_N = {f"SLH-DSA-{h}-{bits}{v}": bits // 8 for h in ("SHA2", "SHAKE") for bits in (128, 192, 256) for v in "sf"}


def _require(ok: bool, what: str) -> None:
    if not ok:
        raise ValueError(what)


def hkdf_extract(salt: bytes, ikm: bytes) -> bytes:
    return hmac.new(salt, ikm, hashlib.sha512).digest()


def hkdf_expand(prk: bytes, info: bytes, length: int) -> bytes:
    out, block, counter = b"", b"", 1
    while len(out) < length:
        block = hmac.new(prk, block + info + bytes([counter]), hashlib.sha512).digest()
        out += block
        counter += 1
    return out[:length]


def bip39_seed(words: list, passphrase: str = "") -> bytes:
    # words: the mnemonic's words as they appear in the wordlist, here the English one
    _require(all(w in ENGLISH_WORDS for w in words), "mnemonic: a word outside the wordlist")
    sentence = " ".join(words)
    _require(ENGLISH.check(sentence), "mnemonic: a wrong number of words, or a failed checksum")
    m = unicodedata.normalize("NFKD", sentence).encode("utf-8")
    salt = unicodedata.normalize("NFKD", "mnemonic" + passphrase).encode("utf-8")
    return hashlib.pbkdf2_hmac("sha512", m, salt, 2048)


def root(ikm: bytes) -> bytes:
    # ikm: a BIP-39 seed, or at least 32 fresh random bytes
    _require(isinstance(ikm, bytes) and len(ikm) >= 32, "input key material: at least 32 bytes")
    return hkdf_extract(SALT, ikm)


def _info(purpose: int, account: int, length: int, name: bytes, tail: bytes = b"") -> bytes:
    _require(type(account) is int and 0 <= account < 2**32, "account: an integer from 0 to 2^32 - 1")
    _require(type(length) is int and 32 <= length <= 16320, "length: an integer from 32 to 16320")
    _require(1 <= len(name) <= 255, "key type or label: 1 to 255 bytes")
    return bytes([purpose]) + account.to_bytes(4, "big") + length.to_bytes(2, "big") + bytes([len(name)]) + name + tail


def _root(value: bytes) -> bytes:
    _require(isinstance(value, bytes) and len(value) == 64, "root or sub-root: 64 bytes")
    return value


def _bytes32(value: bytes, what: str) -> bytes:
    _require(isinstance(value, bytes) and len(value) == 32, what + ": 32 bytes")
    return value


def _key_type(key_type: str) -> bytes:
    _require(isinstance(key_type, str) and all("!" <= c <= "~" for c in key_type), "key type: bytes 0x21 to 0x7e")
    _require(key_type in SLH_DSA_N or key_type.find("/") > 0, "key type: a name of this ERC, or definer/name")
    return key_type.encode("ascii")


def _chain_label(label: str) -> bool:
    # slip44:<coin type>, the coin type in decimal without leading zeros and below 2^31
    number = label[len(CHAIN):]
    return label.startswith(CHAIN) and number.isdigit() and number == str(int(number)) and int(number) < 2**31


def sub_root(parent: bytes, label: str) -> bytes:
    # parent: a root or a sub-root; a chain label only where parent is a root
    _require(isinstance(label, str) and all("!" <= c <= "~" for c in label), "label: bytes 0x21 to 0x7e")
    _require(1 <= len(label) <= 255, "label: 1 to 255 bytes")
    _require(_chain_label(label) or label.find("/") > 0, "label: slip44:<coin type>, or definer/name")
    name = label.encode("ascii")
    return hkdf_expand(_root(parent), bytes([SUB_ROOT]) + (64).to_bytes(2, "big") + bytes([len(name)]) + name, 64)


def stateless_seed(sub_root: bytes, key_type: str, length: int, account: int = 0) -> bytes:
    # sub_root: never a root; length: the seed length that the key type defines
    _require(key_type not in SLH_DSA_N or length == 3 * SLH_DSA_N[key_type], "length: 3n for an SLH-DSA key type")
    return hkdf_expand(_root(sub_root), _info(STATELESS, account, length, _key_type(key_type)), length)


def stateful_seed(sub_root: bytes, key_type: str, length: int, context: bytes, instance: bytes, account: int = 0) -> bytes:
    # instance: 32 fresh random bytes, stored with the instance's state
    _require(key_type not in SLH_DSA_N, "key type: SLH-DSA key types are stateless")
    tail = _bytes32(context, "context") + _bytes32(instance, "instance")
    return hkdf_expand(_root(sub_root), _info(STATEFUL, account, length, _key_type(key_type), tail), length)


def app_secret(sub_root: bytes, label: str, length: int = 32, account: int = 0) -> bytes:
    _require(isinstance(label, str), "label: a string")
    return hkdf_expand(_root(sub_root), _info(APPLICATION, account, length, label.encode("utf-8")), length)


def slh_dsa_seeds(sub_root: bytes, key_type: str, account: int = 0) -> tuple:
    # (SK.seed, SK.prf, PK.seed), the inputs of slh_keygen_internal, FIPS 205's Algorithm 18
    _require(key_type in SLH_DSA_N, "key type: an SLH-DSA parameter set's name")
    n = SLH_DSA_N[key_type]
    seed = stateless_seed(sub_root, key_type, 3 * n, account)
    return seed[:n], seed[n:2 * n], seed[2 * n:]


def fingerprint(sub_root: bytes) -> str:
    return hkdf_expand(_root(sub_root), bytes([FINGERPRINT]) + (4).to_bytes(2, "big"), 4).hex()
