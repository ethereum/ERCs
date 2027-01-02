# ERC-8373 on-chain consumer

A Solidity implementation of the consumer half of the verification procedure: read the artifact's
anchor time from a substrate, resolve the in-force binding from the anchored chain, apply the cutoff
rule, and delegate the PQ companion check.

The other files in this directory are the conformance assets. This is a consumer that reproduces
them.

## Layout

| File | What it is |
|------|------------|
| `src/IPQKeyBindingConsumer.sol` | The consumer interface, the anchor-substrate and companion-verifier interfaces, and four enums |
| `src/PQCutoffEnforcer.sol` | Reference enforcer |
| `src/TerminalRecord.sol` | Builds an `agent_terminal` record's JCS bytes and the message its authorization signs |
| `src/PQCutoffEnforcerV2.sol` | The same enforcer under `pq_key_binding.v2`: `C_eff = min(C, H)` with the holder date, and resolution as of the artifact's anchor time |
| `test/AsOfVectors.t.sol` | Drives the v2 enforcer with `pq-key-binding-v2.revocation-asof-vectors.json` and `pq-key-binding-v2.revocation-order-vectors.json` |
| `test/CutoffVectors.t.sol` | Drives the enforcer with `pq-key-binding-v1.cutoff-vectors.json` |
| `test/HolderDateVectors.t.sol` | Drives both profiles with `pq-key-binding-v2.holder-cutoff-vectors.json` and `pq-key-binding-v1.holder-cutoff-ignored-vectors.json` |
| `test/PQCutoffEnforcer.t.sol` | Unit tests for the rule, the chain, and access control |
| `test/TerminalResolutionVectors.t.sol` | Drives the enforcer with `pq-key-binding-v1.terminal-resolution-vectors.json` and the resolution cases of `pq-key-binding-v1.terminal-signer-vectors.json` |
| `test/TerminalPathsVectors.t.sol` | Drives it with `pq-key-binding-v1.terminal-message-vectors.json` and the in-scope cases of `pq-key-binding-v1.successor-paths-vectors.json`, and counts the terminal-transfer cases |
| `test/VectorChain.sol` | Reads a case's declared chain without flattening its four shapes |

## Testing

```
forge test
```

Reproduces all 53 published v1 cutoff cases on four fields: `decision`, `evidence`,
`resolution_reason` and `rule`. The runner builds each case's own chain, including the ones that
declare an unavailable chain, an empty chain, an un-anchored binding, a delayed activation, their own consumer cutoff or further revocations. A
declared state the enforcer cannot be driven into fails the suite rather than being skipped.

The holder date is a separate contract, so a v1 deployment stays frozen: `PQCutoffEnforcer` stores
`holder_cutoff` and never reads it, and `PQCutoffEnforcerV2` applies it. Both reproduce the holder-date
files `cutoff_enforce.py` runs, on the four fields plus `resolved`, `C`, `H` and `C_eff`. The six v2
cases with a non-integer `holder_cutoff` are not run, since on-chain the member is a `uint64` and that
shape cannot be presented; the test pins that count.

`PQCutoffEnforcerV2` also resolves each artifact against the chain as it stood at its anchor time, so
a malformation reaches only artifacts anchored at or after the statement that creates it. It
reproduces all 30 as-of cases and all 6 revocation-order cases on the four fields plus `resolved`.
`unverifiable_reason` is not compared: on-chain every malformation is `ChainMalformed`.

Terminal records are anchored here, by `recordTerminal`, so the contract is deployed on the chain of
the identity's registry and its record array is the identity's terminal history. A record needs the
tip's PQ signature over the domain-separated message, a classical-only record is refuted, and an
applying `terminal_owner` or `terminal_incident` ends authority from its anchor time, ties included.
The history is complete only for anchor times strictly before the current block. Each vector test
skips a case by a named rule and pins the counts:

