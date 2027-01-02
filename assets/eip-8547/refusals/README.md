# ERC-8547 optional profile: refusal entries

Status: draft for discussion. Author: Giovanny Amador (Nirium).

This profile is optional. It changes nothing in ERC-8547: not the signed message, the tree, the anchor, the
validator's `response`, the six verification results or the core report. It adds one question a verifier can
answer about an entry that records a refused transfer:

> Within a declared source and window, was the refused transfer observed on chain?

The key words MUST, MUST NOT and SHOULD are used as in RFC 2119.

## 1. Refusal entry

An entry of kind `refusal` has exactly eight fields:

```
<time>|refusal|eip155:<chainId>|<token>|<recipient>|<amount>|<reason>|
```

| Field | Rule |
|---|---|
| time | RFC 3339 UTC, ends in `Z`, a time that exists, inside the attested day. The agent's claim of when it refused. A fraction of a second is ignored, since block times are whole seconds |
| chain | CAIP-2 `eip155` id of the refused transfer |
| token | token contract, lowercase `0x` address, or `native` for the chain's own coin |
| recipient | intended recipient, lowercase `0x` address |
| amount | intended amount in the token's base units, decimal integer greater than zero, no leading zeros (the core counts only non-zero transfers) |
| reason | short application code, no `\|`, CR or LF |
| tx hash | always empty |

An entry with this kind and any other shape is malformed. Being an entry without a transaction hash, it stays
outside Validation step 4 and counts in `uncitedEntries`, as the core says.

## 2. Evidence

The verifier reads a source the agent does not control, described with field names from the core's `completeness` object:
`source` (`<chain>/transfer-from` for a token, `<chain>/tx-from` for the native coin), `from`, `to`, `wallets`, `tokens` and `evidence`
(`available`, `partial` or `unavailable`). With `tx-from` it also lists `contractWallets`, the checked
wallets that have code (an EIP-7702 delegation included).

`from` and `to` are RFC 3339 UTC times in whole seconds, `YYYY-MM-DDThh:mm:ssZ`: not block numbers, since they are
compared with the entry's time, and without a fraction, since they stand for block times.
`from` MUST be earlier than `to`. A verifier MUST reject a source that breaks either rule. The verifier MUST read only
finalized blocks, so `to` is never later than what is final. A block that can still be replaced shows nothing.

For a token, `evidence` is about the listed tokens only: every `Transfer` of a listed token from a checked wallet
is read, whoever sent the transaction, so a contract wallet does not make it `partial`. This is narrower than the
core's `completeness`, which is about all of the wallet's actions.

A transfer **matches** a refusal entry when all of these hold (the exact amount rule has one exception, below):

- same chain, token and recipient, and exactly the same amount (for `native`, the `to` and `value` of a
  successful transaction);
- sent from a wallet of the day's signed wallet set, or from a wallet the verifier checked;
- block time at or after the entry's time, and before `to`.

A token may take a fee out of the amount sent, so the recipient gets less than the agent named. A transaction
also matches when it sends something to the recipient and all the transfers of that token from the same wallet in
it add up to exactly the refused amount. Such a match carries `"basis":"total"`: it can be a fee, or one payment
split inside one transaction.

## 3. Outcome

Each refusal entry gets one outcome. A verifier MUST NOT collapse it into the core's results. Each entry is judged
on its own, so one transfer can match several identical refusals.

- `observed`: at least one transfer matches. This holds even when the evidence is partial, since what was seen
  was seen. Each match says whether another entry of the same day cites its transaction (`logged`). A logged
  match can be a later, approved retry; an unlogged one also makes completeness `false` in the core.
- `not_observed`: no transfer matches, and all of these hold: the day has a signed wallet set (message version
  2 or 3); `wallets` includes every wallet in it; `source` is on the entry's chain and of the kind above; for a
  token, `tokens` lists it (so a transfer moved by a spender is counted too); for `native`, no signed wallet has
  code; `from` is not later than the entry's time; `to` is
  not earlier than the end of the day; `evidence` is `available`.
- `unknown`: anything else. The report MUST give the first reason that applies, in this order:
  `no_signed_wallet_set`, `wallet_not_covered`, `chain_not_covered`, `wrong_source_kind`,
  `token_not_listed`, `contract_wallet`, `window_not_covered`, `evidence_not_available`.

A signature alone never yields `not_observed`.

### Related transfers

The outcome only answers for the exact transfer. A verifier MUST also list, as `related`, every other transfer of
that token by a checked wallet at or after the entry's time and before `to` that either goes to the same recipient
(another amount, such as a split payment) or is cited by no entry of the day (such as a payment to another
account). Each has `tx`, `to`, `amount` and `logged`. `sameRecipientTotal` adds up the related amounts sent to the
refused recipient. `related` does not change the outcome and is not a finding of wrongdoing: the chain shows the
transfers, not why they were made.

