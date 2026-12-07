---
eip: 8547
title: Post-Quantum Agent Attestations
description: Post-quantum signed daily action logs for ERC-8004 agents, anchored on chain by validator quorum
author: Alexandros Titonis (@alextitonis)
discussions-to: https://ethereum-magicians.org/t/erc-8547-post-quantum-agent-attestations/30655
status: Draft
type: Standards Track
category: ERC
created: 2026-12-05
requires: 712, 8004
---

## Abstract

This ERC lets an [ERC-8004](./eip-8004.md) agent publish a verifiable, post-quantum record of what it did. The agent
advertises an ML-DSA public key (NIST FIPS 204) in its registration file. For each UTC day, it commits to its action log
with a Merkle root and signs a canonical message containing that root with its ML-DSA key. Independent validators check
each signed log against the chain and post a validation response to the ERC-8004 Validation Registry. A day's
messages from all agents covered by an anchor are committed to a single Merkle root that an anchor contract records
only when signed by a quorum of registered validators. Anyone can later prove that an agent's log for a given day is
genuine, unchanged and validated.

## Motivation

ERC-8004 gives agents an identity, a reputation channel and generic validation hooks, but it does not say how an agent
proves its own history. Agents that act on chain (trading, paying, voting) produce records that users and other
agents need to trust:

1. **Authenticity.** A log served by an agent's operator can be edited after the fact. A signature by a key bound to
   the agent identity, plus an on-chain commitment, prevents that.
2. **Post-quantum durability.** Agent identities and wallets on EVM chains rely on ECDSA (secp256k1). A sufficiently
   large quantum computer could forge ECDSA signatures from public keys that are already on chain. Records meant to be
   trusted for years should not depend on it. ML-DSA (FIPS 204) is a standardised lattice signature scheme that is not
   known to be vulnerable to quantum attacks.
3. **Cheap independent checking.** Verifying ML-DSA on chain is expensive (millions of gas). This ERC keeps signature
   verification off chain, done by validators, and puts only a small quorum-signed commitment on chain.
4. **Interoperability.** A common log and commitment format lets any explorer, wallet or agent verify any agent the same
   way, and lets validator networks serve many agent operators.

## Specification

The key words "MUST", "MUST NOT", "REQUIRED", "SHALL", "SHALL NOT", "SHOULD", "SHOULD NOT", "RECOMMENDED", "NOT
RECOMMENDED", "MAY", and "OPTIONAL" in this document are to be interpreted as described in RFC 2119 and RFC 8174.

### Hashing

- `leaf(data) = keccak256(0x00 || data)`
- `node(left, right) = keccak256(0x01 || left || right)`
- A Merkle tree over an ordered list of leaves is built level by level, pairing adjacent nodes left to right; a lone
  last node at any level is carried up unchanged. The root of a one-leaf tree is that leaf.
- The root of an empty list is `EMPTY_ROOT = keccak256(0x02)`, which no leaf or node can equal.
- `attestationLeaf(message, signature) = keccak256(0x03 || keccak256(utf8(message)) || keccak256(signature))`, with
  `signature` the raw signature bytes. This leaf format is named `pq-leaf-v2`; `leaf(utf8(message))` is `pq-leaf-v1`.

### Registration file extension

An agent implementing this ERC MUST add a `postQuantum` object to its ERC-8004 registration file:

```json
"postQuantum": {
  "alg": "ML-DSA-65",
  "publicKey": "0x…",
  "logs": "https://agent.example/pq/{day}"
}
```

- `alg` MUST be one of `ML-DSA-44`, `ML-DSA-65`, `ML-DSA-87` (FIPS 204) or `SLH-DSA-SHA2-128s`, `SLH-DSA-SHA2-192s`,
  `SLH-DSA-SHA2-256s` (FIPS 205). `ML-DSA-65` is RECOMMENDED. Verifiers SHOULD support every listed algorithm.
- `publicKey` is the hex-encoded FIPS 204 public key.
- `logs` is a URL template; `{day}` is replaced by the UTC date `YYYY-MM-DD`. It MUST return the attestation object
  defined below.
- `wallets` is OPTIONAL: an array of further addresses the agent acts from (a smart account, a trading wallet). Only
  the owner can change the registration file, so only the owner can add them.
