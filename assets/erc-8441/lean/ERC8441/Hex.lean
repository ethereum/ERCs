import ERC8441.Bytes

/-!
# Hex digits

For the tests and the vector replay.
-/

namespace ERC8441

/-- A byte string as lowercase hex digits. -/
def hex (b : Bytes) : String :=
  String.ofList (b.flatMap fun x => [Nat.digitChar (x.toNat / 16), Nat.digitChar (x.toNat % 16)])

/-- The value of a hex digit. -/
def hexDigit (c : Char) : Option Nat :=
  if '0' ≤ c ∧ c ≤ '9' then some (c.toNat - '0'.toNat)
  else if 'a' ≤ c ∧ c ≤ 'f' then some (c.toNat - 'a'.toNat + 10)
  else if 'A' ≤ c ∧ c ≤ 'F' then some (c.toNat - 'A'.toNat + 10)
  else none

/-- The byte string that hex digits spell: `none` for an odd count or another character. -/
def unhex? (s : String) : Option Bytes := go s.toList
where
  go : List Char → Option Bytes
    | [] => some []
    | a :: b :: rest => do
      let hi ← hexDigit a
      let lo ← hexDigit b
      let tail ← go rest
      some (UInt8.ofNat (16 * hi + lo) :: tail)
    | [_] => none

/-- The byte string that hex digits spell, and `[]` when `unhex?` fails. -/
def unhex (s : String) : Bytes := (unhex? s).getD []

end ERC8441