## 4. Report

A profile report is a separate document, serialised with RFC 8785:

```json
{"v":1,"standard":"pq-agent-log-refusal-report","messageHash":"0x…",
 "source":{"source":"eip155:8453/transfer-from","from":"…","to":"…","wallets":["0x…"],"tokens":["0x…"],"evidence":"available"},
 "refusals":[{"entry":0,"outcome":"not_observed"}]}
```

`messageHash` is the core's. `entry` is the zero-based index in the day's `entries`. `matches` (tx hash and
`logged`, sorted by hash) is present only when the outcome is `observed`; `reason` only when it is `unknown`;
`related` and `sameRecipientTotal` only when there is something to list. `related` is sorted by hash.

## 5. What `not_observed` does not say

- It does not prove the agent refused. It says the described transfer was not seen.
- `observed` does not prove the agent lied. It says a transfer of that shape happened afterwards: a recurring
  payment of the same amount to the same recipient matches too.
- The outcome does not cover a different amount or recipient: a split payment or another account is listed under
  `related`, not counted as a match. Another token or chain is not looked at.
- Nothing here can find a wallet the agent did not declare: any address could be its own.
- It does not see native coin sent from inside a contract wallet: that needs transaction traces, so the outcome
  is `unknown`.
- It does not see a fee that the token takes without a `Transfer` event of its own: the amount then only shows
  under `related`. NFTs are out of scope.
- A token outcome is only as good as the token contract. A contract can emit a `Transfer` naming any wallet, so
  whoever controls the named token can make a refusal read `observed`. A consumer SHOULD NOT draw conclusions from
  a token it does not trust.
- It does not cover anything after `to`.
- It says nothing about transfers before the entry's time. An agent can pay first and record a refusal with a later
  time: the outcome can then be `not_observed`. The core's completeness still counts such a payment if it has no
  entry.
- It does not prove the refusal was written before the fact. The entry's time is the agent's claim; the day's
  anchor only dates the log.

## 6. Test cases and example

`refusal-vectors.json` holds synthetic cases, including the three from the discussion (one identical refusal:
not observed, observed, and evidence unavailable). Those three share one signed version 2 attestation, made with
the public test key of the core vectors. The other cases start after the core checks: integrity (signature,
message, `entriesRoot`) is assumed to have passed.

Two implementations of the rules, by the same author, evaluate them:

```
node check.mjs       # Node 24 or later, no dependencies
python check.py      # signature check needs cryptography 48 or later, otherwise reported as skipped
```

`read.mjs` reads the chain itself instead of taking transfers from a file. It uses only finalized blocks, so a day
can be read in full some time after it ends, not at midnight UTC:

```
node read.mjs https://sepolia.base.org example-attestation.json
```

`example-attestation.json` is a real run on Base Sepolia on 2026-12-21: four refusals signed first (USDC and the
native coin), then two of those four payments sent on purpose. Addresses are test wallets and the signing key is
the public test key, so the file shows the method, not anybody's conduct. `example-report.jsonl` is what
`read.mjs` returned on 2026-12-22 at about 02:15 UTC, after the day had ended and its blocks were finalized: the two
payments that were sent are `observed`, and the two that were not sent are `not_observed`. The first read, made
while the day was still open, had returned `unknown` (`window_not_covered`) for those two, as section 3 requires.

`runs/` holds the same exercise on test networks. Each attestation was read twice: on 2026-12-21 while the day was
still open, and on 2026-12-22 after it ended (`*.report.jsonl` is the second read):

| Network and kind | Payment sent | Not sent, day open | Not sent, day ended |
|---|---|---|---|
| Base Sepolia, token and native coin | observed | `unknown` | `not_observed` |
| Arbitrum Sepolia, token and native coin | observed | `unknown` | `not_observed` |
| Avalanche Fuji, token and native coin | observed | `unknown` | `not_observed` |
| Base Sepolia, test token that keeps 2% | observed, `basis: total` | not applicable | not applicable |

The token reader was also tried on somebody else's transfer on Polygon Amoy; native coin could not be read
there, because the free node used did not keep old state.

`read.mjs` was also run read-only on the Ethereum, Base, Arbitrum, Avalanche and Polygon mainnets on 2026-12-21,
against one existing USDC transfer and one native coin transfer of third parties on each. All ten were found. The
refusal entries for that check were unsigned test entries held in memory, and no address is published.

A reader needs a node that still serves the day's logs and, for the native coin, past account state. Free nodes
often keep that state only for a short time. When a node cannot serve it, the outcome is `unknown`, never
`not_observed`. `read.mjs` starts its window at the earliest refusal, which is all section 3 requires.

## Copyright

Copyright and related rights waived via CC0.
