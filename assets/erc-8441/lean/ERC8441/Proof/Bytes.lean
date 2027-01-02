import ERC8441.Bytes

/-!
# Facts about byte strings
-/

namespace ERC8441

theorem digits_length (v len : Nat) : (digits v len).length = len := by
  induction len generalizing v with
  | zero => rfl
  | succ len ih => simp [digits, ih]

theorem ofDigits_digits (v len : Nat) : ofDigits (digits v len) = v % 256 ^ len := by
  induction len generalizing v with
  | zero => simp [digits, ofDigits, Nat.mod_one]
  | succ len ih =>
    have h : (UInt8.ofNat (v % 256)).toNat = v % 256 := by
      rw [UInt8.toNat_ofNat']
      omega
    rw [digits, ofDigits, ih, h, Nat.pow_succ', Nat.mod_mul]

theorem be_length (len v : Nat) : (be len v).length = len := by
  simp [be, digits_length]

/-- Writing a number in `len` bytes and reading it back gives its `len` low bytes. -/
theorem u256be_be (len v : Nat) : u256be (be len v) = v % 256 ^ len := by
  rw [u256be, be, List.reverse_reverse, ofDigits_digits]

theorem slice_length {x : Bytes} {i j : Nat} (h : j ≤ x.length) : (slice x i j).length = j - i := by
  simp only [slice, List.length_take, List.length_drop]
  omega

/-- A prefix of a concatenation: `(a ++ b)[0..a.length] = a`. -/
theorem slice_append_left (a b : Bytes) {j : Nat} (h : j = a.length) : slice (a ++ b) 0 j = a := by
  subst h
  simp [slice]

/-- The rest of a concatenation: `(a ++ b)[a.length..(a ++ b).length] = b`. -/
theorem slice_append_right (a b : Bytes) {i j : Nat} (hi : i = a.length)
    (hj : j = a.length + b.length) : slice (a ++ b) i j = b := by
  subst hi hj
  simp [slice]

/-- Adjacent slices join: `x[i..j] ++ x[j..k] = x[i..k]`. -/
theorem slice_append_slice (x : Bytes) {i j k : Nat} (hij : i ≤ j) (hjk : j ≤ k) :
    slice x i j ++ slice x j k = slice x i k := by
  have h : x.drop j = (x.drop i).drop (j - i) := by
    rw [List.drop_drop]
    congr 1
    omega
  simp only [slice]
  rw [h, ← List.take_add]
  congr 1
  omega

/-- A string is the slice of its whole length. -/
theorem slice_zero_length (x : Bytes) : slice x 0 x.length = x := by
  simp [slice]

end ERC8441
