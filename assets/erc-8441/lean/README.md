# ERC-8441 in Lean

A byte-level model, in Lean 4, of ERC-8441's `schemeId` 3: one payment attempt, its scanner and
its ERC-5564 methods, with nineteen theorems that Lean checks. The theorems are about encodings
and control flow. None of them is a security statement.

ERC-8441 chooses the parameter set ML-KEM-1024 of FIPS 203 for `schemeId` 3, and so does this model:
`ek` and `ct` have 1568 bytes each. [`ERC8441/Params.lean`](ERC8441/Params.lean) names the parameter
sets, the choice and every length that follows from it.

```lean
theorem hybrid_combine_reduction (h₁ : i₁.WellFormed) (h₂ : i₂.WellFormed) :
    i₁.ss hs = i₂.ss hs →
      i₁ = i₂ ∨ (i₁.preimage ≠ i₂.preimage ∧ hs.SHA3_256 i₁.preimage = hs.SHA3_256 i₂.preimage)
theorem scan_of_schemeId_ne : a.schemeId ≠ 3 → scan hs kem k a = .not_processed
theorem scan_sender : sender hs kem «meta» esk m = some a → … → ∃ ss, scan hs kem k a = .found ss
```

[`ERC8441/Model.lean`](ERC8441/Model.lean) models these computations, under the ERC's names where
it has them. It does not model the text form of a meta-address, the ERC-6538 registry and the
choice between schemes, drawing randomness and drawing again, or the deduplication of matches.
[`ERC8441/Proof/Theorems.lean`](ERC8441/Proof/Theorems.lean) has the theorems, each with a sentence
that says what it means.
[`CLAUSES.md`](CLAUSES.md) sets each clause of the ERC beside its Lean, with a table of contents, and
it is the page to read first.

## Why it is small

