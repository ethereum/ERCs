import ERC8441.Proof.Model

/-!
# The scanner and the methods on the sender's announcement
-/

namespace ERC8441

variable {hs : Hashes} {kem : Kem}

/-- What a sender that returns an announcement has computed. -/
theorem sender_eq_some {«meta» esk m : Bytes} {a : Announcement}
    (h : sender hs kem «meta» esk m = some a) :
    ∃ ma S V E ss_ec,
      decode_meta «meta» = some ma ∧ decompress ma.spending_pk = some S ∧
      decompress ma.viewing_pk_ec = some V ∧ mul (u256be esk) G = some E ∧
      ecdh_x (u256be esk) V = some ss_ec ∧
      a.schemeId = 3 ∧ a.ephemeralPubKey = compress E ++ (kem.Encaps_internal ma.ek m).1 ∧
      a.metadata = view_tag hs (hybrid_combine hs DS ss_ec (kem.Encaps_internal ma.ek m).2
        (compress E) (kem.Encaps_internal ma.ek m).1 ma.viewing_pk_ec ma.ek) ∧
      stealth_address hs S (hybrid_combine hs DS ss_ec (kem.Encaps_internal ma.ek m).2
        (compress E) (kem.Encaps_internal ma.ek m).1 ma.viewing_pk_ec ma.ek) =
        some a.stealthAddress := by
  unfold sender at h
  split at h
  · cases h
  · next ma hma =>
    split at h
    · split at h
      · next S V E hS hV hE =>
        split at h
        · cases h
        · next ss_ec hec =>
          dsimp only at h
          cases hres : stealth_address hs S (hybrid_combine hs DS ss_ec (kem.Encaps_internal ma.ek m).2
              (compress E) (kem.Encaps_internal ma.ek m).1 ma.viewing_pk_ec ma.ek) with
          | none =>
            rw [hres] at h
            cases h
          | some addr =>
            rw [hres] at h
            cases h
            exact ⟨ma, S, V, E, ss_ec, hma, hS, hV, hE, hec, rfl, rfl, rfl, hres⟩
      · cases h
    · cases h

/-- What a scanner that binds holds. -/
theorem bind_scanner_eq_some {tracking_key «meta» : Bytes} {k : ScannerKeys}
    (h : bind_scanner kem tracking_key «meta» = some k) :
    ∃ d z ma V,
      decode_tracking tracking_key = some (k.viewing_ec, d, z) ∧ decode_meta «meta» = some ma ∧
      decompress ma.spending_pk = some k.spending_pk ∧ mul k.viewing_ec G = some V ∧
      compress V = ma.viewing_pk_ec ∧ (kem.KeyGen_internal d z).1 = ma.ek ∧
      k.dk = (kem.KeyGen_internal d z).2 ∧ k.viewing_pk_ec = ma.viewing_pk_ec ∧ k.ek = ma.ek := by
  unfold bind_scanner at h
  split at h
  · next viewing_ec d z ma htr hma =>
    split at h
    · next S V hS hV =>
      split at h
      · next hc =>
        cases h
        exact ⟨d, z, ma, V, htr, hma, hS, hV, hc.1, hc.2, rfl, rfl, rfl⟩
      · cases h
    · cases h
  · cases h

/-! ## The combiner's inputs in a payment -/

theorem ecdh_x_length {k : Nat} {P : Nat × Nat} {x : Bytes} (h : ecdh_x k P = some x) :
    x.length = 32 := by
  obtain ⟨Q, _, rfl⟩ := Option.map_eq_some_iff.mp h
  exact be_length 32 Q.1