| File | Cases | Run | Skipped because |
|------|------:|----:|-----------------|
| terminal-resolution | 63 | 37 | a fleet recovery lifts an incident (16); a held rotation (8); the chain's timestamp rule is a deployment property (2) |
| terminal-signer | 23 | 5 | a transfer of the identity (14); a fleet recovery route (4) |
| terminal-message | 7 | 7 | none. Two malformed records cannot be presented, since the contract builds the record; their signatures are refuted |
| terminal-transfer | 13 | 0 | a transfer of the identity (13) |
| successor-paths | 62 | 4 | a transfer of the identity (35); anchor finality (12); a held rotation (7); an ownership other than the fixed owner (4) |

Fleet recovery, transfers of the identity and held rotations are not implemented. The owner is
`classicalAddress`, fixed at deployment, so an incident never lifts and no rotation is ever held.

The tip a record must name is the last binding registered here. A successor anchored before the
record but registered after it is still admitted, and the record keeps its effect. Refuting the record
then, as the spec would, is not safe here: the contract does not check PQ continuity, so a classical
key could undo a PQ-signed retirement with an earlier unauthorized rotation.

## Design notes

Four enums rather than one verdict, because the ERC requires an unverifiable to carry a reason and
requires that reason to be a closed enumeration on-chain. `PQEvidence` says what could be
established, `PQDecision` is a projection of that plus the cutoff, `PQReason` says how the chain
resolved, and `PQRule` says which limb of the cutoff rule fired. The zero value of each is the safe
one, so an uninitialised or unread path degrades to a refusal that establishes nothing.

`pre_baseline` and ended authority are separate values on purpose. They are opposite answers, and
collapsing them admits artifacts whose authority was deliberately ended.

An un-anchored binding is admitted into the chain and then never allowed to govern, rather than
rejected at registration. Rejecting reads as stricter and is weaker: a binding that cannot enter the
chain cannot be reported either, and the ERC asks for an unreadable anchor to surface as
unverifiable with a reason.

## Safety

Experimental software, provided as is. Not audited. Written to pin the semantics of the rule
readably rather than to be gas-efficient or production-ready. The PQ side of proof-of-possession is
not verifiable in the EVM today and is delegated, not assumed. Include your own tests and get an
audit before relying on any of it.

## Canonicalization facet (`pq_key_binding.v1/canonicalization`)

| File | What it is |
|------|------------|
| `pq-key-binding-v1.canonicalization.json` | The facet's two admission bounds (member name 64 escaped bytes, statement 6208 bytes) and their derivation |
| `pq-key-binding-v1.canonicalization-vectors.json` | 34 cases: the six published statements (including a per-agent statement with a nested subject), an ML-DSA-87-sized binding, each bound at exactly the limit and one past it, unsupported shapes (booleans, null, decimals, arrays, top-level arrays, nesting deeper than one level) kept separate from non-canonical inputs (whitespace, member order, lone surrogates, integers at ±2^53), and nested-member cases |
| `canonicalization_check.py` | Stdlib admission check that reproduces the vectors |

```
python3 canonicalization_check.py pq-key-binding-v1.canonicalization.json pq-key-binding-v1.canonicalization-vectors.json
```

An independent on-chain anchor enforces the size bound at admission and proves canonical-form violations by a one-segment fraud proof. It is not part of these assets.


## Member formats (`pq_key_binding.v1/member-formats`, decision D3, pending)

| File | What it is |
|------|------------|
| `pq-key-binding-v1.member-format-vectors.json` | The published statements, unchanged (admitted), and one case per rule with one member of a published statement changed: address prefix and length, x-only case and prefix, a compressed key, `pq_pubkey` case, prefix and length for its `algorithm`, an unknown `algorithm`, string times, a negative `rotation_index`, content-address case and prefix, and missing required members. A lowercase address and an unknown member are admitted |
| `member_format_check.py` | Checks each case; `--corpus FILE …` also checks every statement found in the given files |
| `gen_member_format_vectors.py` | Regenerates the vectors from the published statements (deterministic) |
| `mutants_member_format_check.py` | Mutation check: 18 mutants, each weakening one rule; the vectors must fail for every one |

```
python3 member_format_check.py pq-key-binding-v1.member-format-vectors.json --corpus $(ls *.json | grep -v member-format)
python3 mutants_member_format_check.py
```