This package is not a short version of a security proof. It and the
[pq-sap repository](https://github.com/Skanislav/pq-sap) answer different questions, and neither
replaces the other.

| | This package | pq-sap |
|---|---|---|
| Question | Which bytes does the Specification accept, derive and match? | What do announcements tell an adversary, and under which assumptions? |
| Model | Functions on byte strings, with the hash functions and ML-KEM-1024 as parameters. No probability and no adversary | Games between a scheme and an adversary, with probabilities |
| Results | Encodings, the exact conditions of a match, and agreement of sender and recipient under listed hypotheses | Unlinkability, anonymity against active adversaries, false positives and completeness |
| Status | Every theorem is proved as stated | Conditional: most bounds leave ML-KEM-1024 terms open, and with the concrete hash functions they leave hash terms open too |
| To check it | Lean alone, in less than a minute | Lean with VCVio, Mathlib and EthLib; a first build can take hours |

It is small so that a reader of the ERC can check all of it. A successful build here says nothing
about the security of the scheme.

## Checking it

Install Lean with `elan`. The file `lean-toolchain` names the version, 4.36.0, and there are no
other dependencies. Then, in this directory:

```sh
lake build
lake exe replay
```

- `lake build` checks every proof and runs the known-answer tests of
  [`ERC8441/Tests.lean`](ERC8441/Tests.lean). It fails if one of the nineteen theorems, or a proof
  it rests on, has a hole or depends on an axiom other than the ones
  [`ERC8441/Proof/Theorems.lean`](ERC8441/Proof/Theorems.lean) lists for it, or if a test is false.
  It takes less than a minute.
- `lake exe replay` runs the model on every row of
  [`../vectors/section-1.json`](../vectors/section-1.json) and
  [`../vectors/section-2.json`](../vectors/section-2.json). It prints `PASS` or `FAIL` for each
  of the 30 rows and ends with `all rows pass`. A missing row is a failure.
  The theorems are about the model, and they still hold if the model has, say, a wrong domain
  separator. The replay is the check that the model computes what the ERC's vectors say.

`lakefile.toml`, `lean-toolchain` and `lake-manifest.json` are here so that these two commands
reproduce the check.

## What is proven

The theorems hold for any three hash functions `hs` and any three functions `kem` in the place of
ML-KEM-1024.

| Theorem | Section | What it says |
|---|---|---|
| `offset_eq_some_iff` | 1 | The range check accepts `base` exactly when `0 < u256be(base) < n`, and the offset is then `u256be(base)`, not a reduction of it |
| `offset_reject_bound` | 1 | `(2²⁵⁶ − n + 1) · 2¹²⁷ < 2²⁵⁶`: a bound on the number of 32-byte values of `base` that fail the check |
| `offset_preimage_ne_view_tag_preimage` | 1 | The offset and the view tag never hash the same string |
| `master_of_stealth_sk` | 1, 2.6 | `spending_sk = (stealth_sk − H(ss)) mod n` |
| `decompress_sound` | 1, 2.2 | An accepted compressed point is the encoding of the point returned, and the point satisfies `y² = x³ + 7` |
| `hybrid_combine_reduction` | 1.1 | For two inputs of the six lengths of Section 1.1, the same `ss` means the same six inputs, unless the two hashed strings are a collision of SHA3-256 |
| `keygen_sound` | 2.1 | Keys come only from a 128-byte seed with two valid scalars and a `spending_seed` that differs from `viewing_ec_seed`, `d` and `z`; the tracking key is bytes 32 to 128 of the seed |
| `decode_meta_eq_some_iff` | 2.2 | The decoder accepts exactly `spending_pk ‖ viewing_pk_ec ‖ ek` of 33, 33 and 1568 bytes whose two points `decompress` accepts |
| `scan_of_schemeId_ne` | 2.3, 2.7 | A `schemeId` other than 3 is not processed, whatever the other fields |
| `scan_metadata` | 3 | Bytes of `metadata` after the first do not change the outcome |
| `scan_eq_skip_entry_iff` | 2.7 | For `schemeId` 3, the scanner skips at the entry exactly when `ephemeralPubKey` has the wrong length, `metadata` is empty, or `payment_secret` derives nothing |
| `scan_eq_found_iff` | 2.5 | A match means exactly: `schemeId` 3, a 1601-byte `ephemeralPubKey`, a non-empty `metadata`, the payment secret, its view tag in `metadata[0]`, and its address equal to `stealthAddress` |
| `checkStealthAddress_isSome_iff` | 2.8 | The method fails exactly on a malformed caller key, and answers otherwise |
| `computeStealthKey_sound` | 2.6, 2.8 | A returned key is `(spending_sk + t) mod n` for some valid scalar `t`, and its address is `stealthAddress` |
| `sender_combiner_input` | 1.1, 2.4 | The six inputs that the sender hashes have the lengths of Section 1.1, if the ciphertext has 1568 bytes and the encapsulated secret 32 |
| `payment_secret_combiner_input` | 1.1, 2.5 | So have those that a bound scanner hashes, for any 1601-byte `ephemeralPubKey`, if the decapsulated secret has 32 bytes |
| `scan_sender` | 2.4, 2.5 | Conditional: the scanner finds the sender's announcement |
| `checkStealthAddress_sender` | 2.8 | Conditional: `checkStealthAddress` answers `true` on the sender's announcement |
| `computeStealthKey_sender` | 2.8 | Conditional: `computeStealthKey` returns a key on the sender's announcement |

The last three theorems are conditional. Each starts from a sender that succeeded on `«meta»`
(`hsend`, so `H(ss)` passed its range check and the stealth key is not the point at infinity) and
from a scanner bound to the same `«meta»` (`hbind`). Each then assumes four facts about that one
payment:

- `hct`: the ciphertext has 1568 bytes.
- `hdec`: decapsulation returns the shared secret that encapsulation produced.
- `hepk`: the scanner's decoder accepts the announced `epk`.
- `hecdh`: the two sides of the ECDH agree, that is, `viewing_ec·epk` and `esk·viewing_pk_ec` have
  the same x-coordinate.

`scan_sender` also assumes `hH`: each of the three hash functions returns 32 bytes
(`Hashes.WellFormed`), which `hashes_wellFormed` proves of the three in these files.

`computeStealthKey_sender` also assumes two things about `spendingKey`:

- `hsk`: it is 32 bytes and a valid scalar.
- `hkey`: `((spending_sk + t) mod n)·G = spending_pk + t·G` for **every** natural number `t`, not
  only for the offset of this payment. Here `spending_pk` is the point that the scanner holds, so
  at `t = 0` this says that `spendingKey` is its secret key.

No theorem here shows that `hct`, `hdec`, `hepk`, `hecdh` or `hkey` holds for an ML-KEM-1024
implementation or for secp256k1. The replay evaluates the conclusions on the five payments of row
V3-20, which does not establish the hypotheses.

### Lengths

The model checks the lengths of what it parses: the seed, the meta-address, the tracking key,
`esk`, `ephemeralPubKey` and `spendingKey`. It does not check what `hs` and `kem` return, or the
length of `m`. Its outputs have the ERC's wire lengths when each hash returns 32 bytes and `kem`
returns an `ek` and a `ct` of 1568 bytes and a secret of 32 bytes. With a `kem` that does not, key
generation and the sender can succeed with outputs of other lengths.

## What is not proven

- **Security.** No theorem here speaks of an adversary. Nothing shows that announcements are
  unlinkable, that the combiner gives a secure key-encapsulation mechanism, or that the view tag
  reveals nothing.
- **ML-KEM-1024.** It is the parameter `kem`, and no file implements it. The replay puts a lookup
  table in its place. The table holds encapsulation keys, ciphertexts and shared secrets that the
  vectors give: those of the row that runs in V3-09, V3-14, V3-17 and V3-20; those of another row
  in V3-15 and V3-18 (V3-09's recipient) and in V3-08a (V3-09's recipient and the inputs of
  V3-06); and fixed stand-ins in V3-19. In V3-01, V3-02, V3-02a and V3-10 the table is empty. It
  returns an empty string for an input that it does not hold. Where a row needs a decapsulation
  key, `d || z` or `ek` stands for it. In V3-20 the encapsulation and the decapsulation entries
  hold the same expected secret. So the replay does not test ML-KEM-1024, or the use of `m`.
- **The hash functions.** The theorems hold for any `hs`. [`Concrete.lean`](ERC8441/Concrete.lean)
  gives SHA-256, SHA3-256 and Keccak-256, and the tests compare them with known answers. The code of
  SHA-256 and of the Keccak sponge is copied from EthLib, and the copies name their source, commit and
  authors. Nothing here proves that they are the functions of FIPS 180-4 and FIPS 202.
- **The group law of secp256k1.** `add` and `mul` compute on coordinates, and nothing here proves
  that they form a group. Four facts are therefore not proven: the decoder accepts the encoding
  of every curve point, the ECDH is symmetric, scalar multiplication distributes over addition,
  and `n·G` is the point at infinity, which the tests evaluate. The conditional theorems take
  what they need of these facts as `hepk`, `hecdh` and `hkey`, which a separate development
  [proves](#the-curve-hypotheses).
- **That the Lean model says what the ERC says.** [`CLAUSES.md`](CLAUSES.md) sets the two side by
  side, and the replay runs the model on the 30 rows of the vectors.
- **Any implementation.** The theorems are about these Lean functions. They are not a
  conformance test of a wallet or a scanner.

Where the Lean and the ERC differ, the ERC governs.

## The curve hypotheses

pq-sap also takes this directory as a Lake package and proves `hepk`, `hecdh` and `hkey` in
[`ErcModelCurve.lean`](https://github.com/Skanislav/pq-sap/blob/main/lean/PqStealth/Erc8441/ErcModelCurve.lean)
and
[`ErcModelAgreement.lean`](https://github.com/Skanislav/pq-sap/blob/main/lean/PqStealth/Erc8441/ErcModelAgreement.lean).
It shows that `add` and `mul` are the group law of secp256k1 in Mathlib, and restates the last three
theorems without those hypotheses; for `computeStealthKey_sender`, `hkey` becomes the one fact that
`spendingKey` is the secret key of `spending_pk`. `hct` and `hdec` remain, since they are about
ML-KEM-1024. That proof needs Mathlib and EthLib, so it is not here, and nothing here depends on it.

## The files

| File | What it holds |
|---|---|
| [`Params`](ERC8441/Params.lean) | the ML-KEM parameter sets, the choice of ML-KEM-1024, and the byte lengths |
| [`Bytes`](ERC8441/Bytes.lean), [`Secp256k1`](ERC8441/Secp256k1.lean) | byte strings and `u256be`; the curve, its arithmetic and the compressed encoding |
| [`Model`](ERC8441/Model.lean) | the computations of the Specification that the model covers, over the parameters `Hashes` and `Kem` |
| [`Spec`](ERC8441/Spec.lean) | the fixed lengths as predicates: `Hashes.WellFormed` and `CombinerInput.WellFormed` |
| [`Proof/Theorems`](ERC8441/Proof/Theorems.lean) | the nineteen theorems, and the axioms of each |
| [`Proof/Bytes`](ERC8441/Proof/Bytes.lean), [`Proof/Basic`](ERC8441/Proof/Basic.lean), [`Proof/Model`](ERC8441/Proof/Model.lean), [`Proof/Agreement`](ERC8441/Proof/Agreement.lean) | the lemmas |
| [`EthLib/Sha256`](ERC8441/EthLib/Sha256.lean), [`EthLib/Keccak`](ERC8441/EthLib/Keccak.lean) | SHA-256 and the Keccak sponge, copied from [EthLib](https://github.com/ethereum/EthLib) (CC0) |
| [`Concrete`](ERC8441/Concrete.lean) | SHA-256, SHA3-256 and Keccak-256 on byte strings, and the `Hashes` they make |
| [`Hex`](ERC8441/Hex.lean), [`Tests`](ERC8441/Tests.lean) | hex digits; known answers for the hashes and the curve, and nine vector rows |
| [`Main.lean`](Main.lean) | the `replay` program |

What the nineteen theorems speak of is defined in `Params`, `Bytes`, `Secp256k1`, `Model` and `Spec`, and
`Proof/Theorems` states them. The other files are the hash functions, lemmas and proofs, which Lean
checks, and tests.
