# Bootstrap receipt verification vectors

Author: Sirius (@siriusthemaster). Test material only: disposable placeholder addresses, no keys, no
network, no chain was read. The receipt object is a local model for these vectors, not a
protocol-defined structure. Gas values inside receipts are illustrative and MODELLED.

A receipt records the outcome of the first spend of the PQ Stealth Account Bootstrap draft: chain id,
sender account, nonce, per-frame status, the account runtime size and sha256 observed after the
transaction, and the transfer recipient and amount. The receipt `id` is the sha256 of the canonical
JSON of every other field, so any edit after the fact is caught as `receipt_id_mismatch`.

The verifier checks in a fixed order, so every case has exactly one reason code:
shape, chain, id integrity, replay, account, frame status, runtime size, runtime hash, recipient, amount, balance delta.

| reason | meaning |
| --- | --- |
| `ok` | accepted |
| `bad_receipt_shape` | missing field, bad version, empty frames, non-lowercase address, non-canonical decimal |
| `wrong_chain` | chain id differs from the expected one (other devnet, chain id 1) |
| `receipt_id_mismatch` | body edited after the id was computed |
| `replayed_receipt` | id already in the accepted set |
| `wrong_account` | sender is not the expected account |
| `frame_failed` | a frame has status 0; the lowest failing index is reported |
| `runtime_size_mismatch` | runtime size differs from the pinned size (183 bytes for the stand-in) |
| `runtime_hash_mismatch` | same size, different code (sha256 differs) |
| `wrong_recipient` | transfer went to another address |
| `wrong_amount` | amount differs from the expectation |
| `transfer_not_executed` | every frame reports success but the recipient balance did not move (SENDER caller guard case, ERCs pull 2406) |
| `balance_delta_mismatch` | recipient balance moved by an amount other than the expected one |

Frame status alone is never transfer evidence. The receipt carries `transfer.recipient_balance_before` and `_after`, and the delta must equal the expected amount exactly. `statusOnlyAccepts` in `core.mjs` is a deliberately weak oracle used only by `sender-guard.test.mjs` to show that a status-only check accepts the guard case.

The runtime is a deterministic 183 byte stand-in, not the real account runtime. Once the account
contract is final, replace `runtime` in `generate.mjs` and the pinned size and hash follow.
Accounts come from `../derivation/fixtures.json`, frame layouts match `../frames`.

```bash
node generate.mjs     # rewrites fixtures.json (deterministic; refuses to write if its own verifier disagrees)
node verify-node.mjs  # positives accepted, every negative rejected with the stated reason
node selftest.mjs     # tampering detected, replay stateful, every reason code covered, generator deterministic
node sender-guard.test.mjs  # status-only check wrongly accepts the guard case, evidence check rejects it
node run-browser.mjs  # same cases in headless Chrome over a local static server
```

Needs Node 22, no dependencies. A client can import `verifyReceipt` or `runCase` from `core.mjs`.
