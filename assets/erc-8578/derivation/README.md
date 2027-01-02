# ML-KEM-1024 derivation fixtures

Author: Sirius (@siriusthemaster). Test material only: public BIP-39 test mnemonics, fixed label-hash
randomness, a placeholder verifier address and a placeholder account init code prefix. Nothing here
is a real key and nothing touches a network.

The fixtures let two wallets check that they derive the same ML-KEM-1024 keys, meta-addresses and
payment discovery results for the PQ Stealth Key Derivation draft and the PQ Stealth Account
Bootstrap draft (ethereum/ERCs pull 2406), on top of the ERC-8441 hybrid scheme with ML-KEM-1024.

## What a case covers

Positive cases: BIP-39 seed (PBKDF2, 2048 rounds), master and hardened nodes `m/5564/3/{0,1}/index`,
secp256k1 spending and viewing keys, ML-KEM-1024 `(d, z)` from the `ML-KEM-1024` HKDF component and the
resulting `ek` (1568 B), the 1634 B ERC-8441 meta-address, the 1687 B bootstrap meta-address and
`key_id`, then a sender step with pinned randomness (fixed ephemeral scalar and ML-KEM message `m`):
`epk`, `ct` (1568 B), `ss_ec`, `ss_pq`, hybrid `ss`, view tag, stealth key and address, bootstrap
`salt`, init code hash and counterfactual account address. The recipient then scans the announcement
and must accept it with the same `ss`.

Negative cases (each must be refused with the named code): `wrong_scheme`, `suite_mismatch`
(ML-KEM-768), `truncated_key` (1633 B and 1686 B meta), `invalid_ek` (FIPS 203 input check),
`bad_ciphertext_length`, `view_tag_mismatch`, `address_mismatch`, `bad_mode`.

`params.initcode_prefix` is a pinned stand-in because `ACCOUNT_INITCODE_PREFIX` is TBD in the draft.
The bootstrap account addresses are therefore stable test values, not the reference account.

## Run

```bash
node generate.mjs        # rewrites fixtures.json (deterministic)
node verify-node.mjs     # all positives pass, all negatives rejected with the expected code
node crosscheck.mjs      # re-derives with a different noble version
node selftest.mjs        # tampering is detected, generator is deterministic
node run-browser.mjs     # same fixtures in headless Chrome or Brave over a local static server
```

Needs Node 22. From the parent directory, install the pinned libraries:

```bash
npm i --prefix . @noble/curves@2.5.2 @noble/hashes@2.5.1 @noble/post-quantum@0.8.1 --no-save --no-package-lock
```

The optional cross-check uses older libraries, installed separately in this derivation directory:

```bash
npm i --prefix ./derivation --no-save --no-package-lock @noble/curves@1.9.8 @noble/hashes@1.8.2
node derivation/crosscheck.mjs
```

## In a browser or wallet

Serve the parent directory with any static server and open `derivation/index.html` in Chrome or Brave
(ES modules do not load from `file://`). The page prints PASS or FAIL per case. A wallet can instead import `runCase`
from `core.mjs`, pass its own primitives as `lib` (`hmac, sha256, sha512, expand, keccak_256,
sha3_256, secp256k1, ml_kem1024`), and feed it `fixtures.json`.
