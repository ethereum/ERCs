# hegota-devnet-2 explicit-target frame vectors

Author: Sirius (@siriusthemaster). Test material only: disposable placeholder addresses, no keys, no
network. Gas values are MODELLED from the EIP-8141 formulas, none was measured on a chain.

Rules modelled (hegota-devnet-2, ACDT 109 decision "Frame TX target field: always require explicit
address; empty target (maps to sender) disallowed"):

- Every frame carries an explicit 20-byte target. An empty target (`0x`, `null`, or a missing field)
  is rejected as `empty_target`. There is no fallback to `tx.sender`.
- The 20-byte zero target is rejected as `zero_target`. Other lengths are `bad_target_length`.
- A frame with the `APPROVE_EXECUTION` flag must name `tx.sender` as its target explicitly.
- `FRAME_TX_INTRINSIC_COST` is modelled at 9,000 gas (12,000 before). Per frame 475, data at 4 per
  token, calldata floor 64 per RLP byte of the frames, as in the EIP-8141 text.

The cases are the first-spend layouts of the PQ Stealth Account Bootstrap draft (self paid, MODE_AND,
sponsored, already deployed), using the account addresses of `../derivation/fixtures.json`. The
verifier and paymaster addresses are stand-ins. Each positive records the modelled intrinsic gas and
calldata floor under 9,000 and the modelled intrinsic and floor under 12,000. Each negative names the
expected code and frame index.

```bash
node generate.mjs     # rewrites fixtures.json (deterministic)
node verify-node.mjs  # positives pass, negatives rejected with the expected code and frame
node selftest.mjs     # tampering detected, empty and zero target never resolve, generator deterministic
node crosscheck.mjs   # cost model vs a second local oracle (EELS-derived vectors), skipped if absent
node run-browser.mjs  # same cases in headless Chrome over a local static server
```

Needs Node 22, no dependencies. A client can import `runCase` from `core.mjs` or read `fixtures.json`.
