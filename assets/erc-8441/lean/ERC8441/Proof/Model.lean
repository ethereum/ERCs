import ERC8441.Proof.Basic

/-!
# Key generation, the meta-address, the scanner and the methods
-/

namespace ERC8441

variable {hs : Hashes} {kem : Kem}

/-- The middle of three concatenated strings. -/
theorem slice_append_middle (a b c : Bytes) {i j : Nat} (hi : i = a.length)
    (hj : j = a.length + b.length) : slice (a ++ b ++ c) i j = b := by
  subst hi hj
  simp [slice, List.append_assoc]

/-! ## 2.1 Keys and seeds -/

theorem keygen_sound' {seed : Bytes} {k : Keys} (h : keygen kem seed = some k) :
    seed.length = 128 ∧ k.master_key = slice seed 0 32 ∧ k.tracking_key = slice seed 32 128 ∧
      scalar_valid (u256be (slice seed 0 32)) ∧ scalar_valid (u256be (slice seed 32 64)) ∧
      slice seed 0 32 ≠ slice seed 32 64 ∧ slice seed 0 32 ≠ slice seed 64 96 ∧
      slice seed 0 32 ≠ slice seed 96 128 := by
  unfold keygen at h
  dsimp only at h
  split at h
  · next hc =>
    split at h
    · cases h
      refine ⟨hc.1, rfl, ?_, hc.2.2.2.2.1, hc.2.2.2.2.2, hc.2.1, hc.2.2.1, hc.2.2.2.1⟩
      rw [slice_append_slice _ (by decide) (by decide),
        slice_append_slice _ (by decide) (by decide)]
    · cases h
  · cases h

/-! ## 2.2 Meta-address encoding -/

theorem decode_meta_eq_some_iff' («meta» : Bytes) (ma : MetaAddress) :
    decode_meta «meta» = some ma ↔
      «meta» = ma.spending_pk ++ ma.viewing_pk_ec ++ ma.ek ∧ ma.spending_pk.length = pointLength ∧
        ma.viewing_pk_ec.length = pointLength ∧ ma.ek.length = ekLength ∧
        (decompress ma.spending_pk).isSome ∧ (decompress ma.viewing_pk_ec).isSome := by
  unfold decode_meta
  constructor
  · intro h
    split at h
    · next hc =>
      cases h
      obtain ⟨hlen, hs', hv⟩ := hc
      have hml := metaAddressLength_eq_add
      refine ⟨?_, slice_length (by omega), slice_length (by omega), slice_length (by omega),
        hs', hv⟩
      rw [slice_append_slice _ (by decide) (by decide),
        slice_append_slice _ (by decide) (by decide), ← hlen, slice_zero_length]
    · cases h
  · rintro ⟨rfl, h₁, h₂, h₃, hs', hv⟩
    obtain ⟨s, v, e⟩ := ma
    dsimp only at h₁ h₂ h₃ hs' hv ⊢
    have e₁ : slice (s ++ v ++ e) 0 pointLength = s := by
      rw [List.append_assoc]
      exact slice_append_left _ _ h₁.symm
    have e₂ : slice (s ++ v ++ e) pointLength (2 * pointLength) = v :=
      slice_append_middle s v e h₁.symm (by rw [h₁, h₂]; rfl)
    have e₃ : slice (s ++ v ++ e) (2 * pointLength) metaAddressLength = e :=
      slice_append_right (s ++ v) e (by rw [List.length_append, h₁, h₂]; rfl)
        (by rw [List.length_append, h₁, h₂, h₃]; rfl)
    rw [e₁, e₂, e₃]
    split
    · rfl
    · next hc =>
      exact absurd ⟨by simp only [List.length_append, h₁, h₂, h₃]; rfl, hs', hv⟩ hc

/-! ## 2.5 Scanner -/

theorem stealth_address_eq_some_iff {S : Nat × Nat} {ss addr : Bytes} :
    stealth_address hs S ss = some addr ↔
      ∃ t Q, H hs ss = some t ∧ stealth_pk S t = some Q ∧ address hs Q = addr := by
  constructor
  · exact stealth_address_eq_some
  · rintro ⟨t, Q, ht, hQ, rfl⟩
    simp [stealth_address, ht, hQ]

theorem scan_of_schemeId_ne' {k : ScannerKeys} {a : Announcement} (h : a.schemeId ≠ 3) :
    scan hs kem k a = .not_processed := by
  simp [scan, h]

theorem scan_metadata' (k : ScannerKeys) (a : Announcement) (tag : UInt8) (rest : Bytes) :
    scan hs kem k { a with metadata := tag :: rest } =
      scan hs kem k { a with metadata := [tag] } := by
  simp [scan, slice]

