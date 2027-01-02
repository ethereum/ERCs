/-!
# Parameters

The ML-KEM parameter sets of FIPS 203 with their sizes, the set that ERC-8441 chooses for
`schemeId` 3, and the byte lengths that follow. The rest of the package uses the names, not the
numbers. The theorems at the end check the names against the numbers in the ERC's text.
-/

namespace ERC8441

/-- The parameter sets of ML-KEM (FIPS 203, Table 2). -/
inductive ParameterSet where
  /-- ML-KEM-512. -/
  | mlKem512
  /-- ML-KEM-768. -/
  | mlKem768
  /-- ML-KEM-1024. -/
  | mlKem1024
  deriving DecidableEq, Repr

namespace ParameterSet

/-- The rank `k` of the module. -/
def k : ParameterSet → Nat
  | mlKem512 => 2
  | mlKem768 => 3
  | mlKem1024 => 4

/-- The bits `d_u` of a compressed coefficient of `u`. -/
def d_u : ParameterSet → Nat
  | mlKem512 => 10
  | mlKem768 => 10
  | mlKem1024 => 11

/-- The bits `d_v` of a compressed coefficient of `v`. -/
def d_v : ParameterSet → Nat
  | mlKem512 => 4
  | mlKem768 => 4
  | mlKem1024 => 5

/-- The bytes of the encoded vector in `ek`: `384·k`. -/
def vectorLength (s : ParameterSet) : Nat := 384 * s.k

/-- The bytes of `ek`: `384·k + 32`. -/
def ekLength (s : ParameterSet) : Nat := s.vectorLength + 32

/-- The bytes of `ct`: `32·(d_u·k + d_v)`. -/
def ctLength (s : ParameterSet) : Nat := 32 * (s.d_u * s.k + s.d_v)

end ParameterSet

/-- ERC-8441 chooses ML-KEM-1024 for `schemeId` 3. -/
def kemParameterSet : ParameterSet := .mlKem1024

/-- The modulus `q` of ML-KEM, the same in every parameter set. -/
def q : Nat := 3329

/-- The bytes of `ek` that encode coefficients. The other 32 are a seed. -/
def ekVectorLength : Nat := kemParameterSet.vectorLength

/-- The bytes of an encapsulation key `ek`. -/
def ekLength : Nat := kemParameterSet.ekLength

/-- The bytes of a ciphertext `ct`. -/
def ctLength : Nat := kemParameterSet.ctLength

/-- The bytes of an ML-KEM shared secret, the same in every parameter set. -/
def kemSecretLength : Nat := 32

/-- The bytes of a compressed point (SEC1). -/
def pointLength : Nat := 33

/-- The bytes of a meta-address `spending_pk || viewing_pk_ec || ek`. -/
def metaAddressLength : Nat := pointLength + pointLength + ekLength

/-- The bytes of `ephemeralPubKey = epk || ct`. -/
def ephemeralPubKeyLength : Nat := pointLength + ctLength

theorem ephemeralPubKeyLength_eq_add : ephemeralPubKeyLength = pointLength + ctLength := rfl

theorem metaAddressLength_eq_add : metaAddressLength = 2 * pointLength + ekLength := rfl

/-! ## The numbers in the ERC's text -/

theorem pointLength_eq : pointLength = 33 := rfl

theorem kemSecretLength_eq : kemSecretLength = 32 := rfl

theorem ekVectorLength_eq : ekVectorLength = 1536 := rfl

theorem ekLength_eq : ekLength = 1568 := rfl

theorem ctLength_eq : ctLength = 1568 := rfl

theorem metaAddressLength_eq : metaAddressLength = 1634 := rfl

theorem ephemeralPubKeyLength_eq : ephemeralPubKeyLength = 1601 := rfl

end ERC8441