- An agent MAY add the agent's `supportedTrust` entry `"pq-log-v1"`.
- A key rotation is a change of the registration file (`setAgentURI`). Verifiers MUST use the key that was in effect for
  the day being checked; agents SHOULD keep earlier keys in `postQuantum.previousKeys` as `{ "publicKey", "until" }`,
  where `until` is a UTC date `YYYY-MM-DD` and is exclusive: the key covered the days strictly before it.
- `binding` is OPTIONAL: `{ "ref": "…", "profile": "…", "chainId": <number>, "block": <number> }`, a reference to an
  [ERC-8373](./eip-8373.md) anchored binding of `publicKey`, the ERC-8373 profile it is evaluated under (e.g.
  `pq_key_binding.v2`; a verifier that doesn't know the profile MUST treat the binding as absent), and the block in
  which the binding was anchored. The binding's classical key MUST be the identity's owner at that block. No ownership
  proof is carried: the verifier reads the identity's owner at `block` from the Identity Registry itself (archive state,
  or the registry's `Transfer` history). The key's authority starts at the binding's activation boundary as ERC-8373
  resolves it under that profile, which can be later than `block`; `block` only locates the binding.
- A later transfer of the identity does not revoke the binding, and the new owner cannot revoke it (only the address
  that anchored a binding can). After the transfer the binding no longer governs the agent, under the owner-at-the-time
  rule; the new owner makes its own binding. The end is final: a binding governs only from its activation boundary
  until the first transfer of the identity after it, and never again, even if the identity later returns to the owner
  who made it. A returning owner binds again (the same key is allowed) and is governed by that new binding from its
  own activation boundary. ERC-8373 requires the anchoring transaction to come from the bound
  address, so an identity owned by a smart account has no binding route under ERC-8373 as written; for such an agent
  action-time and anchor-time authority stay `unknown`.

A verifier MUST resolve the registration file through the Identity Registry's current `agentURI` when it verifies. A
file at a mutable location (e.g. `https`) is authenticated only as of the time it was read; a content-addressed URI is
self-authenticating. A report MAY record what was read as `registration`: `{ "uri", "hash", "readAt" }`, with `hash`
the `keccak256` of the file's bytes and `readAt` a block number or UTC time. If the file cannot be read, current
authority is `unknown`.

The registration file can be rewritten by its owner at any time, so a key that appears only there (including
`previousKeys`) establishes current authority only. Verifiers MUST report action-time and anchor-time authority as
`unknown` unless the key history comes from a source that cannot be rewritten afterwards, such as an ERC-8373 binding
and its activation boundary. Ownership of the identity, the `agentWallet` and the PQ signing key are separate authorities and
MUST be evaluated separately.

### Daily action log

For each UTC day in which the agent acted, it produces an ordered list of **entries**. An entry is a UTF-8 string with
`|`-separated fields:

```
<ISO-8601 UTC time>|<kind>|<field>|<field>|…|<tx hash or empty>
```

- `kind` is application-defined (e.g. `swap`, `transfer`, `vote`).
- Entries that correspond to an on-chain transaction MUST end with that transaction's hash, so validators can check it.
- Entries MUST be ordered by time, then by their order in the agent's own records.

`entriesRoot` is the Merkle root over `leaf(utf8(entry))` for every entry, in order.

An agent MAY attest a day without entries: `entries` is `0` and `entriesRoot` is `EMPTY_ROOT`. A signed empty day is
the agent's own claim that it logged nothing; it does not show that the agent did nothing. Only a completeness check
can show the absence of activity, and only within the source that check declares (below); neither shows inactivity
everywhere. Verifiers MUST NOT report completeness `true` for an empty day on the strength of the signature alone. An
empty day whose report has a completeness check with `evidence` `"available"` and an empty `missing` list gets
completeness `true` for that source and interval only.

### Signed message

The agent signs the UTF-8 bytes of this JSON object, serialised with no whitespace and keys in exactly this order:

```json
{"v":1,"standard":"pq-agent-log","agentRegistry":"eip155:<chainId>:<identityRegistry>","agentId":<number>,"day":"YYYY-MM-DD","entries":<count>,"root":"0x<entriesRoot>"}
```

The signature is a FIPS 204 or FIPS 205 signature (pure mode, not pre-hash) over those bytes with an empty context
string. Binding `agentRegistry`
and `agentId` prevents a signature from being replayed for another agent or chain.

### Attestation object

The `logs` URL for a day MUST return:

```json
{
  "agentRegistry": "eip155:…",
  "agentId": 0,
  "day": "YYYY-MM-DD",
  "alg": "ML-DSA-65",
  "publicKey": "0x…",
  "entries": ["…"],
  "message": "…",
  "signature": "0x…",
  "anchor": { "contract": "0x…", "chainId": 0, "dayRoot": "0x…", "proof": [{ "hash": "0x…", "left": true }] }
}
```

`anchor` is present once the day is anchored, with `leafFormat` (`"pq-leaf-v1"` or `"pq-leaf-v2"`) naming how the
day's leaves are made. `proof` is the Merkle path from this attestation's leaf in that format to `dayRoot`.

### Validation

A validator checking an attestation MUST:

1. verify `signature` over `message` with `publicKey` under `alg`, and that `publicKey` is the agent's key for that day;
2. check that `message` is the canonical serialisation for this agent, day, entry count and `entriesRoot`;
3. recompute `entriesRoot` from `entries`;
4. for every entry ending in a transaction hash, fetch the transaction receipt on the agent's chain and check that the
   transaction succeeded, that it involves one of the agent's wallets (its sender or recipient, or an address in one of
   its logs: the address or an address-typed indexed topic, so smart accounts and relayed transfers count), and that it
   is consistent with the entry. The agent's wallets are its owner, its `agentWallet`, and any addresses listed in
   `postQuantum.wallets` (an array the owner MAY add to the registration file).