theorem scan_eq_found_iff' (k : ScannerKeys) (a : Announcement) (ss : Bytes) :
    scan hs kem k a = .found ss ↔
      a.schemeId = 3 ∧ a.ephemeralPubKey.length = ephemeralPubKeyLength ∧ a.metadata ≠ [] ∧
        payment_secret hs kem k.viewing_ec k.dk k.viewing_pk_ec k.ek a.ephemeralPubKey = some ss ∧
        view_tag hs ss = slice a.metadata 0 1 ∧
        stealth_address hs k.spending_pk ss = some a.stealthAddress := by
  unfold scan
  constructor
  · intro h
    split at h
    · cases h
    · next h3 =>
      split at h
      · cases h
      · next hshape =>
        split at h
        · cases h
        · next ss' hps =>
          split at h
          · cases h
          · next htag =>
            split at h
            · cases h
            · next t ht =>
              split at h
              · cases h
              · next Q hQ =>
                split at h
                · next haddr =>
                  cases h
                  refine ⟨by omega, by omega, fun hm => hshape (Or.inr hm), hps,
                    Decidable.not_not.mp htag, ?_⟩
                  exact stealth_address_eq_some_iff.2 ⟨t, Q, ht, hQ, haddr⟩
                · cases h
  · rintro ⟨h3, hlen, hmd, hps, htag, haddr⟩
    obtain ⟨t, Q, ht, hQ, hadr⟩ := stealth_address_eq_some haddr
    simp [h3, hlen, hmd, hps, htag, ht, hQ, hadr]

theorem scan_eq_skip_entry_iff' (k : ScannerKeys) (a : Announcement) (h3 : a.schemeId = 3) :
    scan hs kem k a = .skip .entry ↔
      a.ephemeralPubKey.length ≠ ephemeralPubKeyLength ∨ a.metadata = [] ∨
        payment_secret hs kem k.viewing_ec k.dk k.viewing_pk_ec k.ek a.ephemeralPubKey = none := by
  unfold scan
  constructor
  · intro h
    split at h
    · cases h
    · split at h
      · next hshape =>
        rcases hshape with h₁ | h₂
        · exact Or.inl h₁
        · exact Or.inr (Or.inl h₂)
      · split at h
        · next hps => exact Or.inr (Or.inr hps)
        · split at h
          · cases h
          · split at h
            · cases h
            · split at h
              · cases h
              · split at h <;> cases h
  · intro h
    by_cases hshape : a.ephemeralPubKey.length ≠ ephemeralPubKeyLength ∨ a.metadata = []
    · simp [h3, hshape]
    · have hps : payment_secret hs kem k.viewing_ec k.dk k.viewing_pk_ec k.ek a.ephemeralPubKey =
          none := by
        rcases h with h | h | h
        · exact absurd (Or.inl h) hshape
        · exact absurd (Or.inr h) hshape
        · exact h
      simp [h3, hshape, hps]

/-! ## 2.8 ERC-5564 methods -/

theorem decode_tracking_isSome_iff (viewingKey : Bytes) :
    (decode_tracking viewingKey).isSome ↔
      viewingKey.length = 96 ∧ scalar_valid (u256be (slice viewingKey 0 32)) := by
  unfold decode_tracking
  split
  · next h => exact ⟨fun _ => h, fun _ => rfl⟩
  · next h => exact ⟨fun h' => (by cases h'), fun h' => absurd h' h⟩

theorem checkStealthAddress_isSome_iff' (stealthAddress ephemeralPubKey viewingKey
    spendingPubKey : Bytes) :
    (checkStealthAddress hs kem stealthAddress ephemeralPubKey viewingKey spendingPubKey).isSome ↔
      (viewingKey.length = 96 ∧ scalar_valid (u256be (slice viewingKey 0 32))) ∧
        (decompress spendingPubKey).isSome := by
  rw [← decode_tracking_isSome_iff]
  unfold checkStealthAddress
  cases h₁ : decode_tracking viewingKey with
  | none => simp
  | some t =>
    obtain ⟨viewing_ec, d, z⟩ := t
    cases h₂ : decompress spendingPubKey with
    | none => simp
    | some S =>
      dsimp only
      split <;> simp

theorem computeStealthKey_sound' {stealthAddress ephemeralPubKey viewingKey spendingKey
    key : Bytes}
    (h : computeStealthKey hs kem stealthAddress ephemeralPubKey viewingKey spendingKey =
      some key) :
    ∃ t Q, 0 < t ∧ t < n ∧ key = be 32 (stealth_sk (u256be spendingKey) t) ∧
      mul (u256be key) G = some Q ∧ address hs Q = stealthAddress := by
  unfold computeStealthKey at h
  split at h
  · cases h
  · split at h
    · split at h
      · cases h
      · split at h
        · cases h
        · next t ht =>
          split at h
          · cases h
          · next Q hQ =>
            split at h
            · next haddr =>
              cases h
              refine ⟨t, Q, (H_lt ht).1, (H_lt ht).2, rfl, ?_, haddr⟩
              have hlt : stealth_sk (u256be spendingKey) t < 256 ^ 32 :=
                Nat.lt_trans (stealth_sk_lt _ _) (by decide)
              rw [u256be_be, Nat.mod_eq_of_lt hlt]
              exact hQ
            · cases h
    · cases h

end ERC8441
