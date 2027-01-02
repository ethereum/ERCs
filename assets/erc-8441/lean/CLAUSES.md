# ERC-8441 beside the Lean

Each entry sets a clause of the ERC's Specification beside the Lean that models it.

- **Lean:** the definition. It is in [`Model.lean`](ERC8441/Model.lean) unless the entry names a file. A failure, which the ERC calls "fail" or "error", is `none`.
- **Proved:** the theorems about it, in [`Theorems.lean`](ERC8441/Proof/Theorems.lean).
- **Replayed:** the rows of the test vectors that `lake exe replay` runs on it.
- **Not covered:** what the clause says and this package does not model or prove.

## Contents

| Section of the ERC | Clauses |
|---|---|
| [1. Common definitions](#1-common-definitions) | [Byte strings and slices](#byte-strings-and-slices) · [Reading an integer](#reading-an-integer) · [Valid scalars](#valid-scalars) · [Point encodings](#point-encodings) · [ECDH](#ecdh) · [Hash functions](#hash-functions) · [Domain separators](#domain-separators) · [ML-KEM-1024](#ml-kem-1024) · [Offset and view tag](#offset-and-view-tag) · [No reduction of the offset](#no-reduction-of-the-offset) · [How often the offset fails](#how-often-the-offset-fails) · [Stealth keys and address](#stealth-keys-and-address) |
| [1.1 The hybrid combiner](#11-the-hybrid-combiner) | [The combiner](#the-combiner) · [Unambiguous encoding](#unambiguous-encoding) |
| [2.1 Keys and seeds](#21-keys-and-seeds) | [The seed and its checks](#the-seed-and-its-checks) · [The three outputs](#the-three-outputs) |
| [2.2 Meta-address encoding](#22-meta-address-encoding) | [Decoding a meta-address](#decoding-a-meta-address) · [The check of the encapsulation key](#the-check-of-the-encapsulation-key) |
| [2.3 Registration and scheme selection](#23-registration-and-scheme-selection) | [One scheme per announcement](#one-scheme-per-announcement) |
| [2.4 Sender](#24-sender) | [One payment](#one-payment) · [Drawing again](#drawing-again) |
| [2.5 Scanner](#25-scanner) | [Scanning one announcement](#scanning-one-announcement) · [Binding the keys to the registry](#binding-the-keys-to-the-registry) · [A secret is not a match](#a-secret-is-not-a-match) |
| [2.6 Recipient](#26-recipient) | [The one-time key](#the-one-time-key) · [Recovering the master key](#recovering-the-master-key) |
| [2.7 Errors and skips](#27-errors-and-skips) | [Another scheme](#another-scheme) · [Skips at the entry](#skips-at-the-entry) · [Later skips](#later-skips) · [Errors at key generation](#errors-at-key-generation) · [Errors on a meta-address](#errors-on-a-meta-address) · [Errors on the keys of the caller](#errors-on-the-keys-of-the-caller) |
| [2.8 ERC-5564 methods](#28-erc-5564-methods) | [generateStealthAddress](#generatestealthaddress) · [checkStealthAddress](#checkstealthaddress) · [computeStealthKey](#computestealthkey) · [The viewing key argument](#the-viewing-key-argument) |
| [3. Wire format](#3-wire-format) | [The announcement](#the-announcement) · [Reading the metadata](#reading-the-metadata) · [Malformed announcements](#malformed-announcements) |

## 1. Common definitions

[Section 1 of the ERC](https://eips.ethereum.org/EIPS/eip-8441#1-common-definitions) · [Contents](#contents)

### Byte strings and slices

> `a || b` is byte concatenation, and `x[i..j]` is bytes `i` (inclusive) to `j` (exclusive) of `x`.

- **ERC:** [Section 1. Common definitions](https://eips.ethereum.org/EIPS/eip-8441#1-common-definitions)
- **Lean:** `a ++ b` and `slice x i j` ([`Bytes.lean`](ERC8441/Bytes.lean)). A byte string is a list of bytes.

---

### Reading an integer

> `u256be(b)` reads 32 bytes as an unsigned integer, most significant byte first.

- **ERC:** [Section 1. Common definitions](https://eips.ethereum.org/EIPS/eip-8441#1-common-definitions)
- **Lean:** `u256be b`, for a string of any length, and `be 32 v`, which writes a number as 32 bytes ([`Bytes.lean`](ERC8441/Bytes.lean)).

---

### Valid scalars

> A valid scalar is an integer `k` with `0 < k < n`.

- **ERC:** [Section 1. Common definitions](https://eips.ethereum.org/EIPS/eip-8441#1-common-definitions)
- **Lean:** `scalar_valid k`. The order `n` is in [`Secp256k1.lean`](ERC8441/Secp256k1.lean).

---

### Point encodings

> Points use the compressed encoding of Standards for Efficient Cryptography 1 (SEC1): 33 bytes with tag `0x02` or `0x03`,
> whereas `uncompressed(P)` is the 65-byte SEC1 form `0x04 || x || y`.

- **ERC:** [Section 1. Common definitions](https://eips.ethereum.org/EIPS/eip-8441#1-common-definitions)
- **Lean:** `compress`, `decompress` and `uncompressed` ([`Secp256k1.lean`](ERC8441/Secp256k1.lean)).
- **Proved:** `decompress_sound`: an accepted input is the encoding of the point returned, and the point satisfies `y² = x³ + 7` with both coordinates below `p`.
- **Replayed:** V3-12, V3-13, V3-18.

---

### ECDH

> `ECDH(k, P).x` is the 32-byte big-endian x-coordinate of `k·P`.

- **ERC:** [Section 1. Common definitions](https://eips.ethereum.org/EIPS/eip-8441#1-common-definitions)
- **Lean:** `ecdh_x k P` ([`Secp256k1.lean`](ERC8441/Secp256k1.lean)).
- **Replayed:** V3-04, V3-06.

---

### Hash functions

> `SHA256` is SHA-256 as specified in Federal Information Processing Standard (FIPS) 180-4,
> and `SHA3-256` is SHA3-256 (FIPS 202)
> while `keccak256` is Ethereum's original Keccak-256.

- **ERC:** [Section 1. Common definitions](https://eips.ethereum.org/EIPS/eip-8441#1-common-definitions)
- **Lean:** The three fields of `Hashes`, a parameter of every definition that hashes. [`Concrete.lean`](ERC8441/Concrete.lean) gives the three functions, from copies of EthLib's files.
- **Proved:** `hashes_wellFormed`: each digest has 32 bytes.
- **Not covered:** That the code is the standards' functions.
- **Note:** [`Tests.lean`](ERC8441/Tests.lean) compares the three with known answers.

---

### Domain separators

> Domain separators are ASCII strings used as written, with no length prefix and no terminator.

- **ERC:** [Section 1. Common definitions](https://eips.ethereum.org/EIPS/eip-8441#1-common-definitions)
- **Lean:** `DS`, `DS_offset` and `DS_view_tag`, each `ascii` of the ERC's string.
- **Proved:** `offset_preimage_ne_view_tag_preimage`: the offset and the view tag never hash the same string.
- **Replayed:** V3-05 (`DS`), V1-01 (`DS_offset`), V1-07 (`DS_view_tag`).

---

### ML-KEM-1024

> Key generation starts from the 64-byte seed `(d, z)`: `(ek, dk) = ML-KEM.KeyGen_internal(d, z)` (FIPS 203 Algorithm 16).

> We use the deterministic `ML-KEM.Encaps_internal(ek, m)` (Algorithm 17) only in the test vectors (Test Cases).

> Decapsulation is FIPS 203 `ML-KEM.Decaps(dk, ct)`,
> or `ML-KEM.Decaps_internal` on a `dk` expanded from `(d, z)`.

- **ERC:** [Section 1. Common definitions](https://eips.ethereum.org/EIPS/eip-8441#1-common-definitions)
- **Lean:** The three fields of `Kem`, a parameter. [`Params.lean`](ERC8441/Params.lean) names the parameter set and its sizes. `Decaps_internal` is a total function: it returns a value on every input, well-formed or not.
- **Not covered:** ML-KEM-1024 itself: no file implements it.

---

### Offset and view tag

> ```
> base = SHA256("pq-stealth/offset/v1" || ss)
> if 0 < u256be(base) < n:  H(ss) = u256be(base)
> else:                     fail
>
> view_tag(ss) = SHA256("pq-stealth/view-tag/v1" || ss)[0..1]                   1 B
> ```

- **ERC:** [Section 1. Common definitions](https://eips.ethereum.org/EIPS/eip-8441#1-common-definitions)
- **Lean:** `offset base` is the range check, `H hs ss` applies it to the digest, and `view_tag hs ss` is the first byte of the other digest.
- **Proved:** `offset_eq_some_iff`: the check accepts exactly `0 < u256be(base) < n`.
- **Replayed:** V1-01 to V1-05, V1-07.

---

### No reduction of the offset

> An implementation MUST NOT reduce `base` mod `n` or derive another candidate.

- **ERC:** [Section 1. Common definitions](https://eips.ethereum.org/EIPS/eip-8441#1-common-definitions)
- **Lean:** `offset`.
- **Proved:** `offset_eq_some_iff`: an accepted offset is `u256be(base)` itself.

---

### How often the offset fails

> As `base` is out of range with probability below 2^-127,

- **ERC:** [Section 1. Common definitions](https://eips.ethereum.org/EIPS/eip-8441#1-common-definitions)
- **Proved:** `offset_reject_bound`: `(2²⁵⁶ − n + 1) · 2¹²⁷ < 2²⁵⁶`. The `2²⁵⁶ − n + 1` values of a 32-byte `base` that fail are `0` and those from `n` up, and the inequality bounds that number.
- **Not covered:** The distribution of a digest.

---

### Stealth keys and address

> ```
> stealth_pk          = spending_pk + H(ss)·G
> stealth_sk          = (spending_sk + H(ss)) mod n
> address(stealth_pk) = keccak256(uncompressed(stealth_pk)[1..65])[12..32]
> ```

- **ERC:** [Section 1. Common definitions](https://eips.ethereum.org/EIPS/eip-8441#1-common-definitions)
- **Lean:** `stealth_pk`, `stealth_sk` and `address`. `stealth_address` composes `H`, `stealth_pk` and `address`.
- **Replayed:** V3-13, V3-16.

## 1.1 The hybrid combiner

[Section 1.1 of the ERC](https://eips.ethereum.org/EIPS/eip-8441#11-the-hybrid-combiner) · [Contents](#contents)

### The combiner

> ```
> hybrid_combine(DS, ss_ec, ss_pq, epk, ct, viewing_pk_ec, ek)
>     = SHA3-256(DS || ss_ec || ss_pq || epk || ct || viewing_pk_ec || ek)               32 B
> ```

- **ERC:** [Section 1.1 The hybrid combiner](https://eips.ethereum.org/EIPS/eip-8441#11-the-hybrid-combiner)
- **Lean:** `hybrid_combine`.
- **Replayed:** V3-05, V3-06, V3-06a, V3-06b, V3-07.

---

### Unambiguous encoding

> Every field has a fixed length, so plain concatenation encodes the inputs unambiguously.

- **ERC:** [Section 1.1 The hybrid combiner](https://eips.ethereum.org/EIPS/eip-8441#11-the-hybrid-combiner)
- **Lean:** `CombinerInput.WellFormed` ([`Spec.lean`](ERC8441/Spec.lean)): 32, 32, 33, 1568, 33 and 1568 bytes.
- **Proved:** `hybrid_combine_reduction`: for inputs of these lengths, the same `ss` means the same six inputs, unless the two hashed strings differ and are a collision of SHA3-256. `sender_combiner_input` and `payment_secret_combiner_input`: the inputs that the sender and a bound scanner hash have these lengths, if ML-KEM-1024 returns a ciphertext of 1568 bytes and a secret of 32 bytes.

## 2.1 Keys and seeds

[Section 2.1 of the ERC](https://eips.ethereum.org/EIPS/eip-8441#21-keys-and-seeds) · [Contents](#contents)

### The seed and its checks

> ```
> seed     = spending_seed(32) || viewing_ec_seed(32) || kem_seed(64)
> kem_seed = d(32) || z(32)
> ```

> An implementation MUST reject a seed of any other length rather than pad or truncate it.

> It MUST be a valid scalar, and key generation MUST fail otherwise.

> Key generation MUST fail if `spending_seed` equals `viewing_ec_seed`, `d`, or `z`.

- **ERC:** [Section 2.1 Keys and seeds](https://eips.ethereum.org/EIPS/eip-8441#21-keys-and-seeds)
- **Lean:** `keygen`.
- **Proved:** `keygen_sound`: it returns keys only from a 128-byte seed whose two scalars are valid and whose `spending_seed` differs from the other three components.
- **Replayed:** V3-01, V3-02, V3-02a, V3-09, V3-10.
- **Not covered:** How the seed is drawn or derived.

---

### The three outputs

> ```
> | output | contents | size | disposition |
> |---|---|---|---|
> | meta-address | `spending_pk || viewing_pk_ec || ek` | 1634 B | published via ERC-6538 (Section 2.2) |
> | master key | `spending_sk` | 32 B | never leaves the owner |
> | tracking key | `viewing_ec || d || z` | 96 B | MAY be delegated to a scanning service |
> ```

- **ERC:** [Section 2.1 Keys and seeds](https://eips.ethereum.org/EIPS/eip-8441#21-keys-and-seeds)
- **Lean:** The three fields of `Keys`.
- **Proved:** `keygen_sound`: the master key is bytes 0 to 32 of the seed, and the tracking key is bytes 32 to 128.
- **Replayed:** V3-09.
- **Note:** The meta-address has 1634 bytes when `kem` returns an `ek` of 1568 bytes, which the model does not check.

## 2.2 Meta-address encoding

[Section 2.2 of the ERC](https://eips.ethereum.org/EIPS/eip-8441#22-meta-address-encoding) · [Contents](#contents)

### Decoding a meta-address

> ```
> meta = spending_pk(33) || viewing_pk_ec(33) || ek(1568)                       1634 B
> ```

> A decoder MUST reject any length other than 1634 bytes.

> the decoder MUST check that both 33-byte fields carry tag `0x02` or `0x03`
> and decode to points on secp256k1.
> It MUST NOT accept other SEC1 forms.

- **ERC:** [Section 2.2 Meta-address encoding](https://eips.ethereum.org/EIPS/eip-8441#22-meta-address-encoding)
- **Lean:** `decode_meta`.
- **Proved:** `decode_meta_eq_some_iff`: it accepts exactly the strings `spending_pk ++ viewing_pk_ec ++ ek` of 33, 33 and 1568 bytes whose first two fields `decompress` accepts.
- **Replayed:** V3-03, V3-11, V3-12.
- **Not covered:** The text form `st:eth:0x…`.

---

### The check of the encapsulation key

> `ek` MUST pass FIPS 203's encapsulation input check (§7.2) before its first use.

- **ERC:** [Section 2.2 Meta-address encoding](https://eips.ethereum.org/EIPS/eip-8441#22-meta-address-encoding)
- **Lean:** `ek_check`: 1568 bytes, and every 12-bit coefficient of the first 1536 bytes is below 3329. `sender` applies it before it encapsulates.
- **Replayed:** V3-19 runs `ek_check` on a valid and an invalid `ek`, and `sender` on both, with fixed stand-ins for the ciphertext and the shared secret.

## 2.3 Registration and scheme selection

[Section 2.3 of the ERC](https://eips.ethereum.org/EIPS/eip-8441#23-registration-and-scheme-selection) · [Contents](#contents)

### One scheme per announcement

> A scanner MUST process each announcement only under the rules of the `schemeId` it carries,

- **ERC:** [Section 2.3 Registration and scheme selection](https://eips.ethereum.org/EIPS/eip-8441#23-registration-and-scheme-selection)
- **Lean:** `scan` tests `schemeId` first.
- **Proved:** `scan_of_schemeId_ne`: with a `schemeId` other than 3 the result is `not_processed`, whatever the other fields.
- **Not covered:** The ERC-6538 registry and the choice between schemes.

## 2.4 Sender

[Section 2.4 of the ERC](https://eips.ethereum.org/EIPS/eip-8441#24-sender) · [Contents](#contents)

### One payment

> ```
> epk         = SEC1-compressed(esk·G)                                          33 B
> ss_ec       = ECDH(esk, viewing_pk_ec).x                                      32 B
> (ct, ss_pq) = ML-KEM-1024.Encaps(ek)                                 1568 B / 32 B
> ss          = hybrid_combine("pq-stealth/hybrid-payment/v1",
>                              ss_ec, ss_pq, epk, ct, viewing_pk_ec, ek)        32 B
> stealth_pk  = spending_pk + H(ss)·G                                    (Section 1)
> address     = keccak256(uncompressed(stealth_pk)[1..65])[12..32]              20 B
> ```

- **ERC:** [Section 2.4 Sender](https://eips.ethereum.org/EIPS/eip-8441#24-sender)
- **Lean:** `sender hs kem meta esk m`, for the 32 bytes `esk` and the encapsulation randomness `m` that the sender drew. It returns the arguments of `announce`. It fails on a meta-address that does not decode, an `ek` that fails `ek_check`, and an `esk` that is not a valid scalar.
- **Replayed:** V3-19, V3-20.
- **Not covered:** Where the randomness comes from, and that it is fresh.

---

### Drawing again

> If `H(ss)` below fails (Section 1), the sender discards both and draws again.

- **ERC:** [Section 2.4 Sender](https://eips.ethereum.org/EIPS/eip-8441#24-sender)
- **Lean:** `sender` fails, and the model has no loop.
- **Note:** `none` does not say which failure it is: a bad input fails again, while a failed `H(ss)` calls for a new `esk` and `m`. The model also fails when `stealth_pk` is the point at infinity, a case for which the ERC gives no rule.

## 2.5 Scanner

[Section 2.5 of the ERC](https://eips.ethereum.org/EIPS/eip-8441#25-scanner) · [Contents](#contents)

### Scanning one announcement

> ```
> epk   <- ephemeralPubKey[0..33]
> ct    <- ephemeralPubKey[33..1601]
> ss_ec <- ECDH(viewing_ec, epk).x
> ss_pq <- ML-KEM-1024.Decaps(dk, ct)                       dk expanded from (d, z)
> ss    <- hybrid_combine("pq-stealth/hybrid-payment/v1",
>                         ss_ec, ss_pq, epk, ct, viewing_pk_ec, ek)
> if view_tag(ss) != metadata[0]:                 skip
> stealth_pk <- spending_pk + H(ss)·G
> if address(stealth_pk) != stealthAddress:       skip
> match (stealthAddress, ss)
> ```

- **ERC:** [Section 2.5 Scanner](https://eips.ethereum.org/EIPS/eip-8441#25-scanner)
- **Lean:** `payment_secret` computes `ss`, and `scan` is the whole procedure.
- **Proved:** `scan_eq_found_iff`: the result is `found ss` exactly when the announcement has `schemeId` 3, a 1601-byte `ephemeralPubKey` and a non-empty `metadata`, `ss` is the payment secret, its view tag is `metadata[0]`, and its address is `stealthAddress`. `scan_sender`: the scanner finds the sender's announcement, under the hypotheses that the [README](README.md#what-is-proven) lists.
- **Replayed:** V3-14, V3-17, V3-20.
- **Not covered:** Deduplication of matches.

---

### Binding the keys to the registry

> Before scanning, a scanner SHOULD recompute `viewing_ec·G` and `ek` from the tracking key
> and compare them with the registered values.

- **ERC:** [Section 2.5 Scanner](https://eips.ethereum.org/EIPS/eip-8441#25-scanner)
- **Lean:** `bind_scanner` makes the scanner's keys from the tracking key and the meta-address. It fails unless the recomputed values are the registered ones.

---

### A secret is not a match

> so a scanner MUST NOT treat that output alone as a match.

- **ERC:** [Section 2.5 Scanner](https://eips.ethereum.org/EIPS/eip-8441#25-scanner)
- **Lean:** `scan`.
- **Proved:** `scan_eq_found_iff`: a match needs the address comparison.

## 2.6 Recipient

[Section 2.6 of the ERC](https://eips.ethereum.org/EIPS/eip-8441#26-recipient) · [Contents](#contents)

### The one-time key

> ```
> stealth_sk = (spending_sk + H(ss)) mod n
> ```

> Before using or returning the key, the recipient MUST check that
> `address(stealth_sk·G)` equals the announced `stealthAddress`.

- **ERC:** [Section 2.6 Recipient](https://eips.ethereum.org/EIPS/eip-8441#26-recipient)
- **Lean:** `computeStealthKey`.
- **Proved:** `computeStealthKey_sound`: a returned key is `(spending_sk + t) mod n` for some valid scalar `t`, and the address of its public key is `stealthAddress`.
- **Replayed:** V3-20 runs `computeStealthKey`, and V3-16 the arithmetic.
- **Not covered:** That `t` is `H(ss)` of this announcement is not in the theorem; the definition computes it so.

---

### Recovering the master key

> `spending_sk = (stealth_sk - H(ss)) mod n`.

- **ERC:** [Section 2.6 Recipient](https://eips.ethereum.org/EIPS/eip-8441#26-recipient)
- **Lean:** `stealth_sk`.
- **Proved:** `master_of_stealth_sk`: the ERC's equation.

## 2.7 Errors and skips

[Section 2.7 of the ERC](https://eips.ethereum.org/EIPS/eip-8441#27-errors-and-skips) · [Contents](#contents)

### Another scheme

> | condition | behaviour |
> |---|---|
> | `schemeId` other than 3 | not processed under this scheme's rules (Section 2.3) |

- **ERC:** [Section 2.7 Errors and skips](https://eips.ethereum.org/EIPS/eip-8441#27-errors-and-skips)
- **Lean:** `ScanResult.not_processed`.
- **Proved:** `scan_of_schemeId_ne`.

---

### Skips at the entry

> | condition | behaviour |
> |---|---|
> | `ephemeralPubKey` not 1601 bytes, or `metadata` empty | skip |
> | `epk` not a valid compressed point | skip |

- **ERC:** [Section 2.7 Errors and skips](https://eips.ethereum.org/EIPS/eip-8441#27-errors-and-skips)
- **Lean:** `skip entry`.
- **Proved:** `scan_eq_skip_entry_iff`: for `schemeId` 3, `scan` returns `skip entry` exactly in these cases, and when the ECDH gives the point at infinity.
- **Replayed:** V3-15, V3-18.

---

### Later skips

> | condition | behaviour |
> |---|---|
> | view tag mismatch | skip |
> | `H(ss)` fails its range check (Section 1) | skip |
> | announced `stealthAddress` differs from the derived address | skip |

- **ERC:** [Section 2.7 Errors and skips](https://eips.ethereum.org/EIPS/eip-8441#27-errors-and-skips)
- **Lean:** `skip view_tag`, `skip offset` and `skip address`.
- **Proved:** `scan_eq_found_iff` excludes a match in each case.
- **Replayed:** V3-14 a view tag mismatch, and V3-17 an address mismatch.
- **Not covered:** No row reaches `skip offset`; V1-03 and V1-04 run the range check itself.

---

### Errors at key generation

> | condition | behaviour |
> |---|---|
> | keygen seed not 128 bytes | error, at key generation |
> | `spending_seed` or `viewing_ec_seed` not a valid scalar | error, at key generation |
> | `spending_seed` equal to `viewing_ec_seed`, `d` or `z` | error, at key generation |

- **ERC:** [Section 2.7 Errors and skips](https://eips.ethereum.org/EIPS/eip-8441#27-errors-and-skips)
- **Lean:** `keygen`.
- **Proved:** `keygen_sound`.
- **Replayed:** V3-01, V3-02, V3-10.

---

### Errors on a meta-address

> | condition | behaviour |
> |---|---|
> | meta-address not 1634 bytes, or either point invalid | error, at decoding |
> | `ek` fails FIPS 203's encapsulation input check | error, at encapsulation |

- **ERC:** [Section 2.7 Errors and skips](https://eips.ethereum.org/EIPS/eip-8441#27-errors-and-skips)
- **Lean:** `decode_meta`, and `sender` with `ek_check`.
- **Proved:** `decode_meta_eq_some_iff`.
- **Replayed:** V3-03, V3-11, V3-12, V3-19.

---

### Errors on the keys of the caller

> | condition | behaviour |
> |---|---|
> | `viewingKey`, `spendingPubKey` or `spendingKey` malformed (Section 2.8) | error |

- **ERC:** [Section 2.7 Errors and skips](https://eips.ethereum.org/EIPS/eip-8441#27-errors-and-skips)
- **Lean:** The first tests of `checkStealthAddress` and `computeStealthKey`.
- **Proved:** `checkStealthAddress_isSome_iff`.

## 2.8 ERC-5564 methods

[Section 2.8 of the ERC](https://eips.ethereum.org/EIPS/eip-8441#28-erc-5564-methods) · [Contents](#contents)

### generateStealthAddress

> `generateStealthAddress(stealthMetaAddress)` implements Section 2.4 and returns `address`,
> `epk || ct` as `ephemeralPubKey`, and `view_tag(ss)` as `viewTag`.

- **ERC:** [Section 2.8 ERC-5564 methods](https://eips.ethereum.org/EIPS/eip-8441#28-erc-5564-methods)
- **Lean:** `generateStealthAddress`, which returns the three fields of `sender`'s announcement.
- **Replayed:** V3-20.

---

### checkStealthAddress

> `checkStealthAddress(stealthAddress, ephemeralPubKey, viewingKey, spendingPubKey)` derives the payment secret
> and compares the derived address with `stealthAddress` (Section 2.5).
> For well-formed caller keys, it returns `false` for malformed `ephemeralPubKey`,
> an invalid offset or stealth public key, or an address mismatch.

- **ERC:** [Section 2.8 ERC-5564 methods](https://eips.ethereum.org/EIPS/eip-8441#28-erc-5564-methods)
- **Lean:** `checkStealthAddress`, with `none` for a failure.
- **Proved:** `checkStealthAddress_isSome_iff`: it fails exactly when `viewingKey` is not 96 bytes, its `viewing_ec` is not a valid scalar, or `spendingPubKey` is not a valid compressed point. `checkStealthAddress_sender`: under the hypotheses that the [README](README.md#what-is-proven) lists, it answers `true` on the sender's announcement.
- **Replayed:** V3-20 runs `true` on the announcement and `false` on an altered address.
- **Not covered:** No theorem says when the answer is `false`; those cases hold by the definition.

---

### computeStealthKey

> `computeStealthKey(stealthAddress, ephemeralPubKey, viewingKey, spendingKey)` implements Section 2.6.

> `computeStealthKey` MUST fail rather than return a key
> when `ephemeralPubKey` is malformed
> or when `address(stealth_sk·G)` differs from `stealthAddress`.

- **ERC:** [Section 2.8 ERC-5564 methods](https://eips.ethereum.org/EIPS/eip-8441#28-erc-5564-methods)
- **Lean:** `computeStealthKey`.
- **Proved:** `computeStealthKey_sound`: a returned key has the announced address. `computeStealthKey_sender`: under the hypotheses that the [README](README.md#what-is-proven) lists, it returns a key on the sender's announcement.
- **Replayed:** V3-20 runs a key on the announcement and a failure on an altered address.
- **Not covered:** No theorem says that a malformed `ephemeralPubKey` makes it fail; that holds by the definition.

---

### The viewing key argument

> `viewingKey` is the 96-byte tracking key, from which `viewing_pk_ec` and `ek` are recomputed.

- **ERC:** [Section 2.8 ERC-5564 methods](https://eips.ethereum.org/EIPS/eip-8441#28-erc-5564-methods)
- **Lean:** `decode_tracking` and `method_secret`.

## 3. Wire format

[Section 3 of the ERC](https://eips.ethereum.org/EIPS/eip-8441#3-wire-format) · [Contents](#contents)

### The announcement

> ```
> | argument | value | length |
> |---|---|---|
> | `schemeId` | 3 | |
> | `stealthAddress` | `address` from Section 2.4 | 20 B |
> | `ephemeralPubKey` | `epk || ct` | exactly 1601 B |
> | `metadata` | `view_tag`, then optional ERC-5564 token metadata | at least 1 B |
> ```

- **ERC:** [Section 3. Wire format](https://eips.ethereum.org/EIPS/eip-8441#3-wire-format)
- **Lean:** The four fields of `Announcement`.
- **Replayed:** V3-08 joins `epk || ct` itself and checks the bytes, their number and the view tag. V3-20 checks the layout that `sender` builds.
- **Not covered:** The length of `stealthAddress`: a match needs it to equal the derived address, which has 20 bytes when `keccak256` returns 32.

---

### Reading the metadata

> A scanner MUST read only `metadata[0]`,
> and MUST NOT skip an announcement because `metadata` is longer than one byte.

- **ERC:** [Section 3. Wire format](https://eips.ethereum.org/EIPS/eip-8441#3-wire-format)
- **Lean:** `scan` reads `metadata[0]`.
- **Proved:** `scan_metadata`: `scan` gives the same result on `tag :: rest` and on `[tag]`.
- **Replayed:** V3-08a runs both values of `metadata`, which match the view tag, and a changed first byte, which does not.

---

### Malformed announcements

> A scanner MUST skip a `schemeId` 3 announcement whose `ephemeralPubKey` is not 1601 bytes
> or whose `metadata` is empty (Section 2.7).

- **ERC:** [Section 3. Wire format](https://eips.ethereum.org/EIPS/eip-8441#3-wire-format)
- **Lean:** `skip entry`.
- **Proved:** `scan_eq_skip_entry_iff`.
- **Replayed:** V3-15.
