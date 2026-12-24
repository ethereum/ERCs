# ERC-8547 optional profile: coordination entries

Status: draft for discussion. Author: Kwame Bryan (@KBryan).

This profile is optional. It changes nothing in ERC-8547: not the signed message, the tree, the anchor, the validator's `response`, the six
verification results or the core report. It adds one question a verifier can answer about an entry that records an
[ERC-8001](https://eips.ethereum.org/EIPS/eip-8001) coordination:

> Did a coordinator the verifier recognises execute this intent in this transaction, with the acceptance of every participant, one of the
> agent's signed wallets among them?

The key words MUST, MUST NOT and SHOULD are used as in RFC 2119.

## 1. Coordination entry

An entry of kind `erc8001` has exactly seven fields, in one of two forms:

```
<time>|erc8001|eip155:<chainId>|<tx hash>|<coordinator>|<intentHash>|
<time>|erc8001|eip155:<chainId>|<token or empty>|<coordinator>|<intentHash>|<tx hash>
```

| Field | Rule |
|---|---|
| time | RFC 3339 UTC, ends in `Z`, inside the attested day |
| chain | CAIP-2 `eip155` id of the coordinator's chain |
| tx hash | the executing transaction, in exactly one of the two places |
| token | in the second form only: the token contract whose `Transfer` links the transaction to a wallet, or empty |
| coordinator | the ERC-8001 contract |
| intentHash | the `intentHash` of ERC-8001, which is the struct hash and not the signed digest |

Addresses and hashes are lowercase `0x` hex. An entry with this kind and any other shape is `malformed`. That is a result of this profile: the
core has its own definition of a malformed entry, and an entry that breaks only this shape does not change the core's `response`.

**Which form.** The core decides: the first when the transaction involves none of the agent's wallets as Validation step 4 defines it, otherwise
the second. The first is outside step 4 and counts in `uncitedEntries`. This profile gives both the same outcome.

"Involves" depends on the validator's token list when the only link is a `Transfer`, for example when a relayer executes a payment from the
agent's wallet. An agent SHOULD then use the second form, with the token, if it knows that the validator lists the token, and otherwise the first.
A wrong guess has a cost in the core: the second form with an unlisted token gives `response` `0`, and the first with a listed token leaves the
transaction in the `missing` list of a `transfer-from` completeness check.

The coordinator is in the entry because an `intentHash` names no contract or chain: two coordinators can hold the same one.

## 2. Recognised coordinators

Any contract can emit ERC-8001's events. A verifier MUST publish the list of coordinators it recognises and apply it to every agent alike, as the
core requires for tokens. Listing one says that the verifier has checked that the contract at that address enforces ERC-8001 and emits its events
with exactly the standard's signatures, and, if its code can be replaced, who can replace it. Each listed coordinator has:

- `payloadHash`: how the contract computes that field of the intent (below);
- `formats`: the payloads the verifier can read there (section 4).

ERC-8001 describes `payloadHash` as `keccak256(CoordinationPayload)` and does not fix the encoding, and implementations differ. A verifier MUST take
the form from the contract's code:

| `payloadHash` | keccak256 of | Used by |
|---|---|---|
| `abi` | `abi.encode(version, coordinationType, coordinationData, conditionsHash, timestamp, metadata)`: the six members, not the struct, whose encoding would begin with an offset | ERC-8001's reference implementation |
| `abi-hashed` | the same, with `keccak256(coordinationData)` and `keccak256(metadata)` in place of the two `bytes` members | the repositories KBryan/erc8001-sdk and KBryan/erc8001atomicswap |
| `eip712` | the EIP-712 encoding of the struct: the type hash of `CoordinationPayload(bytes32 version,bytes32 coordinationType,bytes coordinationData,bytes32 conditionsHash,uint256 timestamp,bytes metadata)`, then the words of `abi-hashed` | the coordinator read in section 7 |

A coordinator that uses another form can still be listed. Its payloads are then never available to this profile.

## 3. Evidence and outcome

The verifier reads, from a node the agent does not control:

- the named transaction: status, block, block time and logs;
- the `CoordinationProposed` and `CoordinationAccepted` events of the coordinator for the intent;
- the preimages: the intent, and if possible the payload. They are in the calldata of `proposeCoordination`, but may come from anywhere, the
  agent included, since the verifier MUST recompute `intentHash` and `payloadHash` and MUST treat a preimage that does not match as absent.

In a preimage, addresses, hashes and byte strings are lowercase `0x` hex, and numbers are decimal strings without a sign or leading zeros. A
verifier MUST treat a preimage in any other form as absent.

`payloadHash` is recomputed in the coordinator's listed form. In `intentHash`, `abi.encodePacked(participants)` pads each address to 32 bytes.

A participant's acceptance is a `CoordinationAccepted` that names it. For the proposer, the intent's `agentId`, a `CoordinationProposed` that names it
serves as well: a recognised coordinator has verified the proposer's signature on the intent by then, and some record the proposer's acceptance at that
moment without a second event. ERC-8001 does not say whether they may.

Each entry gets one outcome, from the first line that applies. A verifier MUST NOT collapse it into the core's results.

| # | Condition | Outcome | `reason` |
|---|---|---|---|
| 1 | the day has no signed wallet set (message version 1) | `unknown` | `no_signed_wallet_set` |
| 2 | the entry's chain is not the one read | `unknown` | `chain_not_read` |
| 3 | the coordinator is not on the list | `unknown` | `coordinator_not_recognised` |
| 4 | the transaction was not found | `unknown` | `transaction_not_found` |
| 5 | its block is not final | `unknown` | `not_final` |
| 6 | it reverted | `refuted` | `reverted` |
| 7 | its block time is outside the attested day | `refuted` | `block_outside_day` |
| 8 | the coordinator emitted no `CoordinationExecuted` for the intent in it | `refuted` | `not_executed` |
| 9 | it did, but never with `success` `true` | `refuted` | `execution_failed` |
| 10 | no intent that hashes to `intentHash` | `unknown` | `intent_not_available` |
| 11 | no signed wallet of the day is a participant | `refuted` | `not_a_party` |
| 12 | block time at or after the intent's `expiry` | `refuted` | `expired` |
| 13 | for some participant, no acceptance event by the coordinator at an earlier position (block, transaction, log) | `unknown` | `acceptance_not_found` |
| 14 | none of the above | `confirmed` | – |

Line 13 is `unknown` because a recognised coordinator does not execute without every acceptance: a missing one means that the events were not read
in full. For the same reason no line needs a complete history, only the facts it names.

`CoordinationReady` is not used. Some implementations emit it, but it is not in ERC-8001.

## 4. Reading the payload

`confirmed` says that an intent was executed, not what it did: ERC-8001 leaves `coordinationData` to the application. A verifier that knows a
coordinator's payload can compare it with the transaction. `formats` maps a (`coordinationType`, `version`) pair of one coordinator to a reader. The
pair means nothing on another coordinator, so a verifier MUST NOT carry it over.

This profile defines one reader, `payment.v1`, as an example of what a reader has to settle. Its layout is this profile's own: it is not part of
ERC-8001, and no deployed coordinator is known to use it. A verifier MAY define readers for the coordinators it lists. It MUST then publish their
rules, and their names start with `x-`. The outcome never depends on a reader.

In `payment.v1`, `coordinationData` is `abi.encode(address token, address to, uint256 amount)`, 96 bytes with a
non-zero amount, paid by the intent's `agentId`. The effect is:

- `observed`: the transaction has as many `Transfer` events with exactly this token, payer, payee and amount as it has successful executions by
  recognised coordinators whose payload asks for that payment, and at least one;
- `not_observed`: it has none;
- `ambiguous`: it has some, but the counts differ, or another successful execution of a recognised coordinator in it cannot be read. A `Transfer` does not say
  which call caused it;
- `unread`, with the first `reason` that applies: `payload_not_available`, `format_not_listed` (also for a reader the program
  does not have), `undecodable`.

The effect never changes the outcome.

## 5. Report

A profile report is a separate document, serialised with RFC 8785:

```json
{"v":1,"standard":"pq-agent-log-coordination-report","messageHash":"0x…",
 "source":{"chain":"eip155:8453","finalizedBlock":200,"coordinators":[{"address":"0x…",
   "payloadHash":"abi","formats":[{"coordinationType":"0x…","version":"0x…","reader":"payment.v1"}]}]},
 "coordinations":[{"entry":0,"outcome":"confirmed","role":"proposer","participants":["0x…","0x…"],"conditionsHash":"0x…",
   "payload":{"reader":"payment.v1","effect":"observed"}}]}
```

`messageHash` is the core's. `entry` is the zero-based index in the day's `entries`. `reason` is present unless the outcome is `confirmed` or
`malformed`. The rest belongs to `confirmed` only: `role` is `proposer` when the intent's `agentId` is a signed wallet, otherwise `participant`;
`participants` is in the intent's order; `conditionsHash` is present when the payload was available. `sameAs`, with any outcome but `malformed`, is
the index of an earlier entry of the day with the same transaction, coordinator and intent: one execution, logged twice.

## 6. What `confirmed` does not say

- It does not say that the action was allowed. `conditionsHash` commits to conditions, and only its document can show them. Who was trusted, and
  whether the agent's mandate covered the action, are other questions with their own evidence.
- It does not say who controlled a participant's key. An acceptance made with a stolen key looks like any other.
- An acceptance has its own `expiry` and `conditionsHash`, which the event does not show. The profile relies on the recognised coordinator to have
  enforced the expiry, as ERC-8001 requires.
- `refuted` is about the entry, not the agent's conduct: a wrong hash refutes it as well. `not_a_party` means that no *signed* wallet took part. The
  agent may have used one it did not declare.
- `not_observed` does not say that nothing was paid. A token that keeps a fee or splits the amount emits other `Transfer`s.
- An `observed` payment is only as good as the token contract, which can emit any `Transfer`.
- Coordinations the agent did not log are not looked for.

## 7. Test cases

`coordination-vectors.json` holds synthetic cases: every reason and effect, and the order of reasons where two apply. Case A uses a signed version 2
attestation, made with the public test key of the core vectors, and has the expected report bytes and hash. The other cases start after the core
checks: integrity is assumed to have passed.

Two implementations of the rules, by the same author, evaluate them:

```
python check.py      # standard library; the signature check needs cryptography 48 or later, otherwise reported as skipped
node check.mjs       # Node 24 or later, no dependencies
```

Neither reads a chain: they take the evidence from the file. Both were also run on 43 executions recorded on a local chain, through the ERC-8001 reference
implementation with a payment added.

`read.mjs` reads the chain itself. It walks back from each execution to the intent's `CoordinationProposed`, collects the acceptances on the way, and
takes the preimages from the calldata of the proposal:

```
node read.mjs <rpc-url> runs/base-sepolia.json
```

It reads finalized blocks only. A node that no longer serves the blocks may answer with an error, and then there is no report. It may also answer that it
has no receipt, and then the entry is `unknown` (`transaction_not_found`).

`runs/base-sepolia.json` is a day of existing executions on Base Sepolia: seven entries about coordinator
`0xc5E3F06AbC4FD34Cc39D42b62064AA159CB4e8B5` (`VoxelVerseCoordination`, verified source, by this profile's author) on 2025-12-25. The log was made
afterwards and signed with the public test key, so the file shows the method, not anybody's conduct. `runs/base-sepolia.report.json` is what `read.mjs`
returned on 2026-12-22: the six executions are `confirmed`, and the entry that cites the acceptance of an intent that was never executed is `refuted`
(`not_executed`). A second node gave the same coordinations.

This coordinator hashes payloads in the `eip712` form and emits no `CoordinationAccepted` for the proposer. The six payments are `unread`: its purchase
payload is not a `payment.v1`, and no reader for it is defined here.

## Copyright

Copyright and related rights waived via CC0.
