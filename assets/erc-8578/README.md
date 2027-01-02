# Shared interop suite

Author: Sirius (@siriusthemaster). Test material only: disposable placeholders and public test
mnemonics, no real keys, no network. Nothing here is deployed on mainnet.

Suite version: 1.0.0. Pinned devnet: `hegota-devnet-2` (the frame vectors model its rules; gas values
are MODELLED, none was measured on a chain). Nothing in the suite talks to a devnet or any RPC.

## Installation and checks

From the root of the ERCs repository:

```bash
cd assets/erc-8578
npm i --prefix . @noble/curves@2.5.2 @noble/hashes@2.5.1 @noble/post-quantum@0.8.1 --no-save --no-package-lock
node run.mjs                 # manifest, Node suites, headless browser
node run.mjs --node-only     # skip the browser step
node run.mjs --browser-only  # manifest and browser step only
node manifest.mjs            # verify the sha256 manifest alone
```

Needs Node 22 and, for the browser step, Chrome or Brave (`BROWSER=/path/to/binary` to override). The
derivation checks need @noble/curves 2.5.2, @noble/hashes 2.5.1 and @noble/post-quantum 0.8.1, installed
with the npm i command above. The frame and receipt checks need no packages. Exit code 0 only if every step passes. Reference run: 13 steps with `verify/`, 68 cases, all PASS in
Node and in headless Chrome.

## Suites

| Folder | Cases | Covers |
| --- | --- | --- |
| `derivation/` | 14 | ML-KEM-1024 key derivation, meta-addresses, hybrid sender and scanner steps, negatives with named codes |
| `frames/` | 18 | explicit-target frame layouts for the first spend, modelled intrinsic gas under 9,000 and 12,000, empty and zero target negatives |
| `receipts/` | 36 | bootstrap receipt verification: runtime size and sha256 pin, replay, chain, balance delta (SENDER caller guard negative) |

Each suite folder has its own README with the rules it models.

## Fixture format

Every `fixtures.json` is one JSON object with `author`, a note, the pinned parameters and a `cases`
array. Each case has a stable `id`, a `kind` (`positive` or `negative`) and a `why` or description.
The case body differs per suite, so read the suite README before writing a client:

| Suite | Negative case carries | Refusal is named by |
| --- | --- | --- |
| `derivation/` | `base`, `base_input`, `announcement` | `expect_error` |
| `frames/` | `tx` (frames with explicit targets) | `expected.code` and `expected.frame` |
| `receipts/` | `receipt` | `expected.reason` (and `expected.frame` where relevant) |

A positive must be accepted. A negative must be refused with exactly the named code, so a client that
refuses for a different reason fails the case. Inputs are plain hex strings, decimal strings and small
objects; no binary files. The reference check for a case is `runCase(case, fixtures)` in the suite's
`core.mjs`. A client in another language reads `fixtures.json` and implements the same checks.

## Strict schema and round-trip negatives (C-264)

```bash
node verify/validate.mjs            # strict closed schema over all fixtures and MANIFEST.json
node verify/roundtrip-negative.mjs  # three passes, 1288 checks, local and deterministic
```

`verify/schema.mjs` is a dependency-free validator: every object is closed, hex is lower-case and exact-length
(ML-KEM-1024: ek 1568 B, ct 1568 B, meta 1634 B or 1687 B), every positive frame needs an explicit non-zero
20-byte target, every positive receipt needs a matching balance delta. `roundtrip-negative.mjs` runs three passes:
(1) shipped fixtures pass and 40 mutated fixture files are refused, (2) compact, pretty and reversed-key JSON round
trips keep the data and every reference verdict, (3) generated negatives (ML-KEM-1024 length, tag, scheme and mode
mutants; empty, null, missing, zero, 19, 21 byte targets in every frame; SENDER guard zero delta, partial, excess and
negative delta, failed frames, tampered ids, replays, malformed shapes) must each be refused with exactly the named code.

## Manifest

`MANIFEST.json` lists the sha256 of the raw bytes of each `fixtures.json`, its case count, the suite
version and the pinned devnet name. `manifest.mjs` fails on a changed, missing or unlisted fixture
file. After a deliberate regeneration run `node manifest.mjs --write` and commit the
new manifest together with the fixtures.

## Reproducing the fixtures

Each suite has a deterministic `generate.mjs`. Regenerating must leave `git diff` empty (the suite
selftests check determinism).