The validator then records its result through the ERC-8004 Validation Registry:

- `requestHash` = `keccak256(utf8(message))`;
- `response` = `100` if integrity is `true` and step 4 passes for every entry that cites a transaction, else `0`. The
  other five results (below) MUST NOT change it;
- `tag` = `"pq-log-v1"`;
- `responseURI` SHOULD point to the validator's report (below). When `responseURI` is set, `responseHash` MUST be set
  to `keccak256` of the report's bytes, and a consumer MUST reject a report whose bytes don't hash to it. The registry
  is then the commitment and discovery layer for the full result.

When the validator is a quorum contract (below), the agent's `validationRequest` names that contract as
`validatorAddress`.

### Verification results

A verifier MUST report the following results separately and MUST NOT collapse them into a single "verified". Each is
`true`, `false` or `unknown` (not decidable yet, or the history it needs is missing or competing):

| Result | Question | Decided by |
|---|---|---|
| Integrity | Is this the log the key signed? | the signature, the canonical message and `entriesRoot` (Validation steps 1 to 3) |
| Completeness | Is every action of the agent that day in the log? | the account's own history, below |
| Historical attribution | Whose actions are these? | the owner and wallets in force when each action happened (the ownership epochs below) |
| Action-time authority | Was the signing key the agent's key when each action happened? | the key history at each action's position |
| Anchor-time authority | Was the signing key the agent's key when the day was anchored? | the key history at `anchoredAt(day)` |
| Current authority | Is the signing key the agent's key now? | the current registration file |

A signature or a Merkle proof establishes integrity only. A log that is first anchored after the key that signed it
stopped being the agent's key (a rotation, a revocation, or a change of owner) MUST get `false` for anchor-time
authority, whatever its integrity. A change of owner ends the previous owner's key's authority over the agent by
itself, whether or not the new owner has published another key: from the transfer on, that key is `false`, not
`unknown`.

Authority is decided at each position by the key history in force there:

- before a binding's activation boundary, under a binding that governs the agent, the key is not yet in force:
  `false`;
- block positions and ERC-8373 activation times (seconds) are compared through the block's timestamp, and activation
  is inclusive: an action in a block whose timestamp equals the activation time is covered.

What `anchoredAt(day)` dates depends on the leaf format. Under `pq-leaf-v2` each leaf commits to the message and its
signature, so anyone can recompute that the signature existed by `anchoredAt(day)`. Under `pq-leaf-v1` the leaf commits
to the message only: the anchor dates the log, and that the signature existed by then rests on the validator quorum,
which MUST verify every signature before signing the day's root. A key that is retired and later leaks can sign an
already-anchored `pq-leaf-v1` message after the fact; verifiers MUST NOT treat such a signature as committed at
`anchoredAt(day)`, and SHOULD prefer the signature the validators checked when two differ.

#### Report

A validator's report is a JSON object carrying all six results, each `"true"`, `"false"` or `"unknown"`:

