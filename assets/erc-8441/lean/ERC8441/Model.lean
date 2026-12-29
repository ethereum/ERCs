import ERC8441.Params
import ERC8441.Secp256k1

/-!
# Model of ERC-8441 `schemeId` 3

The byte-level computations of one payment attempt, the scanner and the ERC-5564 methods, in the
order of the Specification and with its names. A failure (the ERC's "fail" and "error") is `none`.
Not modelled: the text form of a meta-address, the ERC-6538 registry and the choice between
schemes, drawing randomness and drawing again, and the deduplication of matches.

The hash functions and ML-KEM-1024 are parameters: every definition takes the `Hashes` and the
`Kem` it uses. `Concrete.lean` gives the three hash functions; ML-KEM-1024 is not implemented here.
No definition checks the lengths of what these parameters return.
-/

namespace ERC8441

/-- The three hash functions of Section 1. -/
structure Hashes where
  /-- `SHA256` (FIPS 180-4). -/
  SHA256 : Bytes → Bytes
  /-- `SHA3-256` (FIPS 202). -/
  SHA3_256 : Bytes → Bytes
  /-- `keccak256`: Ethereum's original Keccak-256. -/
  keccak256 : Bytes → Bytes

/-- ML-KEM-1024 as Section 1 uses it (FIPS 203). A conforming instance returns an `ek` of
`ekLength` bytes, a `ct` of `ctLength` and a shared secret of `kemSecretLength`; the type does not
require it. -/
structure Kem where
  /-- `ML-KEM.KeyGen_internal(d, z)`: `(ek, dk)`. -/
  KeyGen_internal : Bytes → Bytes → Bytes × Bytes
  /-- `ML-KEM.Encaps_internal(ek, m)`: `(ct, ss_pq)`. A sender draws `m` afresh. -/
  Encaps_internal : Bytes → Bytes → Bytes × Bytes
  /-- `ML-KEM.Decaps_internal(dk, ct)`: `ss_pq`. A total function. ML-KEM rejects implicitly a
  well-formed ciphertext that was not made for `dk`; the scanner and the methods pass a `ct` of
  `ctLength` bytes. -/
  Decaps_internal : Bytes → Bytes → Bytes

/-! ## 1. Common definitions -/

/-- "A valid scalar is an integer `k` with `0 < k < n`." -/
abbrev scalar_valid (k : Nat) : Prop := 0 < k ∧ k < n

/-- The domain separator of the offset. -/
def DS_offset : Bytes := ascii "pq-stealth/offset/v1"

/-- The domain separator of the view tag. -/
def DS_view_tag : Bytes := ascii "pq-stealth/view-tag/v1"

/-- The range check: `if 0 < u256be(base) < n: H(ss) = u256be(base); else: fail`. -/
def offset (base : Bytes) : Option Nat :=
  if scalar_valid (u256be base) then some (u256be base) else none

/-- `H(ss)`, with `base = SHA256("pq-stealth/offset/v1" || ss)`. -/
def H (hs : Hashes) (ss : Bytes) : Option Nat := offset (hs.SHA256 (DS_offset ++ ss))

/-- `view_tag(ss) = SHA256("pq-stealth/view-tag/v1" || ss)[0..1]`. -/
def view_tag (hs : Hashes) (ss : Bytes) : Bytes := slice (hs.SHA256 (DS_view_tag ++ ss)) 0 1

/-- `stealth_pk = spending_pk + H(ss)·G`. -/
def stealth_pk (spending_pk : Nat × Nat) (h : Nat) : Point := add (some spending_pk) (mul h G)

/-- `stealth_sk = (spending_sk + H(ss)) mod n`. -/
def stealth_sk (spending_sk h : Nat) : Nat := (spending_sk + h) % n

/-- `address(stealth_pk) = keccak256(uncompressed(stealth_pk)[1..65])[12..32]`. -/
def address (hs : Hashes) (P : Nat × Nat) : Bytes :=
  slice (hs.keccak256 (slice (uncompressed P) 1 65)) 12 32

/-- The address a payment secret gives for a spending key: `address(spending_pk + H(ss)·G)`.
It fails if `H(ss)` fails or the sum is the point at infinity. -/
def stealth_address (hs : Hashes) (spending_pk : Nat × Nat) (ss : Bytes) : Option Bytes :=
  match H hs ss with
  | none => none
  | some h => (stealth_pk spending_pk h).map (address hs)

/-! ### 1.1 The hybrid combiner -/

/-- `DS = "pq-stealth/hybrid-payment/v1"` (28 bytes). -/
def DS : Bytes := ascii "pq-stealth/hybrid-payment/v1"

/-- `hybrid_combine(DS, ss_ec, ss_pq, epk, ct, viewing_pk_ec, ek)
    = SHA3-256(DS || ss_ec || ss_pq || epk || ct || viewing_pk_ec || ek)`. -/
def hybrid_combine (hs : Hashes) (DS ss_ec ss_pq epk ct viewing_pk_ec ek : Bytes) : Bytes :=
  hs.SHA3_256 (DS ++ ss_ec ++ ss_pq ++ epk ++ ct ++ viewing_pk_ec ++ ek)

/-! ## 2. schemeId 3 -/

/-! ### 2.1 Keys and seeds -/

/-- The three outputs of key generation. -/
structure Keys where
  /-- `spending_pk || viewing_pk_ec || ek`, 1634 bytes. -/
  meta_address : Bytes
  /-- `spending_sk`, 32 bytes. -/
  master_key : Bytes
  /-- `viewing_ec || d || z`, 96 bytes. -/
  tracking_key : Bytes

/-- Key generation from `seed = spending_seed(32) || viewing_ec_seed(32) || d(32) || z(32)`.
It fails on any other length, when `spending_seed` equals `viewing_ec_seed`, `d` or `z`, and when
`spending_seed` or `viewing_ec_seed` is not a valid scalar. -/
def keygen (kem : Kem) (seed : Bytes) : Option Keys :=
  let spending_seed := slice seed 0 32
  let viewing_ec_seed := slice seed 32 64
  let d := slice seed 64 96
  let z := slice seed 96 128
  if seed.length = 128 ∧ spending_seed ≠ viewing_ec_seed ∧ spending_seed ≠ d ∧ spending_seed ≠ z ∧
      scalar_valid (u256be spending_seed) ∧ scalar_valid (u256be viewing_ec_seed) then
    match mul (u256be spending_seed) G, mul (u256be viewing_ec_seed) G with
    | some spending_pk, some viewing_pk_ec =>
      some {
        meta_address := compress spending_pk ++ compress viewing_pk_ec ++ (kem.KeyGen_internal d z).1
        master_key := spending_seed
        tracking_key := viewing_ec_seed ++ d ++ z }
    | _, _ => none
  else none

/-! ### 2.2 Meta-address encoding -/

/-- The three fields of a meta-address. -/
structure MetaAddress where
  /-- `spending_pk`, 33 bytes. -/
  spending_pk : Bytes
  /-- `viewing_pk_ec`, 33 bytes. -/
  viewing_pk_ec : Bytes
  /-- `ek`, 1568 bytes. -/
  ek : Bytes

/-- The decoder of `meta = spending_pk(33) || viewing_pk_ec(33) || ek(1568)`. It rejects any
length other than 1634 bytes and any field of 33 bytes that does not decode to a point. -/
def decode_meta («meta» : Bytes) : Option MetaAddress :=
  if «meta».length = metaAddressLength ∧ (decompress (slice «meta» 0 pointLength)).isSome ∧
      (decompress (slice «meta» pointLength (2 * pointLength))).isSome then
    some ⟨slice «meta» 0 pointLength, slice «meta» pointLength (2 * pointLength),
      slice «meta» (2 * pointLength) metaAddressLength⟩
  else none

/-- Whether every 12-bit coefficient of an encoded polynomial vector is below `q = 3329`. -/
def coefficients_ok : Bytes → Bool
  | b₀ :: b₁ :: b₂ :: rest =>
    decide (b₀.toNat + 256 * (b₁.toNat % 16) < q) &&
      decide (b₁.toNat / 16 + 16 * b₂.toNat < q) && coefficients_ok rest
  | _ => true

/-- FIPS 203's encapsulation input check (Section 7.2) at ML-KEM-1024: `ek` has 1568 bytes, and
its first 1536 bytes decode to coefficients below `q`. -/
def ek_check (ek : Bytes) : Bool :=
  decide (ek.length = ekLength) && coefficients_ok (slice ek 0 ekVectorLength)

/-! ### 3. Wire format -/

/-- The arguments of ERC-5564's `announce(schemeId, stealthAddress, ephemeralPubKey, metadata)`. -/
structure Announcement where
  /-- 3 for this scheme. -/
  schemeId : Nat
  /-- `address`, 20 bytes. -/
  stealthAddress : Bytes
  /-- `epk || ct`, exactly 1601 bytes. -/
  ephemeralPubKey : Bytes
  /-- `view_tag`, then optional token metadata: at least 1 byte. -/
  metadata : Bytes

/-! ### 2.4 Sender -/

/-- One attempt of the sender, for a drawn 32-byte `esk` and encapsulation randomness `m`. It
fails on a meta-address that does not decode, an `ek` that fails its check and an `esk` that is not
a valid scalar; when `H(ss)` fails, where the ERC's sender draws again; and when `stealth_pk` is
the point at infinity. -/
def sender (hs : Hashes) (kem : Kem) («meta» esk m : Bytes) : Option Announcement :=
  match decode_meta «meta» with
  | none => none
  | some ma =>
    if ek_check ma.ek = true ∧ esk.length = 32 ∧ scalar_valid (u256be esk) then
      match decompress ma.spending_pk, decompress ma.viewing_pk_ec, mul (u256be esk) G with
      | some spending_pk, some viewing_pk_ec, some E =>
        match ecdh_x (u256be esk) viewing_pk_ec with
        | none => none
        | some ss_ec =>
          let epk := compress E
          let c := kem.Encaps_internal ma.ek m
          let ss := hybrid_combine hs DS ss_ec c.2 epk c.1 ma.viewing_pk_ec ma.ek
          (stealth_address hs spending_pk ss).map fun addr => ⟨3, addr, epk ++ c.1, view_tag hs ss⟩
      | _, _, _ => none
    else none

/-! ### 2.5 Scanner -/

/-- The payment secret `ss` as the scanner derives it from `ephemeralPubKey`: `epk` and `ct` are
its bytes `0..33` and `33..1601`, and `viewing_pk_ec` and `ek` are the registered ones. It fails
if `epk` is not a valid compressed point. -/
def payment_secret (hs : Hashes) (kem : Kem) (viewing_ec : Nat)
    (dk viewing_pk_ec ek ephemeralPubKey : Bytes) : Option Bytes :=
  let epk := slice ephemeralPubKey 0 pointLength
  let ct := slice ephemeralPubKey pointLength ephemeralPubKeyLength
  match decompress epk with
  | none => none
  | some E =>
    match ecdh_x viewing_ec E with
    | none => none
    | some ss_ec =>
      some (hybrid_combine hs DS ss_ec (kem.Decaps_internal dk ct) epk ct viewing_pk_ec ek)

/-- What a scanner holds: the viewing scalar and the expanded `dk` of its tracking key, and the
registered meta-address with `spending_pk` decoded. -/
structure ScannerKeys where
  /-- `viewing_ec`, a valid scalar. -/
  viewing_ec : Nat
  /-- `dk`, expanded from `(d, z)`. -/
  dk : Bytes
  /-- The point `spending_pk`. -/
  spending_pk : Nat × Nat
  /-- `viewing_pk_ec` as registered, 33 bytes. -/
  viewing_pk_ec : Bytes
  /-- `ek` as registered, 1568 bytes. -/
  ek : Bytes

/-- The tracking key `viewing_ec || d || z`: 96 bytes with `viewing_ec` a valid scalar. -/
def decode_tracking (tracking_key : Bytes) : Option (Nat × Bytes × Bytes) :=
  if tracking_key.length = 96 ∧ scalar_valid (u256be (slice tracking_key 0 32)) then
    some (u256be (slice tracking_key 0 32), slice tracking_key 32 64, slice tracking_key 64 96)
  else none

/-- A scanner's keys from its tracking key and the registered meta-address. It recomputes
`viewing_ec·G` and `ek` from the tracking key and fails unless they are the registered values. -/
def bind_scanner (kem : Kem) (tracking_key «meta» : Bytes) : Option ScannerKeys :=
  match decode_tracking tracking_key, decode_meta «meta» with
  | some (viewing_ec, d, z), some ma =>
    match decompress ma.spending_pk, mul viewing_ec G with
    | some spending_pk, some V =>
      if compress V = ma.viewing_pk_ec ∧ (kem.KeyGen_internal d z).1 = ma.ek then
        some ⟨viewing_ec, (kem.KeyGen_internal d z).2, spending_pk, ma.viewing_pk_ec, ma.ek⟩
      else none
    | _, _ => none
  | _, _ => none

/-- Where a scanner stops on an announcement that is not a match (Section 2.7). -/
inductive Stage where
  /-- `ephemeralPubKey` is not 1601 bytes, `metadata` is empty, or `epk` is not a valid
  compressed point. -/
  | entry
  /-- View tag mismatch. -/
  | view_tag
  /-- `H(ss)` fails its range check. -/
  | offset
  /-- The announced `stealthAddress` differs from the derived address. -/
  | address
  deriving DecidableEq, Repr

/-- The outcome of scanning one announcement. -/
inductive ScanResult where
  /-- `schemeId` other than 3: not processed under this scheme's rules. -/
  | not_processed
  /-- A skip, and where. -/
  | skip (stage : Stage)
  /-- `match (stealthAddress, ss)`. -/
  | found (ss : Bytes)
  deriving DecidableEq, Repr

/-- The scanner of Section 2.5 with the skips of Section 2.7. It reads the `schemeId` before
anything else and reads only the first byte of `metadata`. -/
def scan (hs : Hashes) (kem : Kem) (k : ScannerKeys) (a : Announcement) : ScanResult :=
  if a.schemeId ≠ 3 then .not_processed
  else if a.ephemeralPubKey.length ≠ ephemeralPubKeyLength ∨ a.metadata = [] then .skip .entry
  else
    match payment_secret hs kem k.viewing_ec k.dk k.viewing_pk_ec k.ek a.ephemeralPubKey with
    | none => .skip .entry
    | some ss =>
      if view_tag hs ss ≠ slice a.metadata 0 1 then .skip .view_tag
      else
        match H hs ss with
        | none => .skip .offset
        | some h =>
          match stealth_pk k.spending_pk h with
          | none => .skip .address
          | some Q => if address hs Q = a.stealthAddress then .found ss else .skip .address

/-! ### 2.8 ERC-5564 methods -/

/-- `generateStealthAddress(stealthMetaAddress)`: `address`, `epk || ct` as `ephemeralPubKey`,
and `view_tag(ss)` as `viewTag`, for the randomness `esk` and `m`. -/
def generateStealthAddress (hs : Hashes) (kem : Kem) (stealthMetaAddress esk m : Bytes) :
    Option (Bytes × Bytes × Bytes) :=
  (sender hs kem stealthMetaAddress esk m).map fun a =>
    (a.stealthAddress, a.ephemeralPubKey, a.metadata)

/-- The payment secret as a method derives it, recomputing `viewing_pk_ec` and `ek` from the
tracking key. It fails on an `ephemeralPubKey` that is not 1601 bytes or whose `epk` is not a
valid compressed point. -/
def method_secret (hs : Hashes) (kem : Kem) (viewing_ec : Nat) (d z ephemeralPubKey : Bytes) :
    Option Bytes :=
  if ephemeralPubKey.length = ephemeralPubKeyLength then
    match mul viewing_ec G with
    | none => none
    | some V =>
      payment_secret hs kem viewing_ec (kem.KeyGen_internal d z).2 (compress V)
        (kem.KeyGen_internal d z).1 ephemeralPubKey
  else none

/-- `checkStealthAddress(stealthAddress, ephemeralPubKey, viewingKey, spendingPubKey)`. It fails
(`none`) when `viewingKey` is not 96 bytes or its `viewing_ec` is not a valid scalar, and when
`spendingPubKey` is not a valid compressed point. Otherwise it answers, and `false` for a
malformed `ephemeralPubKey`, an invalid offset or stealth public key, and an address mismatch. -/
def checkStealthAddress (hs : Hashes) (kem : Kem)
    (stealthAddress ephemeralPubKey viewingKey spendingPubKey : Bytes) : Option Bool :=
  match decode_tracking viewingKey, decompress spendingPubKey with
  | some (viewing_ec, d, z), some spending_pk =>
    match method_secret hs kem viewing_ec d z ephemeralPubKey with
    | none => some false
    | some ss => some (decide (stealth_address hs spending_pk ss = some stealthAddress))
  | _, _ => none

/-- `computeStealthKey(stealthAddress, ephemeralPubKey, viewingKey, spendingKey)`: the 32-byte
`stealth_sk` of Section 2.6. It fails on a malformed `viewingKey`, a `spendingKey` that is not a
32-byte valid scalar and a malformed `ephemeralPubKey`, when `H(ss)` fails, and when
`address(stealth_sk·G)` differs from `stealthAddress`. -/
def computeStealthKey (hs : Hashes) (kem : Kem)
    (stealthAddress ephemeralPubKey viewingKey spendingKey : Bytes) : Option Bytes :=
  match decode_tracking viewingKey with
  | none => none
  | some (viewing_ec, d, z) =>
    if spendingKey.length = 32 ∧ scalar_valid (u256be spendingKey) then
      match method_secret hs kem viewing_ec d z ephemeralPubKey with
      | none => none
      | some ss =>
        match H hs ss with
        | none => none
        | some h =>
          match mul (stealth_sk (u256be spendingKey) h) G with
          | none => none
          | some Q =>
            if address hs Q = stealthAddress then some (be 32 (stealth_sk (u256be spendingKey) h))
            else none
    else none

end ERC8441
