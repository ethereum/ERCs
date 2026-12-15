# Reference implementation — Token-Bound Task Tenders (ERC-8414)

This directory is the complete, self-contained reference implementation for ERC-8414.
Everything needed to reproduce the test vectors is vendored here.

A reference deployment of `TaskToken` exists on Sepolia at
`0xA62059A498E40C4Ae4aF926E2B00C1Ff122bDdb7`. It predates the admission slot, so it
reports the earlier `ITaskTender` identifier; the vectors below do not depend on the
kernel revision, and every hash in them is checkable against it on-chain.

## Contents

- `contracts/` — `ITaskToken`, `ITaskTender`, `ITaskVerifier`, `ITaskAdmission`,
  `IOnchainTaskDocument`; a self-contained `TaskToken` deploying one locked `TaskVault` per
  token (native and ERC-20 settlement), with the optional admission slot fixed at mint;
  `verifiers/HashlockVerifier.sol` — stock verifier for permissionless machine settlement;
  `judgment/JuryPanel.sol` — K-of-N reference judging authority with a voting window and
  timeout default
- `tools/task-pack/` — zero-dependency Python packer / verifier (`pack.py`, `tom.py`,
  `verify.py`) for the deterministic DAG-CBOR TaskRoot encoding, byte-compatible with the
  ERC-8338 toolchain
- `schemas/` — JSON Schemas for the task manifest, the fulfillment descriptor, and the
  confidentiality descriptor
- `test/` — Foundry suite: `TaskToken.t.sol`, `TaskTokenCoverage.t.sol`;
  `AdmissionSlot.t.sol` (fail-closed on revert, empty, non-boolean and oversized policy
  answers, no state writes during admission, nothing reserved or paced on refusal, bounded
  policy gas, mint-time interface check); `VersionLockedSettlement.t.sol` (a policy in the
  slot binds eligibility to the task version: a delivery admitted at one version settles
  after an update, while later submissions, including after earlier content is restored,
  are refused)
- `vectors/` — frozen test vectors (`public-v1`, `update-v2-companion-only` with constant
  `tdHash`, `confidential-v1`) plus `path-negative-tests.json`; reproducible byte-for-byte
  by independent implementations. `KEY.demo` files are NON-CRYPTOGRAPHIC TEST keys;
  `x-test-sha256-xor-stream-v1` is a TEST profile — never use it in production.

Build settings: solc 0.8.24, optimizer on with 1 run, via-IR. `TaskToken` compiles to
20,212 bytes of runtime code, 4,364 under the EIP-170 limit.
The admission policy is called with `ADMISSION_GAS = 100_000`.

Interface IDs (compiler-verified, solc 0.8.24):
`ITaskToken = 0xcdaeb26d` · `ITaskTender = 0xeff5638b` · `ITaskVerifier = 0x9977db15` · `ITaskAdmission = 0x1262f0b4` · `IOnchainTaskDocument = 0xeb078d05`

The admission tests and the version-lock suite were contributed by Ted (@haot3x).

Reference quality, unaudited — audit before mainnet use with real value.
Released under CC0.