```json
{
  "v": 1,
  "standard": "pq-agent-log-report",
  "agentRegistry": "eip155:…",
  "agentId": 0,
  "day": "YYYY-MM-DD",
  "leafFormat": "pq-leaf-v2",
  "requestHash": "0x…",
  "results": {
    "integrity": "true",
    "completeness": "unknown",
    "historicalAttribution": "unknown",
    "actionTimeAuthority": "unknown",
    "anchorTimeAuthority": "unknown",
    "currentAuthority": "true"
  },
  "completeness": null
}
```

The report's bytes are its RFC 8785 (JSON Canonicalization Scheme) serialization, and `responseHash` commits to exactly
those bytes, so two validators reaching the same results commit the same hash. The example above is shown indented
for reading only.

`completeness` MUST be `null` when no source was checked, and `results.completeness` is then `"unknown"`. When a check
was attempted, `completeness` describes it (next section). A consumer MUST read each result on its own; the registry's
`response` reflects only the Validation steps.

#### Completeness

Completeness cannot come from the agent. A verifier SHOULD enumerate the agent's actions for the day from a source the
agent does not control (on an EVM chain: the transactions sent by, and token transfers out of, the agent's wallets in
the day's block range) and compare them with the entries. Actions without an entry make completeness `false`, listing
them; this is reported separately and does not change integrity. Actions that are not trades (an approval, a move
between the agent's own wallets) MAY be excluded by a documented rule, which MUST be the same for every agent.

Completeness is only as strong as the source used. A verifier MUST report which source it used and what it covers (for
example: token transfers from the listed wallets on one chain), and `true` means only "nothing missing from that
source"; actions outside it (other chains, off-chain venues) are not covered. A log for which no source was checked,
or whose source was unavailable, MUST get `unknown` for completeness, never `true`.

The report's `completeness` object MUST state:

- `source`: `<chain>/<kind>`, where `<chain>` is a CAIP-2 chain id and `<kind>` is one of `transfer-from` (every
  `Transfer(address,address,uint256)` event, of any contract, whose `from` topic is one of `wallets`) or `tx-from`
  (every transaction sent by one of `wallets`); other kinds start with `x-`. Example: `eip155:4663/transfer-from`;
- `from`, `to`: the interval covered, half-open (`from` included, `to` excluded). Both are block numbers (JSON
  integers) or both are RFC 3339 UTC times ending in `Z`; a report mixing the two MUST be rejected. Times are mapped to
  blocks by block timestamp;
- `wallets`: the addresses checked, lowercase, sorted;
- `rules`: which events count as actions, in words;
- `exclusions`: the documented rules for what was left out, or `[]`;
- `evidence`: `"available"` (the whole source was read), `"partial"` (part of it could not be read: completeness is
  `false` if something is missing, else `"unknown"`) or `"unavailable"` (nothing could be read: `"unknown"`);
- `missing`: the actions found with no entry, empty when none. For EVM sources these are transaction hashes, lowercase,
  unique and sorted; other kinds define their own identifiers.

### Ownership epochs (optional profile)

The ERC-8004 identity is a token whose owner can change. When it changes during a day, the day is split into
**ownership epochs** at the transfer's canonical position `(blockNumber, transactionIndex, logIndex)`, and each epoch is
attested on its own. Implementations that support this profile MUST:

1. Build the agent's epoch history from the Identity Registry's own `Transfer` events for the agent's token, complete
   from its registration. A missing or competing history makes attribution and authority `unknown`, never a guess.
2. Describe each epoch with an **epoch record**, a JSON object serialised with no whitespace and keys in exactly this
   order:
   `{"agentRegistry":"eip155:<chainId>:<identityRegistry>","agentId":<number>,"epoch":<index>,"owner":"0x…","wallets":["0x…"],"from":{"block":<n>,"tx":<n>,"log":<n>},"prev":"0x…"}`
   where `epoch` counts from 0 at registration, `from` is the position of the transfer that began it (`null` for epoch
   0), `wallets` are the agent's wallets during the epoch, and `prev` is `keccak256(utf8(previous epoch record))`
   (32 zero bytes for epoch 0). The epoch hash is `keccak256(utf8(epoch record))`.
3. Sign one attestation per (agent, day, epoch) with the message
   `{"v":1,"standard":"pq-agent-log","profile":"epochs","agentRegistry":"…","agentId":<n>,"epoch":"0x<epoch hash>","day":"YYYY-MM-DD","entries":<count>,"root":"0x…"}`,
   by the key published by that epoch's owner. Each such message is its own leaf in the day tree, ordered by agent and
   then by epoch.
4. Place each entry in the epoch whose range contains its transaction's canonical position. An entry in the wrong epoch
   makes that attestation's integrity `false`.

A transfer is not a revocation: it never invalidates what the previous owner signed for its own epoch, and it never
gives the previous owner's key authority over actions after the transfer. Splitting a day never gives a log
anchor-time authority it would not have had.

### Anchor contract

An anchor contract records one Merkle root per UTC day over the attestation leaves of every agent it covers, ordered by
(`agentRegistry`, `agentId`). New deployments MUST use `pq-leaf-v2`. A deployment that started with `pq-leaf-v1` MAY
switch to `pq-leaf-v2` from a named first day; days before it keep `pq-leaf-v1` and are never re-anchored, and every
attestation object and report names the format of its day. It MUST implement:

```solidity
interface IAgentLogAnchor {
    /// Emitted when a day is anchored.
    event DayAnchored(uint32 indexed day, bytes32 root, uint32 agents, address[] validators);

    /// Records `root` for `day` (unix day number, UTC) covering `agents` signed messages.
    /// `signatures` are EIP-712 signatures of AnchorDay(uint32 day, bytes32 root, uint32 agents)
    /// by distinct registered validators. MUST revert if fewer than `quorum()` are valid,
    /// if `day` is not yet finished, or if `day` is already anchored. MUST NOT revert only
    /// because `day` is older than the last anchored day.
    function anchorDay(uint32 day, bytes32 root, uint32 agents, bytes[] calldata signatures) external;

    /// The anchored root for `day`, or zero.
    function rootOf(uint32 day) external view returns (bytes32);

    /// The block timestamp at which `day` was anchored, or zero if it is not anchored.
    function anchoredAt(uint32 day) external view returns (uint64);

    /// Number of distinct validator signatures required.
    function quorum() external view returns (uint256);

    /// Whether `validator` may sign anchors.
    function isValidator(address validator) external view returns (bool);
}
```

The [EIP-712](./eip-712.md) domain MUST use the anchor contract's address and chain id. How validators are registered, selected,
rewarded or penalised is out of scope.

#### Days without quorum

A day for which no quorum signs a root stays **unanchored**. Anchor contracts and validators:

- MUST NOT fold an unanchored day's messages into another day's root. Every root covers exactly one UTC day, so a
  proof never depends on which day a quorum was eventually reached.
- MUST keep the day open: `anchorDay` MUST accept any finished, unanchored day, with no deadline, so a quorum reached
  later anchors it later. `anchoredAt(day)` then records when that happened.

Verifiers MUST report each attestation in one of three states and MUST NOT merge them:

1. **anchored**: the signature, `entriesRoot` and receipts check out, and the proof leads to `rootOf(day)`;
2. **signed, unanchored**: the signature, `entriesRoot` and receipts check out, but `rootOf(day)` is zero. The ML-DSA
   signature still proves who wrote the log and that it has not changed. It does not prove *when* the log was fixed,
   so a verifier MUST NOT treat it as committed before any time. In particular, a consumer that judges signatures by
   anchor time MUST treat it as having no anchor time yet;
3. **invalid**: any check fails, or the proof does not lead to `rootOf(day)` while that root is non-zero.

An unanchored day is a gap in the timing guarantee, not in authenticity, and it is visible on chain as `rootOf(day) == 0`
for a finished day. Indexers SHOULD surface such days rather than hide them.

## Rationale

- **Off-chain verification, on-chain commitment.** Verifying ML-DSA in the EVM costs over a million gas per signature;
  daily logs for many agents fit in one 32-byte root and a few validator signatures.
- **ML-DSA.** It is the NIST primary post-quantum signature standard (FIPS 204), with mature audited libraries.
  Stateless signing suits agents that sign from several machines. SLH-DSA (FIPS 205) is allowed from the start as a
  hedge: it rests only on hash functions, so a break in lattice assumptions would not reach it. Its signatures are
  larger (7.8 to 29.8 KB), which only affects the off-chain log. Stateful hash-based schemes (XMSS, LMS) are left out
  because a reused state breaks them.
- **Domain-separated Merkle tree.** The 0x00/0x01 prefixes stop an inner node being passed off as a leaf, and 0x02/0x03
  keep `EMPTY_ROOT` and `pq-leaf-v2` leaves apart from both.
- **Signature-committing leaves.** `pq-leaf-v2` hashes the message and the signature separately before combining them,
  so the leaf has a fixed-size preimage whatever the signature scheme, and the anchor dates the attestation itself.
- **Daily granularity.** One signature and one anchor per day keeps cost flat. Agents needing finer granularity can sign
  more often; the format does not change.
- **Reusing the ERC-8004 Validation Registry.** Validation results stay where agent tooling already looks.
- **ECDSA quorum signatures on the anchor.** They are cheap to verify on chain. The anchor proves timing and agreement;
  authenticity of the log itself rests on the agent's ML-DSA signature.

## Backwards Compatibility

Fully additive. Agents without a `postQuantum` object are unaffected. Existing ERC-8004 registries need no change.

## Test Cases

The [test vectors](../assets/eip-8547/test-vectors.json) contain: a deterministic ML-DSA-65 key pair (FIPS 204 key generation from a fixed
seed), three log entries and their `entriesRoot`, the canonical message and its deterministic signature, the message
leaf, a three-agent day tree with its root and the Merkle proof for the middle agent, `EMPTY_ROOT`, and the same
attestation's `pq-leaf-v2` leaf.

## Reference Implementation

A deployment on Robinhood Chain (chain id 4663) signs the daily trade logs of about 1,000 ERC-8004 trading agents with
ML-DSA-65 and anchors them daily: anchor contract `0xD73082220034a009f51408d902bb0De7416644E1` (verified source).
Signing, the Merkle tree and the attestation API are open source in the fly.ai repository (`mine/src/quantum.ts`), and
an in-browser verifier is part of its web client. Open-source client packages (JavaScript and Python) implement the
signing, the tree and the proof check for any agent. That deployment predates
this draft: its message uses the keys `fly` and `trades` instead of `agentId` and `entries`, and its anchor is posted
by a single keeper. A quorum anchor contract implementing `IAgentLogAnchor` (`0x934410886BAd7F8060813b42153EAE6914539c30`) is being
rolled out with `pq-leaf-v2` leaves from 2026-12-06 on (earlier validated days keep `pq-leaf-v1`), and the message
format will follow this specification as it settles.

## Security Considerations

- **Agent identity is still ECDSA.** The ERC-8004 identity and the agent's wallets remain secp256k1. This ERC protects
  the integrity of the record, not the agent's funds or control.
- **Key custody.** Whoever holds the ML-DSA secret key can sign logs for the agent. Operators deriving keys from a master
  secret MUST protect it like a signing key. Compromise requires rotating the key in the registration file; verifiers
  MUST then distrust signatures made with the old key after the rotation time.
- **Withheld days.** An agent can decline to publish a day. Absence of an attestation is not evidence of inactivity;
  validators MAY flag on-chain activity by an agent's wallets that has no matching entry.
- **Validator collusion.** A quorum can anchor a root containing a bad message, but cannot forge the agent's ML-DSA
  signature; anyone can re-run the checks and detect it. Penalties are left to the validation protocol.
- **Deterministic signing.** FIPS 204 permits deterministic signing; implementations that do so MUST still use a
  side-channel-resistant library.
- **Ownership changes.** Without the ownership-epoch profile, a day with a transfer attributes the whole day to one
  owner. Verifiers that need per-action attribution MUST use the profile or report attribution as `unknown` for days
  that contain a transfer.
- **Quorum failure.** If validators stop signing, days stay unanchored rather than being anchored late into a later
  root, so a stalled quorum shows up as a run of zero roots on chain. Agents can still publish signed logs. Once a
  quorum returns, it can anchor every missed day, but `anchoredAt` shows that it did so late, and verifiers MUST use
  that time, not the day's date, as the commitment time.
- **Leaked retired keys.** An anchor dates exactly the bytes it commits to. Under `pq-leaf-v1` the leaves are
  messages, so a retired key that later leaks can produce new signatures over already-anchored messages; such a
  signature adds no new content, but it must not be read as the attestation the validators checked. `pq-leaf-v2`
  closes this by committing to the signature in each leaf.
- **Quantum adversary on the anchor.** Validator signatures are ECDSA. A forged anchor would only commit to roots that
  must still contain valid ML-DSA signatures to be accepted by verifiers.

## Copyright

Copyright and related rights waived via [CC0](../LICENSE.md).
