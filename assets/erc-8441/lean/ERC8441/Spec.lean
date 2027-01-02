import ERC8441.Model

/-!
# What the theorems speak of

The fixed lengths of the ERC, as predicates: a digest has 32 bytes, and the inputs of the combiner
have the lengths of Section 1.1.
-/

namespace ERC8441

/-- Every digest has 32 bytes. -/
structure Hashes.WellFormed (hs : Hashes) : Prop where
  SHA256 : ∀ x, (hs.SHA256 x).length = 32
  SHA3_256 : ∀ x, (hs.SHA3_256 x).length = 32
  keccak256 : ∀ x, (hs.keccak256 x).length = 32

/-- The six inputs of the combiner that follow `DS`. -/
structure CombinerInput where
  ss_ec : Bytes
  ss_pq : Bytes
  epk : Bytes
  ct : Bytes
  viewing_pk_ec : Bytes
  ek : Bytes

/-- The lengths that Section 1.1 fixes: 32, 32, 33, 1568, 33 and 1568 bytes. -/
structure CombinerInput.WellFormed (i : CombinerInput) : Prop where
  ss_ec : i.ss_ec.length = 32
  ss_pq : i.ss_pq.length = kemSecretLength
  epk : i.epk.length = pointLength
  ct : i.ct.length = ctLength
  viewing_pk_ec : i.viewing_pk_ec.length = pointLength
  ek : i.ek.length = ekLength

/-- The string that the combiner hashes. -/
def CombinerInput.preimage (i : CombinerInput) : Bytes :=
  DS ++ i.ss_ec ++ i.ss_pq ++ i.epk ++ i.ct ++ i.viewing_pk_ec ++ i.ek

/-- `hybrid_combine` on the six inputs, with the `DS` of `schemeId` 3. -/
def CombinerInput.ss (hs : Hashes) (i : CombinerInput) : Bytes :=
  hybrid_combine hs DS i.ss_ec i.ss_pq i.epk i.ct i.viewing_pk_ec i.ek

end ERC8441
