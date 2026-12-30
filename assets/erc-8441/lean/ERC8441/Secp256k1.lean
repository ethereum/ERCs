import ERC8441.Bytes

/-!
# secp256k1

The curve `y² = x³ + 7` over the integers modulo `p`, on coordinates: addition, scalar
multiplication and the SEC1 compressed encoding with its decoder.

The functions are total. They compute the group operations on points of the curve; nothing here
proves that they form a group. The README names a separate development that does, on the curve of
EthLib. EthLib's own arithmetic is written for speed, so this file does not copy it.
-/

namespace ERC8441

/-- The field prime `2²⁵⁶ − 2³² − 977`. -/
def p : Nat := 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2F

/-- `n`: the order of the secp256k1 group. -/
def n : Nat := 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141

/-- A point in affine coordinates. `none` is the point at infinity. -/
abbrev Point := Option (Nat × Nat)

/-- `G`: the generator. -/
def G : Point :=
  some (0x79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798,
    0x483ADA7726A3C4655DA4FBFC0E1108A8FD17B448A68554199C47D08FFB10D4B8)

/-- `b ^ e mod m`, by squaring. -/
def powMod (b e m : Nat) : Nat :=
  if _h : e = 0 then 1 % m
  else
    let r := powMod (b * b % m) (e / 2) m
    if e % 2 = 1 then b % m * r % m else r
termination_by e
decreasing_by
  -- Not `omega`, whose proofs depend on `Classical.choice`.
  rw [Nat.div_lt_iff_lt_mul (by decide), Nat.mul_two]
  exact Nat.lt_add_of_pos_right (Nat.pos_of_ne_zero _h)

/-- The inverse modulo `p`, as `a ^ (p - 2)`. -/
def inv (a : Nat) : Nat := powMod a (p - 2) p

/-- Point addition, for points with coordinates below `p`. -/
def add : Point → Point → Point
  | none, Q => Q
  | some P, none => some P
  | some (x₁, y₁), some (x₂, y₂) =>
    if x₁ = x₂ ∧ (y₁ + y₂) % p = 0 then none
    else
      let lam :=
        if x₁ = x₂ then 3 * x₁ * x₁ * inv (2 * y₁) % p
        else (y₂ + p - y₁) * inv (x₂ + p - x₁) % p
      let x₃ := (lam * lam + 2 * p - x₁ - x₂) % p
      some (x₃, (lam * (x₁ + p - x₃) + p - y₁) % p)

/-- `k·P`, by doubling. -/
def mul (k : Nat) (P : Point) : Point :=
  if _h : k = 0 then none
  else
    let half := mul (k / 2) (add P P)
    if k % 2 = 1 then add P half else half
termination_by k
decreasing_by omega

/-- The SEC1 compressed encoding: tag `0x02` or `0x03` by the parity of `y`, then `x`. 33 bytes. -/
def compress (P : Nat × Nat) : Bytes := UInt8.ofNat (2 + P.2 % 2) :: be 32 P.1

/-- `uncompressed(P)`: the 65-byte SEC1 form `0x04 || x || y`. -/
def uncompressed (P : Nat × Nat) : Bytes := 0x04 :: be 32 P.1 ++ be 32 P.2

/-- A square root of `c` modulo `p` whose parity is that of `tag`, when `c` has a square root:
`c ^ ((p + 1) / 4)` or its negative. -/
def sqrt_of_parity (c : Nat) (tag : UInt8) : Nat :=
  let r := powMod c ((p + 1) / 4) p
  if r % 2 = tag.toNat % 2 then r else p - r

/-- The decoder of the compressed encoding. It accepts 33 bytes with tag `0x02` or `0x03` whose
`x` is below `p` and has a square root of `x³ + 7` of the tag's parity, and nothing else. The last
test re-encodes the point, so an accepted input is the encoding of the point returned. -/
def decompress (b : Bytes) : Option (Nat × Nat) :=
  match b with
  | [] => none
  | tag :: xs =>
    let x := u256be xs
    let y := sqrt_of_parity ((x * x * x + 7) % p) tag
    if xs.length = 32 ∧ (tag = 2 ∨ tag = 3) ∧ x < p ∧ y < p ∧
        y * y % p = (x * x * x + 7) % p ∧ compress (x, y) = b then some (x, y)
    else none

/-- `ECDH(k, P).x`: the 32-byte big-endian x-coordinate of `k·P`. `none` at infinity. -/
def ecdh_x (k : Nat) (P : Nat × Nat) : Option Bytes := (mul k (some P)).map fun Q => be 32 Q.1

end ERC8441
