import ERC8441.Proof.Agreement

/-!
# Theorems

`hs` is any three hash functions, and `kem` any three functions in the place of ML-KEM-1024.
A statement that needs more of them says so in a hypothesis.

The longer proofs are lemmas in the other files of this directory.
-/

namespace ERC8441

variable {hs : Hashes} {kem : Kem}

/-! ## 1. Common definitions -/

/-- The range check accepts `base` exactly when `0 < u256be(base) < n`, and the offset is then
`u256be(base)` itself, not a reduction of it. -/
theorem offset_eq_some_iff (base : Bytes) (t : Nat) :
    offset base = some t ↔ t = u256be base ∧ 0 < t ∧ t < n :=
  offset_eq_some_iff' base t

/-- Of the `2²⁵⁶` values of a 32-byte `base`, the `2²⁵⁶ − n + 1` that fail the range check are
fewer than `2²⁵⁶ / 2¹²⁷`. -/
theorem offset_reject_bound : (2 ^ 256 - n + 1) * 2 ^ 127 < 2 ^ 256 := by decide

/-- The offset and the view tag never hash the same string. -/
theorem offset_preimage_ne_view_tag_preimage (ss ss' : Bytes) :
    DS_offset ++ ss ≠ DS_view_tag ++ ss' :=
  DS_offset_append_ne ss ss'

/-- A one-time key and its offset give the master spending key:
`spending_sk = (stealth_sk - H(ss)) mod n`. -/
theorem master_of_stealth_sk {spending_sk h : Nat} (hsk : spending_sk < n) (hh : h < n) :
    (stealth_sk spending_sk h + n - h) % n = spending_sk :=
  master_of_stealth_sk' hsk hh

/-- What the decoder accepts is the compressed encoding of the point it returns, and the point is
on the curve. So an accepted input has 33 bytes and tag `0x02` or `0x03`. -/
theorem decompress_sound {b : Bytes} {P : Nat × Nat} (h : decompress b = some P) :
    compress P = b ∧ P.1 < p ∧ P.2 < p ∧ P.2 * P.2 % p = (P.1 * P.1 * P.1 + 7) % p :=
  decompress_sound' h

/-! ### 1.1 The hybrid combiner -/

/-- The same `ss` means the same six inputs, unless the two hashed strings are a collision of
SHA3-256: with every field of fixed length, concatenation encodes the inputs unambiguously. -/
theorem hybrid_combine_reduction {i₁ i₂ : CombinerInput} (h₁ : i₁.WellFormed)
    (h₂ : i₂.WellFormed) (h : i₁.ss hs = i₂.ss hs) :
    i₁ = i₂ ∨ (i₁.preimage ≠ i₂.preimage ∧ hs.SHA3_256 i₁.preimage = hs.SHA3_256 i₂.preimage) := by
  by_cases hp : i₁.preimage = i₂.preimage
  · exact Or.inl (CombinerInput.preimage_injective h₁ h₂ hp)
  · exact Or.inr ⟨hp, h⟩

/-! ## 2. schemeId 3 -/

/-- Key generation returns keys only from a 128-byte seed whose `spending_seed` and
`viewing_ec_seed` are valid scalars and whose `spending_seed` differs from `viewing_ec_seed`, `d`
and `z`. The master key is bytes `0..32` of the seed and the tracking key is bytes `32..128`. -/
theorem keygen_sound {seed : Bytes} {k : Keys} (h : keygen kem seed = some k) :
    seed.length = 128 ∧ k.master_key = slice seed 0 32 ∧ k.tracking_key = slice seed 32 128 ∧
      scalar_valid (u256be (slice seed 0 32)) ∧ scalar_valid (u256be (slice seed 32 64)) ∧
      slice seed 0 32 ≠ slice seed 32 64 ∧ slice seed 0 32 ≠ slice seed 64 96 ∧
      slice seed 0 32 ≠ slice seed 96 128 :=
  keygen_sound' h

/-- The meta-address decoder accepts exactly the strings `spending_pk || viewing_pk_ec || ek` of
33, 33 and 1568 bytes whose first two fields decode to points. -/
theorem decode_meta_eq_some_iff («meta» : Bytes) (ma : MetaAddress) :
    decode_meta «meta» = some ma ↔
      «meta» = ma.spending_pk ++ ma.viewing_pk_ec ++ ma.ek ∧ ma.spending_pk.length = pointLength ∧
        ma.viewing_pk_ec.length = pointLength ∧ ma.ek.length = ekLength ∧
        (decompress ma.spending_pk).isSome ∧ (decompress ma.viewing_pk_ec).isSome :=
  decode_meta_eq_some_iff' «meta» ma

/-- An announcement with a `schemeId` other than 3 is not processed, whatever its other fields. -/
theorem scan_of_schemeId_ne {k : ScannerKeys} {a : Announcement} (h : a.schemeId ≠ 3) :
    scan hs kem k a = .not_processed :=
  scan_of_schemeId_ne' h

/-- Bytes of `metadata` after the view tag do not change the outcome. -/
theorem scan_metadata (k : ScannerKeys) (a : Announcement) (tag : UInt8) (rest : Bytes) :
    scan hs kem k { a with metadata := tag :: rest } =
      scan hs kem k { a with metadata := [tag] } :=
  scan_metadata' k a tag rest

/-- For `schemeId` 3, the scanner skips at the entry exactly when `ephemeralPubKey` is not 1601
bytes, `metadata` is empty, or `payment_secret` fails: `epk` is not a valid compressed point, or
the ECDH gives the point at infinity. -/
theorem scan_eq_skip_entry_iff (k : ScannerKeys) (a : Announcement) (h3 : a.schemeId = 3) :
    scan hs kem k a = .skip .entry ↔
      a.ephemeralPubKey.length ≠ ephemeralPubKeyLength ∨ a.metadata = [] ∨
        payment_secret hs kem k.viewing_ec k.dk k.viewing_pk_ec k.ek a.ephemeralPubKey = none :=
  scan_eq_skip_entry_iff' k a h3

/-- The scanner reports a match with `ss` exactly when the announcement has `schemeId` 3, a
1601-byte `ephemeralPubKey` and a non-empty `metadata`, `ss` is the payment secret, the view tag of
`ss` is `metadata[0]`, and the address derived from `ss` is the announced `stealthAddress`. -/
theorem scan_eq_found_iff (k : ScannerKeys) (a : Announcement) (ss : Bytes) :
    scan hs kem k a = .found ss ↔
      a.schemeId = 3 ∧ a.ephemeralPubKey.length = ephemeralPubKeyLength ∧ a.metadata ≠ [] ∧
        payment_secret hs kem k.viewing_ec k.dk k.viewing_pk_ec k.ek a.ephemeralPubKey = some ss ∧
        view_tag hs ss = slice a.metadata 0 1 ∧
        stealth_address hs k.spending_pk ss = some a.stealthAddress :=
  scan_eq_found_iff' k a ss

/-- `checkStealthAddress` fails exactly when one of the caller's own keys is malformed:
`viewingKey` is not 96 bytes, its `viewing_ec` is not a valid scalar, or `spendingPubKey` is not a
valid compressed point. Otherwise it answers `true` or `false`, whatever the announcement. -/
theorem checkStealthAddress_isSome_iff (stealthAddress ephemeralPubKey viewingKey
    spendingPubKey : Bytes) :
    (checkStealthAddress hs kem stealthAddress ephemeralPubKey viewingKey spendingPubKey).isSome ↔
      (viewingKey.length = 96 ∧ scalar_valid (u256be (slice viewingKey 0 32))) ∧
        (decompress spendingPubKey).isSome :=
  checkStealthAddress_isSome_iff' stealthAddress ephemeralPubKey viewingKey spendingPubKey

/-- A key that `computeStealthKey` returns is `(spending_sk + t) mod n` for a valid scalar `t`,
and the address of its public key is `stealthAddress`. -/
theorem computeStealthKey_sound {stealthAddress ephemeralPubKey viewingKey spendingKey
    key : Bytes}
    (h : computeStealthKey hs kem stealthAddress ephemeralPubKey viewingKey spendingKey =
      some key) :
    ∃ t Q, 0 < t ∧ t < n ∧ key = be 32 (stealth_sk (u256be spendingKey) t) ∧
      mul (u256be key) G = some Q ∧ address hs Q = stealthAddress :=
  computeStealthKey_sound' h

/-! ## The combiner's inputs in a payment

`hybrid_combine_reduction` is about inputs of the six fixed lengths. The two statements below say
that the inputs of a payment have them, when ML-KEM-1024 returns a ciphertext of 1568 bytes and a
secret of 32 bytes.
-/

/-- The sender hashes an input of the fixed lengths: the announced `epk || ct`, and the
`viewing_pk_ec` and `ek` of the meta-address. -/
theorem sender_combiner_input {«meta» esk m : Bytes} {a : Announcement} {ma : MetaAddress}
    (hsend : sender hs kem «meta» esk m = some a) (hma : decode_meta «meta» = some ma)
    (hct : (kem.Encaps_internal ma.ek m).1.length = ctLength)
    (hss : (kem.Encaps_internal ma.ek m).2.length = kemSecretLength) :
    ∃ i : CombinerInput, i.WellFormed ∧ i.viewing_pk_ec = ma.viewing_pk_ec ∧ i.ek = ma.ek ∧
      a.ephemeralPubKey = i.epk ++ i.ct ∧ a.metadata = view_tag hs (i.ss hs) :=
  sender_combiner_input' hsend hma hct hss

/-- A bound scanner hashes an input of the fixed lengths for every `ephemeralPubKey` of 1601 bytes
that gives a payment secret, whoever made it. -/
theorem payment_secret_combiner_input {«meta» tracking_key ephemeralPubKey ss : Bytes}
    {k : ScannerKeys} (hbind : bind_scanner kem tracking_key «meta» = some k)
    (hlen : ephemeralPubKey.length = ephemeralPubKeyLength)
    (hss : (kem.Decaps_internal k.dk
      (slice ephemeralPubKey pointLength ephemeralPubKeyLength)).length = kemSecretLength)
    (h : payment_secret hs kem k.viewing_ec k.dk k.viewing_pk_ec k.ek ephemeralPubKey = some ss) :
    ∃ i : CombinerInput, i.WellFormed ∧ i.viewing_pk_ec = k.viewing_pk_ec ∧ i.ek = k.ek ∧
      ephemeralPubKey = i.epk ++ i.ct ∧ ss = i.ss hs :=
  payment_secret_combiner_input' hbind hlen hss h

/-! ## The sender's announcement

The three statements below are about an announcement `a` that the sender made to `«meta»`
(`hsend`), and a scanner `k` bound to the same `«meta»` (`hbind`). All three assume of the
primitives, for this one payment:

* `hct`: the ciphertext has 1568 bytes;
* `hdec`: decapsulation returns the shared secret that encapsulation produced;
* `hepk`: the scanner's decoder accepts the announced `epk`;
* `hecdh`: the two sides of the ECDH agree, `viewing_ec·epk` and `esk·viewing_pk_ec` having the
  same x-coordinate.

`scan_sender` also assumes `hH`, that each hash function returns 32 bytes.
`computeStealthKey_sender` also assumes `hsk` and `hkey`, about `spendingKey`.
-/

/-- The scanner finds the sender's announcement. -/
theorem scan_sender {«meta» esk m tracking_key : Bytes} {a : Announcement} {k : ScannerKeys}
    (hH : hs.WellFormed)
    (hsend : sender hs kem «meta» esk m = some a)
    (hbind : bind_scanner kem tracking_key «meta» = some k)
    (hct : (kem.Encaps_internal k.ek m).1.length = ctLength)
    (hdec : kem.Decaps_internal k.dk (kem.Encaps_internal k.ek m).1 =
      (kem.Encaps_internal k.ek m).2)
    (hepk : (decompress (slice a.ephemeralPubKey 0 pointLength)).isSome)
    (hecdh : ∀ E V, decompress (slice a.ephemeralPubKey 0 pointLength) = some E →
      decompress k.viewing_pk_ec = some V → ecdh_x k.viewing_ec E = ecdh_x (u256be esk) V) :
    ∃ ss, scan hs kem k a = .found ss :=
  scan_sender' hH hsend hbind hct hdec hepk hecdh

/-- `checkStealthAddress` answers `true` on the sender's announcement, for the tracking key and
the `spending_pk` of the meta-address. -/
theorem checkStealthAddress_sender {«meta» esk m tracking_key : Bytes} {a : Announcement}
    {k : ScannerKeys}
    (hsend : sender hs kem «meta» esk m = some a)
    (hbind : bind_scanner kem tracking_key «meta» = some k)
    (hct : (kem.Encaps_internal k.ek m).1.length = ctLength)
    (hdec : kem.Decaps_internal k.dk (kem.Encaps_internal k.ek m).1 =
      (kem.Encaps_internal k.ek m).2)
    (hepk : (decompress (slice a.ephemeralPubKey 0 pointLength)).isSome)
    (hecdh : ∀ E V, decompress (slice a.ephemeralPubKey 0 pointLength) = some E →
      decompress k.viewing_pk_ec = some V → ecdh_x k.viewing_ec E = ecdh_x (u256be esk) V) :
    checkStealthAddress hs kem a.stealthAddress a.ephemeralPubKey tracking_key
      (slice «meta» 0 pointLength) = some true :=
  checkStealthAddress_sender' hsend hbind hct hdec hepk hecdh

/-- `computeStealthKey` returns a key on the sender's announcement, for a 32-byte valid
`spendingKey` (`hsk`) whose one-time keys are the secret keys of the stealth public keys, for every
offset `t` (`hkey`). -/
theorem computeStealthKey_sender {«meta» esk m tracking_key spendingKey : Bytes}
    {a : Announcement} {k : ScannerKeys}
    (hsend : sender hs kem «meta» esk m = some a)
    (hbind : bind_scanner kem tracking_key «meta» = some k)
    (hct : (kem.Encaps_internal k.ek m).1.length = ctLength)
    (hdec : kem.Decaps_internal k.dk (kem.Encaps_internal k.ek m).1 =
      (kem.Encaps_internal k.ek m).2)
    (hepk : (decompress (slice a.ephemeralPubKey 0 pointLength)).isSome)
    (hecdh : ∀ E V, decompress (slice a.ephemeralPubKey 0 pointLength) = some E →
      decompress k.viewing_pk_ec = some V → ecdh_x k.viewing_ec E = ecdh_x (u256be esk) V)
    (hsk : spendingKey.length = 32 ∧ scalar_valid (u256be spendingKey))
    (hkey : ∀ t, mul (stealth_sk (u256be spendingKey) t) G = stealth_pk k.spending_pk t) :
    ∃ key, computeStealthKey hs kem a.stealthAddress a.ephemeralPubKey tracking_key spendingKey =
      some key :=
  computeStealthKey_sender' hsend hbind hct hdec hepk hecdh hsk hkey

/-! ## Axioms

Each check fails the build if the theorem comes to depend on another axiom. A proof with a hole
would list `sorryAx`.
-/

/-- info: 'ERC8441.offset_eq_some_iff' does not depend on any axioms -/
#guard_msgs (whitespace := lax) in #print axioms offset_eq_some_iff

/-- info: 'ERC8441.offset_reject_bound' does not depend on any axioms -/
#guard_msgs (whitespace := lax) in #print axioms offset_reject_bound

/-- info: 'ERC8441.offset_preimage_ne_view_tag_preimage' depends on axioms: [propext,
Classical.choice, Quot.sound] -/
#guard_msgs (whitespace := lax) in #print axioms offset_preimage_ne_view_tag_preimage

/-- info: 'ERC8441.master_of_stealth_sk' depends on axioms: [propext, Quot.sound] -/
#guard_msgs (whitespace := lax) in #print axioms master_of_stealth_sk

/-- info: 'ERC8441.decompress_sound' depends on axioms: [propext, Quot.sound] -/
#guard_msgs (whitespace := lax) in #print axioms decompress_sound

/-- info: 'ERC8441.hybrid_combine_reduction' depends on axioms: [propext, Classical.choice,
Quot.sound] -/
#guard_msgs (whitespace := lax) in #print axioms hybrid_combine_reduction

/-- info: 'ERC8441.keygen_sound' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs (whitespace := lax) in #print axioms keygen_sound

/-- info: 'ERC8441.decode_meta_eq_some_iff' depends on axioms: [propext, Classical.choice,
Quot.sound] -/
#guard_msgs (whitespace := lax) in #print axioms decode_meta_eq_some_iff

/-- info: 'ERC8441.scan_of_schemeId_ne' depends on axioms: [propext, Classical.choice,
Quot.sound] -/
#guard_msgs (whitespace := lax) in #print axioms scan_of_schemeId_ne

/-- info: 'ERC8441.scan_metadata' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs (whitespace := lax) in #print axioms scan_metadata

/-- info: 'ERC8441.scan_eq_skip_entry_iff' depends on axioms: [propext, Classical.choice,
Quot.sound] -/
#guard_msgs (whitespace := lax) in #print axioms scan_eq_skip_entry_iff

/-- info: 'ERC8441.scan_eq_found_iff' depends on axioms: [propext, Classical.choice,
Quot.sound] -/
#guard_msgs (whitespace := lax) in #print axioms scan_eq_found_iff

/-- info: 'ERC8441.checkStealthAddress_isSome_iff' depends on axioms: [propext,
Classical.choice, Quot.sound] -/
#guard_msgs (whitespace := lax) in #print axioms checkStealthAddress_isSome_iff

/-- info: 'ERC8441.computeStealthKey_sound' depends on axioms: [propext, Classical.choice,
Quot.sound] -/
#guard_msgs (whitespace := lax) in #print axioms computeStealthKey_sound

/-- info: 'ERC8441.sender_combiner_input' depends on axioms: [propext, Classical.choice,
Quot.sound] -/
#guard_msgs (whitespace := lax) in #print axioms sender_combiner_input

/-- info: 'ERC8441.payment_secret_combiner_input' depends on axioms: [propext, Classical.choice,
Quot.sound] -/
#guard_msgs (whitespace := lax) in #print axioms payment_secret_combiner_input

/-- info: 'ERC8441.scan_sender' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs (whitespace := lax) in #print axioms scan_sender

/-- info: 'ERC8441.checkStealthAddress_sender' depends on axioms: [propext, Classical.choice,
Quot.sound] -/
#guard_msgs (whitespace := lax) in #print axioms checkStealthAddress_sender

/-- info: 'ERC8441.computeStealthKey_sender' depends on axioms: [propext, Classical.choice,
Quot.sound] -/
#guard_msgs (whitespace := lax) in #print axioms computeStealthKey_sender

end ERC8441
