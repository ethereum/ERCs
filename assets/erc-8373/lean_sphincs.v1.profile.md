# ERC-8373 profile extension `lean_sphincs.v1` (draft)

Status: draft for the ERC-8373 authors' review. Vectors in §8 (26 cases, 5 controls; digest pinned in §6). Items marked **OPEN** are decisions for the authors.

This extension adds one post-quantum algorithm family, leanSPHINCS, to `pq_key_binding.v1`, and to `pq_key_binding.v2` where a consumer runs that profile. leanSPHINCS is the stateless hash-based scheme of [EIP-8504](https://github.com/ethereum/EIPs/pull/12672): SLH-DSA (FIPS 205) instantiated with Keccak-256 and WOTS+C. It is not a FIPS 205 parameter set, so an SLH-DSA verifier does not verify it, and the core's `algorithm` list does not admit it.

## 1. Scope

A consumer enables this extension in its configuration, next to its profile and `C`. A statement cannot enable it.

It admits leanSPHINCS public keys in binding statements and recovery leaves, and leanSPHINCS signatures in every signature role of *Signature verification*. It changes:
- no content-address rule;
- no cutoff rule;
- no in-force or terminal resolution;
- no step of successor admission.

It adds only the forms and the verification clause below. Where this text and ERC-8373 differ, ERC-8373 governs, except for the members this extension defines.

## 2. Member formats (additions)

| member | form under this extension |
|---|---|
| `algorithm` | additionally, a tag registered in §6 (`leanSPHINCS-v1`) |
| `pq_pubkey` | for a leanSPHINCS `algorithm`: exactly 64 lowercase hexadecimal digits, the 32-byte public key that the pinned module's `decodePublicKey` accepts, laid out `PK.seed` (16 bytes) ‖ `PK.root` (16 bytes) |

- **The order is part of the hashed bytes.** `PK.root ‖ PK.seed` is a different statement. A consumer MUST NOT reorder, re-case or re-encode the key before hashing (*Member formats*).
- **The key is the value EIP-8504 uses.** It is the `verification_key_hash` of an EIP-8504 dependency, which carries the key itself, unhashed.
- **The family name alone is not an identifier.** An `algorithm` naming leanSPHINCS without a registered tag, or with a tag not in §6, is not admitted. It gets the result ERC-8373 gives any `algorithm` it does not admit (but see OPEN Q1 in §5).
- **Recovery leaves** use the same forms. A leaf's `algorithm` and `pq_pubkey` for a leanSPHINCS successor are those above.

## 3. Admission bound (unchanged)

Bound (1) is re-derived by the rule of *Admission*: `2 × max_pk + 1024`. A leanSPHINCS key is 32 bytes, smaller than ML-DSA-87's 2592, so the bound stays at 6208 bytes. Checks (2) to (4) are unchanged.

## 4. Signature verification (additions)

### 4.1 Operation

For a binding whose `algorithm` is a leanSPHINCS tag, every signature under that binding's `pq_pubkey` MUST be verified:
- with the verification function of the parameter set the tag's §6 row pins;
- through EIP-8504's `leansphincs_verify(pk, msg, signature)`, which applies the module's `verify` to the key and the signature, decoded with its `decodePublicKey` and `decodeSignature`;
- with `pk` the 32 bytes of `pq_pubkey` and `msg` the 32-byte message of §4.2.

A signature of the wrong length, one that does not decode, and one that is checked and fails are all `refuted`. The verifier MUST NOT prepend FIPS 205 framing, pass a context string, or use HashSLH-DSA. leanSPHINCS fixes its own message framing, and the empty-context clause of *Mode and message* applies to FIPS 204 and FIPS 205 only.

### 4.2 Message

The message is domain-separated:

`msg = SHA-256(UTF-8("erc8373.lean_sphincs.v1") || 0x00 || m)`

where `m` is the 32 raw bytes that *Signature verification* defines for the role:
- the **direct route**: the recomputed content-address;
- the **terminal-record route**: its domain-separated terminal message;
- the **companion route**: the primary artifact's recomputed content-address;
- the **carrier-bound route**: the recomputed carrier identifier.

The verifier recomputes `m` exactly as ERC-8373 requires, then `msg`. It MUST NOT hash, hex-encode or pad `msg` further.

**Why the tag.** A leanSPHINCS key is meant to sign 32-byte transaction signature hashes (EIP-8504), and leanSPHINCS gives the caller no context string to keep that use apart from this one (CryptoGeekPT). With the tag, no ERC-8373 signature is a signature over a transaction's signature hash, and no transaction signature is an ERC-8373 signature. A separate key for ERC-8373 is not required.

**OPEN Q4.** The tag is hashed with SHA-256, like every other construction in ERC-8373, including the terminal message. Keccak-256 would keep the leanSPHINCS path on one primitive.

**Explicit dependencies.** An ERC-8373 signature is a valid witness for an EIP-8504 dependency that declares `msg` explicitly. Such a dependency authorizes nothing by itself: EIP-8504 (*Explicit Messages Require Authorization Binding*) requires account validation to bind explicit messages to the intended action. The tag ensures that `msg` never equals a transaction's signature hash, which is the message an account approves with a zero `data_hash`. Implementations SHOULD NOT treat an explicit dependency on an ERC-8373 message as an authorization.

### 4.3 Roles, families and chains

- **Roles and keys are unchanged.** Each role takes its key from the authenticated binding the role names (*Roles and keys*), and verifies it under that binding's `algorithm`.
- **A rotation MAY move between families**, from ML-DSA or SLH-DSA to leanSPHINCS and back.
  - Continuity is verified under the predecessor's `algorithm` and key, over the message that algorithm takes: pure mode with an empty context for FIPS 204/205, §4.2 for leanSPHINCS.
  - Possession is verified under the new statement's `algorithm` and key.
  - Both cover the same recomputed content-address.
- **Revocation authorization** is verified under the revoked binding's `algorithm`.
- **Terminal-record authorization** is verified under the `algorithm` of the tip at the record's position.
- **No alternatives.** A verifier MUST NOT try another `algorithm`, tag, parameter set, message form (with or without the tag), byte order or key until one verifies. This holds across families as it does within one.
- **The binding chain is family-agnostic.** Linear succession, activation boundaries, revocation, terminality, transfers and finality are unchanged, and positions keep their `chainId`.
- **Chain binding.** An ERC-8373 signature carries no chain id: its anchor binds it to a chain, and §4.2 keeps it from being a transaction signature on any chain. **OPEN Q5:** confirm this is the chain binding the authors want stated.

## 5. Keys across families, recovery and reactivation

- **Comparisons are on raw key bytes.** Wherever ERC-8373 compares PQ keys, it compares the raw `pq_pubkey` bytes, whatever the `algorithm`. Today that is recovery check (7)(i).
  - SLH-DSA-SHA2/SHAKE-128s/128f public keys are also 32 bytes, laid out `PK.seed ‖ PK.root`. An SLH-DSA-128 key and a leanSPHINCS key with the same bytes are therefore the same key for these checks: equal bytes mean the same seed material was reused across families.
- **Recovery.** A fleet `seed_epoch_rotation` MAY recover an identity to a leanSPHINCS key.
  - Its leaf commits to the leanSPHINCS `algorithm` and `pq_pubkey`.
  - (7)(h) compares them with `b`'s.
  - (7)(i) refuses a successor whose key bytes equal the predecessor's, including across families.
- **Restoring a key is not reactivating it.** leanSPHINCS is stateless, so restoring the *current* key from a backup is normal use and changes nothing here.
  - Restoring a *superseded* key gives no authority: a superseded binding never governs again (no fallback to a predecessor).
  - **OPEN Q2 (core follow-up):** a successor's `pq_pubkey` MUST differ, as raw bytes and whatever the `algorithm`, from the `pq_pubkey` of every binding in the identity's admitted chain, on every admission path; otherwise `refuted`. That would extend (7)(i), which compares with the predecessor only and covers only the recovery path. Until then, binding a superseded key again as a new successor is a known limit.
- **Terminal records under a leanSPHINCS tip.**
  - A `terminal_owner` MUST be signed by the tip's leanSPHINCS key over §4.2's `msg`, with `m` the terminal message.
  - A `terminal_incident` is signed the same way, or is classical-only, as *Signer of a terminal record* allows.
  - A record whose leanSPHINCS signature fails is `refuted`, and is never re-judged as classical-only.
- **OPEN Q1, a consumer without this extension (core follow-up).** ERC-8373 refutes an `algorithm` it does not admit. A rotation from a compromised ML-DSA key to leanSPHINCS would then be refuted by such a consumer, which would keep the compromised key in force. Proposal:
  - When a successor's continuity signature verifies under the predecessor's `algorithm`, but the consumer does not implement the successor's `algorithm`, the result is `unverifiable` with reason `algorithm_unsupported`. The rotation is held like a rotation whose ownership is not established: it is recorded in the held rotations, admission step (2)(c) refuses later successors, and rule 5 makes artifacts at or after it unverifiable.
  - Only the predecessor key's holder can create such a hold, because continuity is checked first.
  - Re-judging the rotation once the consumer implements the extension releases the hold.

## 6. Parameter-set registry

| tag | parameter set | pinned sources | status |
|---|---|---|---|
| `leanSPHINCS-v1` | the single set of the pinned module: SLH-DSA with Keccak-256 and WOTS+C; 32-byte key `PK.seed ‖ PK.root`; at most 2^30 signatures per key; a constant 515 Keccak-f[1600] permutations per verification | specification: ethereum/EthLib `Cryptography/Sphincs` at `c4474ed422d83b6b735ef802ee43960abe1b788f`; implementation: leanEthereum/leanVM `lean_sphincs` at `92a97c919b2f2d6fe09853090b6b23f781ecec07`; vectors: `lean_sphincs.v1.vectors.json`, SHA-256 `1441e563de912671a1e666601bf803ff60e85f307bf4c57d2e1969fb1a1bc4b7` | tracking a draft: the same set as EIP-8504's `LEANSPHINCS_SCHEME` (0x10) at those commits, which EIP-8504 marks as provisional |

- **Admission of a row.** A row is admitted only when it pins three things: the specification by commit, an implementation by commit, and the vectors by digest.
- **Rows are never edited in place.** A change to a parameter, to the signature size, or to the behaviour of either pinned commit is a new tag. If EIP-8504 fixes a different set before Last Call, that set is `leanSPHINCS-v2`, and a holder moves to it by a rotation (§4.3).
- **Declining a draft row.** A consumer MAY decline to enable a row whose status is "tracking a draft".
- **OPEN Q3:** a short versioned tag, as here, or a descriptive one (`leanSPHINCS-KECCAK-N16-L30`). A short tag is proposed because EIP-8504's provisional parameters may change under the same EIP number, and only a row of pinned commits says exactly what a tag means.

## 7. Security considerations

- **Signing capacity.** A `leanSPHINCS-v1` key signs at most 2^30 messages, counting every use: transactions, attestations and ERC-8373 signatures. ERC-8373 needs a handful per key. A deployment that also signs at a high rate with the same key budgets for both. EIP-8504 likewise asks such accounts to support rotation.
- **Parameter set and migration.** A leanSPHINCS key generated under one parameter set is not the key that a migration under another set installs. A binding commits to the key an account migration installs (for example through EIP-8298 adoption profiles) only if the binding's row and the migration use the same parameter set (CryptoGeekPT).
- **Cross-protocol signatures.** §4.2 closes this for leanSPHINCS. The same question applies in principle to an ML-DSA or SLH-DSA key reused outside ERC-8373, because ERC-8373 uses an empty context; that belongs to the core, not to this extension.
- **Implementation diversity.** Both pinned implementations (Lean, and Rust matching it byte for byte) come from one effort. Before the row's status changes from "tracking a draft", at least one verifier written independently against the specification should reproduce the vectors.
- **Cost on chain.** Verification is a constant 515 Keccak-f[1600] permutations plus one SHA-256 (§4.2). A signature is about 7.7 KB (provisional in EIP-8504).

## 8. Vectors

Files: `lean_sphincs.v1.vectors.json` (26 cases, 5 controls, with the identities of their producers),
`lean_sphincs.v1.verify-results.json` (recorded results of real leanSPHINCS verifiers), `check_lean_sphincs.mjs`,
`mutants_check_lean_sphincs.py` and `oracle_binding_negatives.py`. The keys and leanSPHINCS signatures were produced
with the pinned leanVM `lean_sphincs` crate through a small wrapper, whose source hash the file records; the ML-DSA-65
and SLH-DSA-SHA2-128s signatures with `@noble/post-quantum` 0.7.1. The checker recomputes every content-address,
message and role key from the statements and verifies ML-DSA-65 and SLH-DSA-SHA2-128s itself. leanSPHINCS results come
from the recorded results, each bound to its exact inputs (public key, message, SHA-256 and length of the signature)
and to the verifier revisions that returned it; a check without a result is NOT RUN and fails the run. Every refuted
case names the check it kills.

- **Valid:** genesis possession (direct route); rotations ML-DSA-65 → `leanSPHINCS-v1`, `leanSPHINCS-v1` →
  `leanSPHINCS-v1` and `leanSPHINCS-v1` → SLH-DSA-SHA2-128s; revocation authorization; a companion; a
  `terminal_owner` signed by a leanSPHINCS tip.
- **Refuted, message:** the bare content-address signed without the tag; the tag without the `0x00` separator; the
  terminal route without the §4.2 tag. Each has a control showing the signature is genuine over what it signed.
- **Verifier-side message failures (mutants, not signatures).** leanSPHINCS signs exactly 32 bytes and takes no
  context, so a signature over `msg` as 64-character hex text, over FIPS 205 framing or with a context string cannot
  exist. What can go wrong is a verifier that derives the 32 bytes differently, so each derivation is a mutant of the
  checker. Each is killed on a verdict: the pinned leanVM crate returned `false` for the message it derives, over
  every leanSPHINCS check in the vectors, so the valid cases flip to refused (the results file records those 45 runs).
- **Refuted, key and form:** `PK.root ‖ PK.seed` swapped (mutant); a `pq_pubkey` of 63 or 65 digits, or in uppercase;
  the family name without a tag; an unregistered tag; a signature one byte short or one byte long; a signature under
  another parameter set (an SLH-DSA-SHA2-128s signature in a `leanSPHINCS-v1` binding).
- **Refuted, cross-family:** continuity verified under the new statement's algorithm (mutant); a verifier that tries
  every family (mutant, killed by the other-parameter-set case).
- **Mutation accounting.** Seventeen mutants, each classified by what caught it. Sixteen are killed on a verdict: a
  case that should be accepted is refused, or the reverse, on a real verifier result; a refused case that stays
  refused never counts as a kill. The seventeenth removes the checker's signature-length check; the leanSPHINCS
  decoder still refuses those signatures, so it is kept as defence in depth and must stay refused, but it does not
  isolate the length check's own contribution.
  Four mutants killed on a verdict (the tag, the separator, tagged-and-untagged, `PK.root ‖ PK.seed`) also ask
  for 43 leanSPHINCS results nobody recorded (40 distinct inputs). They do not change a kill; the mutation check
  reports them as NOT RUN rather than leave them out.
- **Not covered yet:** a fleet recovery to a leanSPHINCS key; a recovery to a leanSPHINCS key equal to an
  SLH-DSA-128 predecessor's bytes; admission at 6208 and 6209 bytes; Q1, Q2 and the chain binding.
- **Note on shared tails.** Signatures under one key share a long common tail, the top tree's authentication path.
  This is expected of SPHINCS-type schemes and is not a leak.
- **Vectors digest (§6):** `1441e563de912671a1e666601bf803ff60e85f307bf4c57d2e1969fb1a1bc4b7`, the SHA-256 of `lean_sphincs.v1.vectors.json`. Pinned after a second
  implementation, EthLib's Python bindings at the pinned commit, regenerated every key, signature and verify result byte
  for byte; `lean_sphincs.v1.verify-results.json` names both verifiers on every result.

## References

- EIP-8504, *Proof frames for leanSPHINCS signatures* (ethereum/EIPs#12672 at `96da3c17`): *leanSPHINCS*, `leansphincs_verify`, *Explicit Messages Require Authorization Binding*, *Signatures per Key*.
- ethereum/EthLib `EthLib/Cryptography/Exports/Sphincs.lean` and `EthLib/Cryptography/Proofs/Sphincs/` at `c4474ed4`.
- leanEthereum/leanVM README: the leanSPHINCS parameters are "not the definitive parameter set".
- FIPS 205: an SLH-DSA public key is `PK.seed ‖ PK.root`; n = 16, so 32 bytes, for the 128s/128f sets.