## Signature fixtures (`pq_key_binding.v1/signatures`)

| File | What it is |
|------|------------|
| `pq-key-binding-v1.signature-vectors.json` | The exact bytes of the published signatures: the genesis binding's possession signature, rotation continuity and possession, and the revocation authorization (SLH-DSA-SHA2-192s, direct route), one live ML-DSA-65 binding signed through a Nostr carrier (carrier-bound route), and one real companion: an ML-DSA-65 signature by the in-force key of a published binding (BotENS, agent 8, key_epoch 1; anchor on Base Sepolia, a testnet) over the 32 raw bytes of a Nostr event id (companion route, `by` = `in_force_binding`; the case's `anchor` field (root, leaf, proof, tx) is informative here: `check_signatures.mjs` resolves the key from the authenticated binding named by `in_force_content_address` and does not fold the proof, the same trust it gives every other role's binding; in-force resolution at the anchor time is the cutoff checker's job). Each case carries negative controls: wrong context, pre-hash SHA-512 and SHA-256, the message as a hex string, wrong message, wrong key, mutated signature, and for the carrier case the direct route and a tampered carrier |
| `check_signatures.mjs` | Recomputes each message from the statement, the carrier, or (companion) the artifact, resolves each key from the authenticated bindings by its `by` role (never from the envelope), then checks the signature and every control under one contract: pure mode, empty context, message = the 32 raw bytes |
| `negative_cases` (in the vectors) | One case per rule of the Signature verification subsection. Synthetic signatures made with public-seed **test keys** under each forbidden variant (pre-hash SHA-512, context `ERC-8373`, hex-string message, internal operation), each with a pure control signature that must verify; and fixture cases with one field overridden: envelope key that is not the role's key, role swap, unknown role, revoked binding unavailable (`unverifiable`), declared message ignored, supplied event id not read, detached digest instead of content, carrier signed by another key, altered BIP-340 signature; and for the companion: envelope key that is not the in-force key, in-force binding unavailable (`unverifiable`), declared message ignored, tampered artifact |
| `gen_signature_negatives.mjs` | Regenerates `bindings`, the `by` labels and `negative_cases` (the synthetic signatures are randomized, so regenerated bytes differ; any regeneration must still reproduce) |
| `mutants_check_signatures.py` | Mutation check: 17 mutants, each weakening one rule (searching across modes, trusting the declared message or the envelope key, skipping the carrier checks, signing a companion's hex text, …); the suite must fail for every one |

```
npm install --no-save @noble/post-quantum@0.7.1
node check_signatures.mjs pq-key-binding-v1.signature-vectors.json
python3 mutants_check_signatures.py
```

The source records are unchanged; this file only collects their bytes. It backs the Signature verification subsection of the Specification (decision D2, pending all authors' confirmation), which lists it as that facet's normative file.

## Which files are normative

The ERC's Test Cases section lists the normative file per facet and governs. For convenience:

| Facet | Normative file | Notes |
|---|---|---|
| Binding statement | `pq-key-binding-v0.vectors.json` | No v1 exists. The v0 prefix is the profile it was published under, not a superseded set |
| Cutoff enforcement | `pq-key-binding-v1.cutoff-vectors.json` | Supersedes `pq-key-binding-v0.cutoff-vectors.json`, which is kept unchanged as the frozen base the v1 profile refines and is not a second target |
| Holder date (v2 profile) | `pq-key-binding-v2.holder-cutoff-vectors.json` (+ `pq-key-binding-v1.holder-cutoff-ignored-vectors.json`) | `pq_key_binding.v2`. v1 stays frozen as published: the v1 control file checks that a v1 enforcer decides on `C` alone whatever `holder_cutoff` a binding declares. The fixed consumer cutoff `C` and the optional `holder_cutoff`: `C_eff = min(C, H)`, where each statement anchored strictly before the artifact contributes D = max(S, A) (candidate 2026-12-05), a rotation that tries to move the date later, route independence, and a revoked binding's holder date staying applicable (rotation and ordinary revocation never relax it); each vector has a control. Expected outputs were written from the text, and each guard has a vector that fails if it is removed. |
| Profile fail-closed | `pq-key-binding.unknown-profile-vectors.json` | A profile the enforcer does not implement, or a string that names none (whitespace or `/` only), is refused with evidence `unverifiable` (`unknown_enforcement_profile`), never decided as v1; names match exactly. Under v2 a `holder_cutoff` that is present in a statement anchored before the artifact and is not a strict integer (`true`, `false`, a float, a string, `null`) makes the evidence `unverifiable` (`malformed_holder_cutoff`, v2 vectors 8); a malformed value in a later statement changes nothing for an earlier artifact (v2 vectors 9, non-retroactivity); v1 keeps it opaque. Evidence stays in the tri-state. |
| Rotation | `pq-key-binding-v1.rotation-vectors.json` (+ `pq-key-binding-v0.rotation.json`) | Supersedes `pq-key-binding-v0.rotation-vectors.json`, kept unchanged |
| Revocation | `pq-key-binding-v1.revocation-vectors.json` (+ `pq-key-binding-v0.revocation.json`) | Supersedes `pq-key-binding-v0.revocation-vectors.json`, kept unchanged |
| Revocation order (v2 profile) | `pq-key-binding-v2.revocation-order-vectors.json` | A revocation anchored before the binding's activation boundary (R < B) makes the chain malformed (unverifiable, `revocation_before_activation`), like `activation_before_anchor`; from R onward (an artifact anchored before the binding is pre_baseline under as-of resolution); R = B and R > B are controls |
| As-of resolution (v2 profile) | `pq-key-binding-v2.revocation-asof-vectors.json` | Under `pq_key_binding.v2` the chain is resolved as it stood at the artifact's anchor time (`as_of` in `cutoff_enforce.py`): a malformation begins at the anchor of the later statement that creates it and never reaches back. Includes the v2 counterpart of v1 cutoff case 18 (pre_baseline at t = 50, malformed from 100). `pre_baseline` is not PQ authority, and this is scoped non-retroactivity over the supplied statements, not proof the history is complete. v1 is unchanged; each case records the v1 whole-chain result beside it (`asof_candidate.py` prints both) |
| Canonicalization | `pq-key-binding-v1.canonicalization-vectors.json` (+ `.canonicalization.json`) | Current |
| Transfers and terminal-record authority | `pq-key-binding-v1.terminal-transfer-vectors.json` | Draft, 13 cases: the terminal steps (2, 6, 7) for a binding after a transfer of the identity. A transfer is never a lift; records before the transfer survive it and apply by anchor time, ties included; a record's authority is judged at its position (verified counts, refuted holds nothing, unverifiable holds admission at step 2, a stated known limit); a record anchored off the registry's chain is refuted. The signer is fixed by the terminal-signer vectors and new-owner admission by the successor-paths vectors. `terminal_transfer_check.py` (standard library) reproduces them; `--mutants` kills eight |
| Terminal records in resolution | `pq-key-binding-v1.terminal-resolution-vectors.json` | Proposed, 63 cases, three independent inputs: anchor evidence per record (terminal records are anchored on the registry's chain; one it doesn't show is refuted), signer authority per record (stipulated here; the signer rule has its own vectors) and the consumer's terminal-history completeness (`history_through`, the authenticated finalized checkpoint, covering artifacts strictly before its block timestamp; an identity with no registry has an empty history; no completeness on a chain without non-decreasing timestamps). A verified `terminal_owner` ends authority from its anchor time, ties included, permanently; a verified `terminal_incident` too, until a recovery's successor is reached, and the incident window never reopens; after that ordinary resolution governs, later rotations included; an anchor-verified record with unverifiable authority makes artifacts at or after it unverifiable; a verified record of a subtype other than the two makes artifacts at or after it unverifiable (`terminal_subtype_unknown`), after a verified `terminal_owner` and before an unlifted incident; incomplete history fails closed. `gen_terminal_resolution_vectors.py` lays out the hand-written expectations; `terminal_resolution_check.py` (standard library) reproduces them, including rule 5 (a held rotation, whose ownership is not established, makes artifacts at or after it unverifiable with the reason its ownership check gave, after the owner and incident rules). Recoveries use a distinct PQ key, as admission (7)(i) requires: a distinct-key recovery reopens nothing before its successor's activation boundary, and a same-key recovery is refused, so the incident stays. `--mutants` kills twenty-three. The endpoint-equality mutant was retired at the A6 commit: a recovery to the predecessor's key is now refused at admission, and `successor_paths_check.py` kills that hazard |
| Terminal-record signer | `pq-key-binding-v1.terminal-signer-vectors.json` | Draft, 14 admission cases and 9 resolution cases. A `terminal_owner` counts only if signed by the PQ key of the tip at its position (2b); a classical-only `terminal_incident` counts only with an independently established fleet recovery route; on both routes `authority_binding` must name the tip at the record's position; a classical-only record's anchoring transaction counts only from the owner at its position (refuted for an established non-owner, `unverifiable` when not established); a record whose PQ signature fails is refuted, never re-judged as classical-only; a record failing its signer rule is refuted. Positions from the eip7702-rescue attack run. Supersedes the CONDITIONAL 2b file: S4 (classical-only incident, no route) now admits and resolves in force. `terminal_signer_check.py` reuses `gate()` and `resolve()` unchanged; 23 checks, `--mutants` kills seven |
| Terminal-record message | `pq-key-binding-v1.terminal-message-vectors.json` | Draft, 7 cases. A terminal-record authorization signs SHA-256("erc8373.agent_terminal.v1" \|\| 0x00 \|\| sha256(JCS(record))); the record names its signer in `authority_binding`, which must be the tip at its position. Expected results are hand-written; the two verified messages were computed independently with openssl. `terminal_message_check.py`; `--mutants` kills three |
| Succession, fleet recovery key, anchor finality, rotation after a transfer | `pq-key-binding-v1.successor-paths-vectors.json` | Draft, 62 cases. Positions are the Member-formats position object with `chainId`. Succession (a): a new owner's binding names the tip and the registry transfer that made its key the owner, and is refused as `unverifiable` (`transfer_history_unverifiable`) on an incomplete transfer read, on the ordinary and the recovery path; nothing from the predecessor's keys; terminal and recovery gates still apply; includes #2338 custody cases 8 and 11 under (a) (buyer-key companion valid, seller-key companion refuted). F5: a fleet recovery to the incident binding's PQ key is refuted. Recovery ownership (7)(k): a recovery without `succession_transfer` is bound by ownership at its position, so a seller cannot recover an identity it has sold. Finality: any decision-bearing anchor not final gives `anchor_not_final`, including the fleet records behind the current epoch and a recovery-route designation; one after the artifact does not; a successor anchor that is not final is `anchor_not_final` at step 1, before linear succession. Cross-chain: a `succession_transfer` or successor anchor on another chain is refuted (incomparable, never tie-broken), and a position without `chainId` is malformed. Rotation after a transfer (8)(c): a rotation counts only if its key owns the identity at its position; an established non-owner's rotation is refuted and the tip stays; unestablished ownership is `unverifiable` and holds the identity, including artifacts at or after it. Anchor times: every tip, binding and held rotation carries its anchor time; (2)(c) and (3) compare anchor times (two positions in one block share a timestamp, and two adjacent blocks can also share one on a registry chain with non-decreasing timestamps), and positions order only transfers against anchors. Held rotations (A6): such a rotation is kept in the identity state, and admission (2)(c) refuses every successor anchored at or after it, a succession included, with the reason its ownership check gave; the held rotation itself is judged again. `successor_paths_check.py` (standard library); `--mutants` kills thirty-one (including steps (2)(c) and (3) ordered by position instead of anchor time, each of (2)(c) and (3) comparing block numbers instead of anchor times, a held rotation that is not checked at admission, including a malformed `succession_transfer` coerced instead of refuted, a recovery that skips the ownership check, positions compared without `chainId`, a missing `chainId` defaulted, and a non-final successor anchor treated as final or checked after step 3) |
| Ownership changes | `pq-key-binding-v1.custody-vectors.json` | 12 cases (9 positive, 3 negative): a transfer of the identity (escrow listing, sale, cancelled listing) is not an input to in-force resolution, so `cutoff_enforce.py` reproduces every `expected` unchanged; cases 8 and 11 use Succession (a) (`buyer-succession` linked to current tip `seller-genesis` via `predecessor_content_address` and the canonical `#2361` position object `succession_transfer: {chainId, blockNumber, transactionIndex, logIndex}`). A succession naming a superseded non-tip predecessor and a `succession_transfer` given as a bare time are not repeated here: they are the successor-paths `succession_cases` "buyer names a predecessor that is not the tip" and "succession_transfer given as a bare time instead of a position", both `refuse` / `refuted`, so every `expected` in this file stays the chain-only result `cutoff_enforce.py` prints. Each case also carries an informative `erc8547_anchor_time_authority`: the key's authority over the agent under ERC-8547 (ethereum/ERCs#2319) as its author confirmed it on 2026-12-08 (the first Transfer away from the bound key after the binding's anchoring transaction ends it, a cancelled listing does not restore it, an approval-style listing transfers nothing). `custody_check.py` reproduces both columns and checks current-tip succession linkage and position format; `--mutants` kills seven: a transfer read as a revocation, a transfer that does not end ERC-8547 authority, a cancelled listing that restores it, the inbound transfer ending the new owner's own binding, a consumer that skips the companion check, one that accepts a companion under any PQ key, and ignoring a succession binding (the non-tip and bare-time mutants are killed by `successor_paths_check.py --mutants`) |
| Recovery classes | `recovery-classes-vectors.json` | Current |
| Recovery D5 evidence precedence | `recovery-d5-precedence-vectors.json` | Draft: P1, P2, P3 (a refuted successor anchor with incomplete history: step 1 decides) and the original 25 cases |
| Recovery D5 transitions | `recovery-d5-transition-vectors.json` | 46 cases by chugarchugarr, byte-identical to [erc8373-d5-recovery@be8125c](https://github.com/chugarchugarr/erc8373-d5-recovery/tree/be8125cfa354d95f783ed026aea4ba31b9fb89ce) (unchanged since `101dc73`), CC0-1.0, git blob `03a20af6`, SHA-256 `81e202b1…d1dd` |
| Recovery commitment | `recovery-commitment-vectors.json` | Draft: 32 cases, Python and Node checkers; `mutants_recovery_commitment.py` (23 mutants) |

The Python checkers for the normative facets:

```
python3 cutoff_enforce.py pq-key-binding-v1.cutoff-vectors.json
python3 cutoff_enforce.py pq-key-binding-v1.rotation-vectors.json
python3 cutoff_enforce.py pq-key-binding-v1.revocation-vectors.json
python3 cutoff_enforce.py pq-key-binding-v2.revocation-order-vectors.json
python3 cutoff_enforce.py pq-key-binding-v2.revocation-asof-vectors.json
python3 cutoff_enforce.py pq-key-binding-v2.holder-cutoff-vectors.json
python3 cutoff_enforce.py pq-key-binding-v1.holder-cutoff-ignored-vectors.json
python3 cutoff_enforce.py pq-key-binding.unknown-profile-vectors.json
python3 cutoff_enforce.py pq-key-binding-v1.custody-vectors.json
python3 custody_check.py --mutants
python3 canonicalization_check.py pq-key-binding-v1.canonicalization.json pq-key-binding-v1.canonicalization-vectors.json
python3 recovery_check.py recovery-classes-vectors.json recovery-d5-precedence-vectors.json recovery-d5-transition-vectors.json
```

`pq-key-binding-v0.per-agent-anchor.json` is an informative snapshot of one deployment's batch
anchor, not a conformance target. `pq-key-binding-v0.spec.md` is the working spec of the v0 profile.
It is informative only. Where it and the ERC text differ, the ERC text governs.