theorem sender_combiner_input' {«meta» esk m : Bytes} {a : Announcement} {ma : MetaAddress}
    (hsend : sender hs kem «meta» esk m = some a) (hma : decode_meta «meta» = some ma)
    (hct : (kem.Encaps_internal ma.ek m).1.length = ctLength)
    (hss : (kem.Encaps_internal ma.ek m).2.length = kemSecretLength) :
    ∃ i : CombinerInput, i.WellFormed ∧ i.viewing_pk_ec = ma.viewing_pk_ec ∧ i.ek = ma.ek ∧
      a.ephemeralPubKey = i.epk ++ i.ct ∧ a.metadata = view_tag hs (i.ss hs) := by
  obtain ⟨ma', _, _, E, ss_ec, hma', _, _, _, hec, _, hepkct, hmd, _⟩ := sender_eq_some hsend
  have hmm : ma' = ma := Option.some.inj (hma'.symm.trans hma)
  subst hmm
  obtain ⟨_, _, hv, hek, _⟩ := (decode_meta_eq_some_iff' «meta» ma').1 hma
  exact ⟨⟨ss_ec, _, compress E, _, ma'.viewing_pk_ec, ma'.ek⟩,
    ⟨ecdh_x_length hec, hss, compress_length E, hct, hv, hek⟩, rfl, rfl, hepkct, hmd⟩

