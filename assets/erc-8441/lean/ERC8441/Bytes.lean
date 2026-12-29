/-!
# Byte strings

The notation of ERC-8441, Section 1: `a || b` is `a ++ b`, `x[i..j]` is `slice x i j`, and
`u256be(b)` is `u256be b`.
-/

namespace ERC8441

/-- A byte string. -/
abbrev Bytes := List UInt8

/-- The `len` lowest base-256 digits of `v`, lowest first. -/
def digits (v : Nat) : (len : Nat) → Bytes
  | 0 => []
  | len + 1 => UInt8.ofNat (v % 256) :: digits (v / 256) len

/-- The number whose base-256 digits, lowest first, are `b`. -/
def ofDigits : Bytes → Nat
  | [] => 0
  | x :: xs => x.toNat + 256 * ofDigits xs

/-- `v` as `len` bytes, most significant byte first. Higher bytes of `v` are dropped. -/
def be (len v : Nat) : Bytes := (digits v len).reverse

/-- `u256be(b)`: `b` as an unsigned integer, most significant byte first. -/
def u256be (b : Bytes) : Nat := ofDigits b.reverse

/-- `x[i..j]`: bytes `i` (inclusive) to `j` (exclusive) of `x`. -/
def slice (x : Bytes) (i j : Nat) : Bytes := (x.drop i).take (j - i)

/-- The bytes of an ASCII string, with no length prefix and no terminator. -/
def ascii (s : String) : Bytes := s.toList.map fun c => UInt8.ofNat c.toNat

/-- `xs` cut into pieces of `k` elements; the last piece may be shorter. -/
def chunks {α : Type} (k : Nat) (xs : List α) : List (List α) :=
  if _h : 0 < k ∧ xs ≠ [] then xs.take k :: chunks k (xs.drop k) else []
termination_by xs.length
decreasing_by
  have := List.length_pos_iff.mpr _h.2
  simp only [List.length_drop]
  omega

end ERC8441
