import Lean.Data.Json
import ERC8441.Concrete
import ERC8441.Hex

/-!
# Replay of the ERC's test vectors

`lake exe replay` runs the model on every row of `../vectors/section-1.json` and
`../vectors/section-2.json`, prints `PASS` or `FAIL` for each, and exits with status 1 if a row
fails or is missing.

ML-KEM-1024 is not implemented here. `Table.kem` stands in its place with encapsulation keys,
ciphertexts and shared secrets that the vectors give, from the row that runs or from another row,
and with fixed stand-ins in V3-19. It returns an empty string for an input it does not hold.
-/

open Lean ERC8441

/-- A computation on a vector row: an error is a row of unexpected shape. -/
abbrev Row := Except String

/-- The value at a path of object keys. -/
def at' (j : Json) (path : List String) : Row Json := path.foldlM (fun j k => j.getObjVal? k) j

/-- The string at a path. -/
def str (j : Json) (path : List String) : Row String := do (← at' j path).getStr?

/-- The bytes that the hex string at a path spells. -/
def bytes (j : Json) (path : List String) : Row Bytes := do
  match unhex? (← str j path) with
  | some b => pure b
  | none => throw s!"{path}: not hex"

/-- The entries of the object at a path, in key order, as bytes. -/
def entries (j : Json) (path : List String) : Row (List (String × Bytes)) := do
  let o ← (← at' j path).getObj?
  o.toList.mapM fun (k, _) => do pure (k, ← bytes j (path ++ [k]))

/-- ML-KEM-1024 values read from the vectors. -/
structure Table where
  /-- `d || z` and its `ek`. -/
  keygen : List (Bytes × Bytes) := []
  /-- `(ek, m)` and its `(ct, ss_pq)`. -/
  encaps : List ((Bytes × Bytes) × (Bytes × Bytes)) := []
  /-- `(dk, ct)` and its `ss_pq`. -/
  decaps : List ((Bytes × Bytes) × Bytes) := []

/-- The table as a `Kem`. The seed `d || z` stands for the decapsulation key it expands to. -/
def Table.kem (t : Table) : Kem where
  KeyGen_internal d z := ((t.keygen.lookup (d ++ z)).getD [], d ++ z)
  Encaps_internal ek m := (t.encaps.lookup (ek, m)).getD ([], [])
  Decaps_internal dk ct := (t.decaps.lookup (dk, ct)).getD []

/-- `ek` in a meta-address. -/
def ekOf («meta» : Bytes) : Bytes := slice «meta» (2 * pointLength) metaAddressLength

/-- `epk` in an `ephemeralPubKey`. -/
def epkOf (ephemeralPubKey : Bytes) : Bytes := slice ephemeralPubKey 0 pointLength

/-- `ct` in an `ephemeralPubKey`. -/
def ctOf (ephemeralPubKey : Bytes) : Bytes :=
  slice ephemeralPubKey pointLength ephemeralPubKeyLength

/-- The point that 33 bytes encode, or an error. -/
def point (b : Bytes) : Row (Nat × Nat) :=
  match decompress b with
  | some P => pure P
  | none => throw "not a compressed point"

/-! ## Section 1 -/

def section1 (row : String) (v : Json) : Row Bool := do
  match row with
  | "V1-01" =>
    let ss ← bytes v ["given", "ss"]
    let base ← bytes v ["expect", "base"]
    pure (hashes.SHA256 (DS_offset ++ ss) = base ∧
      (H hashes ss).map (be 32) = some (← bytes v ["expect", "offset"]))
  | "V1-02" =>
    pure ((offset (← bytes v ["given", "base"])).map (be 32) =
      some (← bytes v ["expect", "offset_big_endian"]))
  | "V1-03" | "V1-04" => pure (offset (← bytes v ["given", "base"]) = none)
  | "V1-05" =>
    pure ((offset (← bytes v ["given", "base"])).map (be 32) = some (← bytes v ["expect", "offset"]))
  | "V1-07" =>
    let tag ← bytes v ["expect", "view_tag"]
    pure (view_tag hashes (← bytes v ["given", "ss"]) = tag ∧ tag.length = 1)
  | _ => throw "no check for this row"

/-! ## Section 2 -/

/-- The six parts of V3-06, in the combiner's order. -/
def parts (d2 : Json) : Row (List Bytes) :=
  ["ss_ec", "ss_pq", "epk", "ct", "viewing_pk_ec", "ek"].mapM fun k =>
    bytes d2 ["V3-06", "given", "parts", k]

/-- The combiner on six parts. -/
def combine (ps : List Bytes) : Bytes :=
  hybrid_combine hashes DS (ps.getD 0 []) (ps.getD 1 []) (ps.getD 2 []) (ps.getD 3 [])
    (ps.getD 4 []) (ps.getD 5 [])

/-- The recipient of V3-09, bound as a scanner, with `ek` read from the row. -/
def recipient09 (d2 : Json) : Row ScannerKeys := do
  let seed ← bytes d2 ["V3-09", "given", "keygen_seed"]
  let «meta» ← bytes d2 ["V3-09", "expect", "meta_address"]
  let kem := Table.kem { keygen := [(slice seed 64 128, ekOf «meta»)] }
  match (keygen kem seed).bind fun k => bind_scanner kem k.tracking_key k.meta_address with
  | some k => pure k
  | none => throw "V3-09's recipient does not bind"

/-- A `schemeId` 3 announcement to the zero address. -/
def toZero (ephemeralPubKey metadata : Bytes) : Announcement :=
  ⟨3, List.replicate 20 0, ephemeralPubKey, metadata⟩

/-- The scanner keys and the announcement of V3-14 and V3-17, with `ss_pq` read from the row. -/
def scanRow (v : Json) : Row (Kem × ScannerKeys × Bytes × Bytes) := do
  let ek ← bytes v ["given", "ek"]
  let epkct ← bytes v ["given", "announcement", "ephemeralPubKey"]
  let kem := Table.kem { decaps := [((ek, ctOf epkct), ← bytes v ["expect", "ss_pq"])] }
  let k : ScannerKeys := {
    viewing_ec := u256be (← bytes v ["given", "viewing_ec"])
    dk := ek
    spending_pk := ← point (← bytes v ["given", "spending_pk"])
    viewing_pk_ec := ← bytes v ["given", "viewing_pk_ec"]
    ek := ek }
  pure (kem, k, epkct, ← bytes v ["given", "announcement", "metadata"])

def section2 (row : String) (d2 v : Json) : Row Bool := do
  match row with
  | "V3-01" =>
    let kem := Table.kem {}
    pure ((keygen kem (← bytes v ["given", "seeds", "128"])).isSome ∧
      (keygen kem (← bytes v ["given", "seeds", "96"])).isNone ∧
      (keygen kem (← bytes v ["given", "seeds", "127"])).isNone)
  | "V3-02" =>
    let sp ← bytes v ["given", "spending_seed"]
    let ds ← entries v ["given", "delegated_objects_by_component"]
    pure (ds.length = 3 ∧ ds.all fun (_, delegated) => (keygen (Table.kem {}) (sp ++ delegated)).isNone)
  | "V3-02a" =>
    pure (keygen (Table.kem {}) ((← bytes v ["given", "spending_seed"]) ++
      (← bytes v ["given", "delegated"]))).isSome
  | "V3-03" => pure (decode_meta (← bytes v ["given", "meta_address"])).isNone
  | "V3-04" =>
    let V ← point (← bytes v ["given", "viewing_pk_ec"])
    let ss_ec ← bytes v ["expect", "ss_ec"]
    pure (ecdh_x (u256be (← bytes v ["given", "esk"])) V = some ss_ec ∧ ss_ec.length = 32)
  | "V3-05" =>
    let ps ← parts d2
    let ikm ← bytes v ["given", "ikm"]
    let ss ← bytes v ["expect", "ss"]
    pure (ascii (← str v ["given", "domain_separator"]) = DS ∧ ps.flatten = ikm ∧
      hashes.SHA3_256 (DS ++ ikm) = ss ∧ combine ps = ss)
  | "V3-06" =>
    let ps ← parts d2
    let esk := u256be (← bytes v ["given", "esk"])
    let V ← point (ps.getD 4 [])
    pure (combine ps = (← bytes v ["expect", "ss"]) ∧ (mul esk G).map compress = some (ps.getD 2 []) ∧
      ecdh_x esk V = some (ps.getD 0 []))
  | "V3-06a" =>
    let ps ← parts d2
    let a := combine (ps.set 3 (← bytes v ["given", "ct_a"]))
    let b := combine (ps.set 3 (← bytes v ["given", "ct_b"]))
    pure (a = (← bytes v ["expect", "ss_a"]) ∧ b = (← bytes v ["expect", "ss_b"]) ∧ a ≠ b)
  | "V3-06b" =>
    let ps ← parts d2
    let a := combine (ps.set 4 (← bytes v ["given", "viewing_pk_ec_a"]))
    let b := combine (ps.set 4 (← bytes v ["given", "viewing_pk_ec_b"]))
    pure (a = (← bytes v ["expect", "ss_a"]) ∧ b = (← bytes v ["expect", "ss_b"]) ∧ a ≠ b)
  | "V3-07" =>
    let ps ← parts d2
    let a := combine (ps.set 2 (← bytes v ["given", "epk"]))
    let b := combine (ps.set 2 (← bytes v ["given", "epk_parity_flipped"]))
    pure (a = (← bytes v ["expect", "ss_a"]) ∧ b = (← bytes v ["expect", "ss_b"]) ∧ a ≠ b)
  | "V3-08" =>
    let ps ← parts d2
    let epk ← bytes v ["given", "epk"]
    let ct ← bytes v ["given", "ct"]
    let tag ← bytes v ["given", "view_tag"]
    pure (epk = ps.getD 2 [] ∧ ct = ps.getD 3 [] ∧
      epk ++ ct = (← bytes v ["expect", "ephemeralPubKey"]) ∧ (epk ++ ct).length = 1601 ∧
      view_tag hashes (combine ps) = tag ∧ tag = (← bytes v ["expect", "metadata"]))
  | "V3-08a" =>
    -- The row's `ephemeralPubKey` is V3-06's `epk || ct`, to V3-09's viewing key and V3-06's `ek`.
    let k09 ← recipient09 d2
    let ps ← parts d2
    let k : ScannerKeys := { k09 with dk := ps.getD 5 [], ek := ps.getD 5 [] }
    let kem := Table.kem { decaps := [((ps.getD 5 [], ps.getD 3 []), ps.getD 1 [])] }
    let epkct ← bytes v ["given", "ephemeralPubKey"]
    let tag ← bytes v ["expect", "view_tag_at_index_0"]
    let short ← bytes v ["given", "metadata_view_tag_only"]
    let long ← bytes v ["given", "metadata_with_token_block"]
    let outcome (metadata : Bytes) := scan hashes kem k (toZero epkct metadata)
    -- `skip address` says that the view tag matched: the announcement is to the zero address.
    pure (payment_secret hashes kem k.viewing_ec k.dk k.viewing_pk_ec k.ek epkct =
        some (combine ps) ∧
      view_tag hashes (combine ps) = tag ∧ slice short 0 1 = tag ∧ slice long 0 1 = tag ∧
      long.length > 1 ∧ outcome short = .skip .address ∧ outcome long = .skip .address ∧
      outcome ((long.getD 0 0 ^^^ 1) :: long.drop 1) = .skip .view_tag)
  | "V3-09" =>
    let seed ← bytes v ["given", "keygen_seed"]
    let «meta» ← bytes v ["expect", "meta_address"]
    let kem := Table.kem { keygen := [(slice seed 64 128, ekOf «meta»)] }
    match keygen kem seed with
    | none => pure false
    | some k =>
      pure (k.meta_address = «meta» ∧ «meta».length = 1634 ∧
        k.master_key = (← bytes v ["expect", "master"]) ∧
        k.tracking_key = (← bytes v ["expect", "tracking"]) ∧ k.tracking_key.length = 96 ∧
        slice «meta» 0 pointLength = (← bytes v ["expect", "spending_pk"]) ∧
        slice «meta» pointLength (2 * pointLength) = (← bytes v ["expect", "viewing_pk_ec"]))
  | "V3-10" =>
    let kem := Table.kem {}
    let seed (k : String) : Row Bytes := bytes v ["given", "seeds", k]
    pure ((keygen kem (← seed "spending_seed_0")).isNone ∧
      (keygen kem (← seed "spending_seed_n")).isNone ∧
      (keygen kem (← seed "spending_seed_n_minus_1")).isSome ∧
      (keygen kem (← seed "viewing_ec_seed_0")).isNone)
  | "V3-11" =>
    let good ← bytes v ["given", "meta_addresses", "1634"]
    pure ((decode_meta (← bytes v ["given", "meta_addresses", "1633"])).isNone ∧
      (decode_meta (← bytes v ["given", "meta_addresses", "1635"])).isNone ∧
      (decode_meta good).map (fun ma => (ma.spending_pk, ma.viewing_pk_ec, ma.ek)) =
        some (slice good 0 pointLength, slice good pointLength (2 * pointLength), ekOf good))
  | "V3-12" =>
    pure ((decode_meta (← bytes v ["given", "meta_address_nonpoint"])).isNone ∧
      (decode_meta (← bytes v ["given", "meta_address_valid"])).isSome ∧
      (decompress (← bytes v ["given", "viewing_pk_ec_nonpoint"])).isNone)
  | "V3-13" =>
    let u ← bytes v ["given", "stealth_pk_uncompressed"]
    let P := (u256be (slice u 1 33), u256be (slice u 33 65))
    pure (uncompressed P = u ∧ compress P = (← bytes v ["given", "stealth_pk_compressed"]) ∧
      address hashes P = (← bytes v ["expect", "address"]))
  | "V3-14" =>
    let (kem, k, epkct, metadata) ← scanRow v
    let addr ← bytes v ["given", "announcement", "stealthAddress"]
    let ss ← bytes v ["expect", "ss"]
    let tag ← bytes v ["expect", "derived_view_tag"]
    pure (scan hashes kem k ⟨3, addr, epkct, metadata⟩ = .skip .view_tag ∧
      payment_secret hashes kem k.viewing_ec k.dk k.viewing_pk_ec k.ek epkct = some ss ∧
      (decompress (epkOf epkct)).bind (ecdh_x k.viewing_ec) = some (← bytes v ["expect", "ss_ec"]) ∧
      view_tag hashes ss = tag ∧ scan hashes kem k ⟨3, addr, epkct, tag⟩ = .found ss)
  | "V3-15" =>
    let k ← recipient09 d2
    let kem := Table.kem {}
    let epks ← entries v ["given", "ephemeralPubKeys"]
    let mds ← entries v ["given", "metadatas"]
    let good ← bytes v ["given", "ephemeralPubKeys", "1601"]
    let cases := epks.map (fun (_, e) => (e, [(0x02 : UInt8)])) ++ mds.map (fun (_, m) => (good, m))
    pure (epks.length = 4 ∧ mds.length = 3 ∧
      (cases.filter fun (e, m) => e.length ≠ 1601 ∨ m = []).length = 4 ∧
      cases.all fun (e, m) =>
        if e.length ≠ 1601 ∨ m = [] then scan hashes kem k (toZero e m) = .skip .entry
        else scan hashes kem k (toZero e m) ≠ .skip .entry)
  | "V3-16" =>
    let ss ← bytes v ["given", "ss"]
    let sk := u256be (← bytes v ["given", "spending_sk"])
    let S ← point (← bytes v ["given", "spending_pk"])
    match H hashes ss with
    | none => pure false
    | some h =>
      pure (be 32 h = (← bytes v ["expect", "H_ss"]) ∧
        (stealth_pk S h).map compress = some (← bytes v ["expect", "stealth_pk"]) ∧
        be 32 (stealth_sk sk h) = (← bytes v ["expect", "stealth_sk"]) ∧
        stealth_address hashes S ss = some (← bytes v ["expect", "address"]) ∧
        mul (stealth_sk sk h) G = stealth_pk S h ∧ mul sk G = some S ∧
        be 32 (stealth_sk (u256be (← bytes v ["given", "spending_sk_near_n"])) h) =
          (← bytes v ["expect", "near_n", "stealth_sk"]) ∧
        (mul (stealth_sk (u256be (← bytes v ["given", "spending_sk_near_n"])) h) G).map compress =
          some (← bytes v ["expect", "near_n", "stealth_pk"]))
  | "V3-17" =>
    let (kem, k, epkct, metadata) ← scanRow v
    let honest ← bytes v ["given", "stealthAddress_honest"]
    let ss ← bytes v ["expect", "ss"]
    pure (scan hashes kem k ⟨3, honest, epkct, metadata⟩ = .found ss ∧
      scan hashes kem k ⟨3, ← bytes v ["given", "stealthAddress_lie"], epkct, metadata⟩ =
        .skip .address ∧
      view_tag hashes ss = (← bytes v ["expect", "view_tag"]) ∧
      (H hashes ss).bind (fun h => (stealth_pk k.spending_pk h).map compress) =
        some (← bytes v ["expect", "stealth_pk"]) ∧
      honest = (← bytes v ["expect", "address"]) ∧
      (decompress (epkOf epkct)).bind (ecdh_x k.viewing_ec) = some (← bytes v ["expect", "ss_ec"]))
  | "V3-18" =>
    let k ← recipient09 d2
    let kem := Table.kem {}
    let metadata ← bytes v ["given", "metadata"]
    let bad ← entries v ["given", "ephemeralPubKeys"]
    pure (bad.length = 5 ∧
      (bad.all fun (_, e) => scan hashes kem k (toZero e metadata) = .skip .entry) ∧
      scan hashes kem k (toZero (← bytes v ["given", "honest_ephemeralPubKey"]) metadata) ≠
        .skip .entry)
  | "V3-19" =>
    let bad ← bytes v ["given", "meta_address_invalid_ek"]
    let good ← bytes v ["given", "meta_address_valid_ek"]
    let esk := List.replicate 32 (0x22 : UInt8)
    let m := List.replicate 32 (0 : UInt8)
    -- Stand-ins for `(ct, ss_pq)`: the row is about which `ek` the sender refuses.
    let standIn := (List.replicate ctLength (0 : UInt8), List.replicate kemSecretLength (0 : UInt8))
    let kem := Table.kem {
      encaps := [((ekOf bad, m), standIn), ((ekOf good, m), standIn)] }
    let first := ((ekOf bad).getD 0 0).toNat + 256 * (((ekOf bad).getD 1 0).toNat % 16)
    pure ((decode_meta bad).isSome ∧ ek_check (ekOf bad) = false ∧
      (sender hashes kem bad esk m).isNone ∧
      (decode_meta good).isSome ∧ ek_check (ekOf good) = true ∧
      (sender hashes kem good esk m).map (·.ephemeralPubKey.length) = some 1601 ∧
      some first = (← at' v ["expect", "first_coefficient_at_least_q", "value"]).getNat?.toOption)
  | "V3-20" =>
    let cases ← (← at' v ["given"]).getObj?
    let results ← cases.toList.mapM fun (tcId, _) => do
      let seed ← bytes v ["given", tcId, "keygen_seed"]
      let ann ← bytes v ["given", tcId, "announce_seed"]
      let «meta» ← bytes v ["expect", tcId, "meta_address"]
      let epkct ← bytes v ["expect", tcId, "announcement", "ephemeralPubKey"]
      let addr ← bytes v ["expect", tcId, "announcement", "stealthAddress"]
      let metadata ← bytes v ["expect", tcId, "announcement", "metadata"]
      let ss_pq ← bytes v ["expect", tcId, "ss_pq"]
      let ss ← bytes v ["expect", tcId, "ss"]
      let dz := slice seed 64 128
      let ek := ekOf «meta»
      let ct := ctOf epkct
      let esk := slice ann 0 32
      let m := slice ann 32 64
      let kem := Table.kem {
        keygen := [(dz, ek)], encaps := [((ek, m), (ct, ss_pq))], decaps := [((dz, ct), ss_pq)] }
      match keygen kem seed with
      | none => pure false
      | some keys =>
        let lie := (addr.getD 0 0 ^^^ 1) :: addr.drop 1
        let spending_pk := slice keys.meta_address 0 pointLength
        pure (keys.meta_address = «meta» ∧
          keys.master_key = (← bytes v ["expect", tcId, "master"]) ∧
          keys.tracking_key = (← bytes v ["expect", tcId, "tracking"]) ∧
          generateStealthAddress hashes kem keys.meta_address esk m = some (addr, epkct, metadata) ∧
          (bind_scanner kem keys.tracking_key keys.meta_address).map
            (fun k => scan hashes kem k ⟨3, addr, epkct, metadata⟩) = some (.found ss) ∧
          computeStealthKey hashes kem addr epkct keys.tracking_key keys.master_key =
            some (← bytes v ["expect", tcId, "stealth_sk"]) ∧
          checkStealthAddress hashes kem addr epkct keys.tracking_key spending_pk = some true ∧
          (bind_scanner kem keys.tracking_key keys.meta_address).map
            (fun k => scan hashes kem k ⟨3, lie, epkct, metadata⟩) = some (.skip .address) ∧
          checkStealthAddress hashes kem lie epkct keys.tracking_key spending_pk = some false ∧
          computeStealthKey hashes kem lie epkct keys.tracking_key keys.master_key = none)
    pure (cases.toList.map (·.1) = ["85", "88", "90", "93", "98"] ∧ results.all id)
  | _ => throw "no check for this row"

/-- The rows of `section-1.json`. -/
def rows1 : List String := ["V1-01", "V1-02", "V1-03", "V1-04", "V1-05", "V1-07"]

/-- The rows of `section-2.json`. -/
def rows2 : List String :=
  ["V3-01", "V3-02", "V3-02a", "V3-03", "V3-04", "V3-05", "V3-06", "V3-06a", "V3-06b", "V3-07",
    "V3-08", "V3-08a", "V3-09", "V3-10", "V3-11", "V3-12", "V3-13", "V3-14", "V3-15", "V3-16",
    "V3-17", "V3-18", "V3-19", "V3-20"]

/-- Run every row of a section and return the number of rows that are missing or do not pass. -/
def run (path : System.FilePath) (expected : List String)
    (check : String → Json → Json → Row Bool) : IO Nat := do
  let json ← IO.ofExcept (Json.parse (← IO.FS.readFile path))
  let vectors ← IO.ofExcept (json.getObjVal? "vectors")
  let rows ← IO.ofExcept vectors.getObj?
  let mut failed := 0
  for row in expected do
    unless rows.toList.any (·.1 == row) do
      IO.println s!"FAIL {row}: not in {path}"
      failed := failed + 1
  for (row, v) in rows.toList do
    match check row vectors v with
    | .ok true => IO.println s!"PASS {row}"
    | .ok false =>
      IO.println s!"FAIL {row}"
      failed := failed + 1
    | .error e =>
      IO.println s!"FAIL {row}: {e}"
      failed := failed + 1
  return failed

/-- Run both files. -/
def replay (p1 p2 : System.FilePath) : IO UInt32 := do
  let failed := (← run p1 rows1 fun row _ v => section1 row v) + (← run p2 rows2 section2)
  if failed = 0 then
    IO.println "all rows pass"
    return 0
  else
    IO.println s!"{failed} rows fail"
    return 1

def main (args : List String) : IO UInt32 := do
  match args with
  | [] => replay "../vectors/section-1.json" "../vectors/section-2.json"
  | [p1, p2] => replay p1 p2
  | _ =>
    IO.eprintln "usage: replay [section-1.json section-2.json]"
    return 2