theorem payment_secret_combiner_input' {«meta» tracking_key ephemeralPubKey ss : Bytes}
    {k : ScannerKeys} (hbind : bind_scanner kem tracking_key «meta» = some k)
    (hlen : ephemeralPubKey.length = ephemeralPubKeyLength)
    (hss : (kem.Decaps_internal k.dk
      (slice ephemeralPubKey pointLength ephemeralPubKeyLength)).length = kemSecretLength)
    (h : payment_secret hs kem k.viewing_ec k.dk k.viewing_pk_ec k.ek ephemeralPubKey = some ss) :
    ∃ i : CombinerInput, i.WellFormed ∧ i.viewing_pk_ec = k.viewing_pk_ec ∧ i.ek = k.ek ∧
      ephemeralPubKey = i.epk ++ i.ct ∧ ss = i.ss hs := by
  obtain ⟨_, _, ma, _, _, hma, _, _, _, _, _, hkv, hke⟩ := bind_scanner_eq_some hbind
  obtain ⟨_, _, hv, hek, _⟩ := (decode_meta_eq_some_iff' «meta» ma).1 hma
  unfold payment_secret at h
  dsimp only at h
  split at h
  · cases h
  · split at h
    · cases h
    · next ss_ec hec =>
      cases h
      have hpl := ephemeralPubKeyLength_eq_add
      refine ⟨⟨ss_ec, _, slice ephemeralPubKey 0 pointLength,
        slice ephemeralPubKey pointLength ephemeralPubKeyLength, k.viewing_pk_ec, k.ek⟩,
        ⟨ecdh_x_length hec, hss, slice_length (by omega), slice_length (by omega),
          by rw [hkv]; exact hv, by rw [hke]; exact hek⟩, rfl, rfl, ?_, rfl⟩
      dsimp only
      rw [slice_append_slice _ (by decide) (by decide), ← hlen, slice_zero_length]

/-- The sender's payment secret is the scanner's, and it gives the announced view tag and
address. -/
theorem payment_secret_sender {«meta» esk m tracking_key : Bytes} {a : Announcement}
    {k : ScannerKeys}
    (hsend : sender hs kem «meta» esk m = some a)
    (hbind : bind_scanner kem tracking_key «meta» = some k)
    (hct : (kem.Encaps_internal k.ek m).1.length = ctLength)
    (hdec : kem.Decaps_internal k.dk (kem.Encaps_internal k.ek m).1 =
      (kem.Encaps_internal k.ek m).2)
    (hepk : (decompress (slice a.ephemeralPubKey 0 pointLength)).isSome)
    (hecdh : ∀ E V, decompress (slice a.ephemeralPubKey 0 pointLength) = some E →
      decompress k.viewing_pk_ec = some V → ecdh_x k.viewing_ec E = ecdh_x (u256be esk) V) :
    a.schemeId = 3 ∧ a.ephemeralPubKey.length = ephemeralPubKeyLength ∧
      ∃ ss, payment_secret hs kem k.viewing_ec k.dk k.viewing_pk_ec k.ek a.ephemeralPubKey =
          some ss ∧
        a.metadata = view_tag hs ss ∧ stealth_address hs k.spending_pk ss = some a.stealthAddress := by
  obtain ⟨ma, S, V, E, ss_ec, hma, hS, hV, _, hec, h3, hepkct, hmd, haddr⟩ := sender_eq_some hsend
  obtain ⟨d, z, ma', V', htr, hma', hS', hV', hcV, hek, hdk, hkv, hke⟩ :=
    bind_scanner_eq_some hbind
  have hmm : ma' = ma := Option.some.inj (hma'.symm.trans hma)
  subst hmm
  have hSS : k.spending_pk = S := Option.some.inj (hS'.symm.trans hS)
  rw [hke] at hct hdec
  have hslice₁ : slice a.ephemeralPubKey 0 pointLength = compress E := by
    rw [hepkct]
    exact slice_append_left _ _ (compress_length E).symm
  have hslice₂ : slice a.ephemeralPubKey pointLength ephemeralPubKeyLength =
      (kem.Encaps_internal ma'.ek m).1 := by
    rw [hepkct]
    exact slice_append_right _ _ (compress_length E).symm (by rw [compress_length, hct]; rfl)
  have hlen : a.ephemeralPubKey.length = ephemeralPubKeyLength := by
    rw [hepkct, List.length_append, compress_length, hct]
    rfl
  rw [hslice₁] at hepk hecdh
  obtain ⟨E', hE'⟩ := Option.isSome_iff_exists.mp hepk
  have hx : ecdh_x k.viewing_ec E' = some ss_ec := by
    rw [hecdh E' V hE' (by rw [hkv]; exact hV)]
    exact hec
  refine ⟨h3, hlen, _, ?_, hmd, by rw [hSS]; exact haddr⟩
  simp only [payment_secret, hslice₁, hslice₂, hE', hx, hdec, hkv, hke]

theorem scan_sender' {«meta» esk m tracking_key : Bytes} {a : Announcement} {k : ScannerKeys}
    (hH : hs.WellFormed)
    (hsend : sender hs kem «meta» esk m = some a)
    (hbind : bind_scanner kem tracking_key «meta» = some k)
    (hct : (kem.Encaps_internal k.ek m).1.length = ctLength)
    (hdec : kem.Decaps_internal k.dk (kem.Encaps_internal k.ek m).1 =
      (kem.Encaps_internal k.ek m).2)
    (hepk : (decompress (slice a.ephemeralPubKey 0 pointLength)).isSome)
    (hecdh : ∀ E V, decompress (slice a.ephemeralPubKey 0 pointLength) = some E →
      decompress k.viewing_pk_ec = some V → ecdh_x k.viewing_ec E = ecdh_x (u256be esk) V) :
    ∃ ss, scan hs kem k a = .found ss := by
  obtain ⟨h3, hlen, ss, hps, hmd, haddr⟩ :=
    payment_secret_sender hsend hbind hct hdec hepk hecdh
  have hvt := view_tag_length hH ss
  refine ⟨ss, (scan_eq_found_iff' k a ss).2 ⟨h3, hlen, ?_, hps, ?_, haddr⟩⟩
  · intro hm
    rw [hmd] at hm
    rw [hm] at hvt
    cases hvt
  · rw [hmd]
    have := slice_zero_length (view_tag hs ss)
    rw [hvt] at this
    exact this.symm

theorem checkStealthAddress_sender' {«meta» esk m tracking_key : Bytes} {a : Announcement}
    {k : ScannerKeys}
    (hsend : sender hs kem «meta» esk m = some a)
    (hbind : bind_scanner kem tracking_key «meta» = some k)
    (hct : (kem.Encaps_internal k.ek m).1.length = ctLength)
    (hdec : kem.Decaps_internal k.dk (kem.Encaps_internal k.ek m).1 =
      (kem.Encaps_internal k.ek m).2)
    (hepk : (decompress (slice a.ephemeralPubKey 0 pointLength)).isSome)
    (hecdh : ∀ E V, decompress (slice a.ephemeralPubKey 0 pointLength) = some E →
      decompress k.viewing_pk_ec = some V → ecdh_x k.viewing_ec E = ecdh_x (u256be esk) V) :
    checkStealthAddress hs kem a.stealthAddress a.ephemeralPubKey tracking_key
      (slice «meta» 0 pointLength) = some true := by
  obtain ⟨_, hlen, ss, hps, _, haddr⟩ := payment_secret_sender hsend hbind hct hdec hepk hecdh
  obtain ⟨d, z, ma, V, htr, hma, hS, hV, hcV, hek, hdk, hkv, hke⟩ := bind_scanner_eq_some hbind
  have hsp : slice «meta» 0 pointLength = ma.spending_pk := by
    obtain ⟨hm, h₁, _⟩ := (decode_meta_eq_some_iff' «meta» ma).1 hma
    rw [hm, List.append_assoc]
    exact slice_append_left _ _ h₁.symm
  have hms : method_secret hs kem k.viewing_ec d z a.ephemeralPubKey = some ss := by
    simp only [method_secret, hlen, ↓reduceIte, hV]
    rw [← hdk, hcV, hek, ← hkv, ← hke]
    exact hps
  simp only [checkStealthAddress, htr, hsp, hS, hms, haddr, decide_true]

theorem computeStealthKey_sender' {«meta» esk m tracking_key spendingKey : Bytes}
    {a : Announcement} {k : ScannerKeys}
    (hsend : sender hs kem «meta» esk m = some a)
    (hbind : bind_scanner kem tracking_key «meta» = some k)
    (hct : (kem.Encaps_internal k.ek m).1.length = ctLength)
    (hdec : kem.Decaps_internal k.dk (kem.Encaps_internal k.ek m).1 =
      (kem.Encaps_internal k.ek m).2)
    (hepk : (decompress (slice a.ephemeralPubKey 0 pointLength)).isSome)
    (hecdh : ∀ E V, decompress (slice a.ephemeralPubKey 0 pointLength) = some E →
      decompress k.viewing_pk_ec = some V → ecdh_x k.viewing_ec E = ecdh_x (u256be esk) V)
    (hsk : spendingKey.length = 32 ∧ scalar_valid (u256be spendingKey))
    (hkey : ∀ t, mul (stealth_sk (u256be spendingKey) t) G = stealth_pk k.spending_pk t) :
    ∃ key, computeStealthKey hs kem a.stealthAddress a.ephemeralPubKey tracking_key spendingKey =
      some key := by
  obtain ⟨_, hlen, ss, hps, _, haddr⟩ := payment_secret_sender hsend hbind hct hdec hepk hecdh
  obtain ⟨d, z, ma, V, htr, hma, hS, hV, hcV, hek, hdk, hkv, hke⟩ := bind_scanner_eq_some hbind
  obtain ⟨t, Q, ht, hQ, hadr⟩ := stealth_address_eq_some haddr
  have hms : method_secret hs kem k.viewing_ec d z a.ephemeralPubKey = some ss := by
    simp only [method_secret, hlen, ↓reduceIte, hV]
    rw [← hdk, hcV, hek, ← hkv, ← hke]
    exact hps
  refine ⟨be 32 (stealth_sk (u256be spendingKey) t), ?_⟩
  simp only [computeStealthKey, htr, hms, ht, hkey t, hQ, hadr, ↓reduceIte]
  split
  · rfl
  · next hc => exact absurd hsk hc

end ERC8441
