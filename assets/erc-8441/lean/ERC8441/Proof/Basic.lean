import ERC8441.Spec
import ERC8441.Proof.Bytes

/-!
# The curve encoding, the offset and the combiner
-/

namespace ERC8441

variable {hs : Hashes}

/-! ## The compressed encoding -/

theorem compress_length (P : Nat × Nat) : (compress P).length = pointLength := by
  simp [compress, be_length, pointLength]

theorem decompress_sound' {b : Bytes} {P : Nat × Nat} (h : decompress b = some P) :
    compress P = b ∧ P.1 < p ∧ P.2 < p ∧ P.2 * P.2 % p = (P.1 * P.1 * P.1 + 7) % p := by
  unfold decompress at h
  cases b with
  | nil => cases h
  | cons tag xs =>
    dsimp only at h
    split at h
    · next hc =>
      cases h
      exact ⟨hc.2.2.2.2.2, hc.2.2.1, hc.2.2.2.1, hc.2.2.2.2.1⟩
    · cases h

/-! ## The offset and the view tag -/

theorem offset_eq_some_iff' (base : Bytes) (t : Nat) :
    offset base = some t ↔ t = u256be base ∧ 0 < t ∧ t < n := by
  unfold offset
  constructor
  · intro h
    split at h
    · next hv =>
      cases h
      exact ⟨rfl, hv⟩
    · cases h
  · rintro ⟨rfl, hv⟩
    split
    · rfl
    · contradiction

theorem H_eq_some_iff (ss : Bytes) (t : Nat) :
    H hs ss = some t ↔ t = u256be (hs.SHA256 (DS_offset ++ ss)) ∧ 0 < t ∧ t < n :=
  offset_eq_some_iff' _ t

theorem H_lt {ss : Bytes} {t : Nat} (h : H hs ss = some t) : 0 < t ∧ t < n :=
  ((H_eq_some_iff ss t).1 h).2

theorem view_tag_length (hH : hs.WellFormed) (ss : Bytes) : (view_tag hs ss).length = 1 := by
  rw [view_tag, slice_length (by rw [hH.SHA256]; decide)]

theorem DS_offset_append_ne (ss ss' : Bytes) : DS_offset ++ ss ≠ DS_view_tag ++ ss' := by
  have h₁ : DS_offset = [0x70, 0x71, 0x2d, 0x73, 0x74, 0x65, 0x61, 0x6c, 0x74, 0x68, 0x2f,
      0x6f, 0x66, 0x66, 0x73, 0x65, 0x74, 0x2f, 0x76, 0x31] := by decide
  have h₂ : DS_view_tag = [0x70, 0x71, 0x2d, 0x73, 0x74, 0x65, 0x61, 0x6c, 0x74, 0x68, 0x2f,
      0x76, 0x69, 0x65, 0x77, 0x2d, 0x74, 0x61, 0x67, 0x2f, 0x76, 0x31] := by decide
  rw [h₁, h₂]
  simp

/-! ## The stealth key pair -/

theorem stealth_sk_lt (s h : Nat) : stealth_sk s h < n := Nat.mod_lt _ (by decide)

theorem master_of_stealth_sk' {s h : Nat} (hs' : s < n) (hh : h < n) :
    (stealth_sk s h + n - h) % n = s := by
  -- Not `omega`, whose proofs depend on `Classical.choice`.
  unfold stealth_sk
  by_cases hlt : s + h < n
  · rw [Nat.mod_eq_of_lt hlt, Nat.add_right_comm, Nat.add_sub_cancel, Nat.add_mod_right,
      Nat.mod_eq_of_lt hs']
  · have hle : n ≤ s + h := Nat.le_of_not_lt hlt
    have hlt' : s + h - n < n := Nat.sub_lt_left_of_lt_add hle (Nat.add_lt_add hs' hh)
    rw [Nat.mod_eq_sub_mod hle, Nat.mod_eq_of_lt hlt', Nat.sub_add_cancel hle,
      Nat.add_sub_cancel, Nat.mod_eq_of_lt hs']

theorem stealth_address_eq_some {S : Nat × Nat} {ss addr : Bytes}
    (h : stealth_address hs S ss = some addr) :
    ∃ t Q, H hs ss = some t ∧ stealth_pk S t = some Q ∧ address hs Q = addr := by
  unfold stealth_address at h
  split at h
  · cases h
  · next t ht =>
    cases hq : stealth_pk S t with
    | none => simp [hq] at h
    | some Q =>
      simp only [hq, Option.map_some, Option.some.injEq] at h
      exact ⟨t, Q, ht, hq, h⟩

/-! ## The combiner -/

theorem CombinerInput.preimage_injective {i₁ i₂ : CombinerInput} (h₁ : i₁.WellFormed)
    (h₂ : i₂.WellFormed) (h : i₁.preimage = i₂.preimage) : i₁ = i₂ := by
  obtain ⟨a₁, b₁, c₁, d₁, e₁, f₁⟩ := i₁
  obtain ⟨a₂, b₂, c₂, d₂, e₂, f₂⟩ := i₂
  simp only [CombinerInput.preimage, List.append_assoc] at h
  have h0 := List.append_cancel_left h
  obtain ⟨rfl, h1⟩ := List.append_inj h0 (h₁.ss_ec.trans h₂.ss_ec.symm)
  obtain ⟨rfl, h2⟩ := List.append_inj h1 (h₁.ss_pq.trans h₂.ss_pq.symm)
  obtain ⟨rfl, h3⟩ := List.append_inj h2 (h₁.epk.trans h₂.epk.symm)
  obtain ⟨rfl, h4⟩ := List.append_inj h3 (h₁.ct.trans h₂.ct.symm)
  obtain ⟨rfl, rfl⟩ := List.append_inj h4 (h₁.viewing_pk_ec.trans h₂.viewing_pk_ec.symm)
  rfl

end ERC8441
