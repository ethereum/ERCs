---
eip: 8551
title: Verifiable Inference and Action Gating
description: Contracts can verify off-chain model inference claims and gate actions using explicit assurance classes.
author: Abdelhamid Bakhta (@AbdelStark)
discussions-to: https://ethereum-magicians.org/t/erc-tbd-verifiable-inference-and-action-gating/30687
status: Draft
type: Standards Track
category: ERC
created: 2026-12-03
requires: 165, 712
---

## Abstract

This specification defines a verification boundary for off-chain machine learning inference claims on Ethereum and an optional state-machine pattern for contracts acting on verified results, independent of the model architecture and proving system. It introduces a canonical `InferenceClaim` struct with an [EIP-712](./eip-712.md) struct digest (`claimDigest`) binding `modelCommitment`, `inputCommitment`, `outputCommitment`, `policyCommitment`, and `context`, alongside a machine-readable `AssuranceClass` enum (`Unverified`, `ValidityProof`, `WrappedValidityProof`, `Optimistic`, `TeeAttested`, `SignerAttested`) so contracts can enforce trust assumptions on-chain. On top of those types, it defines a synchronous [ERC-165](./eip-165.md) verifier interface (`IInferenceVerifier`), an optional asynchronous settlement extension (`IAsyncInferenceVerifier`), and an optional action-gating interface (`IInferenceActionGate`) with bounded proof windows, permissionless fallbacks, and epoch-isolated config timelocks.

## Motivation

When a contract consumes off-chain model scores without a canonical verification boundary, operators can swap model weights, alter quantization or decoding settings, change input serialization, or replay an old verdict against a new action. Existing proposals leave gaps for general contract gating:

- [ERC-7007](./eip-7007.md) inherits [ERC-721](./eip-721.md) and targets NFT content. Its `verify(prompt, aigcData, proof)` signature omits `modelCommitment`, `policyCommitment`, and replay `context`, passes raw prompt and output bytes in calldata, and hides validity proofs and optimistic assertions behind one boolean.
- Agent coordination sits in [ERC-8004](./eip-8004.md), where the proposed validation registry records scores while leaving the underlying verification mechanism and assurance level to each validator.
- For direct model verification, [ERC-7992](./eip-7992.md) hardcodes SNARK `circuitHash` and `vkHash` fields, allows mutable `updateModel` overwrites under active identifiers, and omits numerical policy binding, replay context, assurance disclosure, and asynchronous settlement.

Proof size and proving time vary across inference systems. For example, [EIP-7623](./eip-7623.md) sets a floor of 40 gas per nonzero calldata byte, so a 1 MiB nonzero proof payload alone would require 41,943,040 gas before intrinsic gas. That exceeds the 16,777,216 per-transaction gas cap in [EIP-7825](./eip-7825.md). Verification may therefore need an outer proof, aggregation, or multiple transactions. When a prover stalls or a claim is challenged, a contract also needs a way to resolve the pending action after a deadline.

[ERC-8183](./eip-8183.md) provides a concrete use case. An agentic commerce job can name a smart contract as its evaluator. That evaluator can check inference evidence about the provider's submission before deciding whether to release the escrow or refund the client.

## Specification

The key words "MUST", "MUST NOT", "REQUIRED", "SHALL", "SHALL NOT", "SHOULD", "SHOULD NOT", "RECOMMENDED", "NOT RECOMMENDED", "MAY", and "OPTIONAL" in this document are to be interpreted as described in [RFC 2119](https://www.rfc-editor.org/rfc/rfc2119) and [RFC 8174](https://www.rfc-editor.org/rfc/rfc8174). The complete normative Solidity types, library, and interfaces live in [VerifiableInference.sol](../assets/eip-0/VerifiableInference.sol).

### Enumerations

The following enumerations MUST be ABI-encoded as `uint8` wherever their respective interfaces use them:

| `AssuranceClass` | Value | Guarantee established |
| :--- | ---: | :--- |
| `Unverified` | `0` | None; reserved for failed checks, unset records, and local test mocks. |
| `ValidityProof` | `1` | Direct mathematical validity proof of model evaluation under circuit assumptions. |
| `WrappedValidityProof` | `2` | Validity proof of an outer zkVM or recursion circuit running an inner inference verifier. |
| `Optimistic` | `3` | Bonded assertion finalized after an unchallenged fraud-proof dispute window. |
| `TeeAttested` | `4` | Hardware enclave signature backed by a verified measurement and attestation quote. |
| `SignerAttested` | `5` | Signature from an authorized EOA, multisig, or staked operator committee. |

In `uint8` bitmasks, bit `c` (`uint8(1) << c`) denotes `AssuranceClass(c)`. Alongside `AssuranceClass`:

- `SettlementStatus`: `None (0)`, `Pending (1)`, `Disputed (2)`, `Settled (3)`.
- `ActionStatus`: `None (0)`, `Pending (1)`, `SettledByProof (2)`, `FallbackTriggered (3)`, `Cancelled (4)`.

### Canonical claim structure, digest, and field encoding

`InferenceClaim` is an ordered tuple of five `bytes32` commitments: `(bytes32 modelCommitment, bytes32 inputCommitment, bytes32 outputCommitment, bytes32 policyCommitment, bytes32 context)`. They bind model weights and architecture, canonical serialized inputs, canonical serialized outputs, numerical quantization or decoding policy, and domain replay scope. `claimDigest` MUST equal its EIP-712 `hashStruct`:

```text
INFERENCE_CLAIM_TYPEHASH = keccak256("InferenceClaim(bytes32 modelCommitment,bytes32 inputCommitment,bytes32 outputCommitment,bytes32 policyCommitment,bytes32 context)")
                         = 0x73d1bbebd7da8c2dd4802331c51ea06695dadc30ba44a5e548f80e4c6e8082de
claimDigest = keccak256(abi.encode(INFERENCE_CLAIM_TYPEHASH, modelCommitment, inputCommitment, outputCommitment, policyCommitment, context))

ACTION_CONTEXT_TYPEHASH  = keccak256("InferenceActionContext(uint256 chainId,address consumer,bytes32 actionId)")
                         = 0x015b102bd856f6d3a94667ac45a2c60699ccf5663753c43a4cd05e57395bfb31
actionContext(consumer, actionId) = keccak256(abi.encode(ACTION_CONTEXT_TYPEHASH, block.chainid, consumer, actionId))
```

Single-use action-bound claims MUST use a non-zero `context` binding `block.chainid`, `consumer`, and `actionId`, and SHOULD compute it with `actionContext`. Reusable content-addressed claims over immutable inputs MUST set `context = bytes32(0)`. Stateful per-action gates MUST require a non-zero `context`, or else enforce `(inputCommitment, outputCommitment)` uniqueness in storage.

Verifiers over prime scalar fields `F_r` with `r < 2^256` (including BN254 via [EIP-196](./eip-196.md) and [EIP-197](./eip-197.md), and BLS12-381 via [EIP-2537](./eip-2537.md)) MUST NOT reduce `uint256(claimDigest) mod r` unchecked. They MUST either split `claimDigest` into canonical limbs `< r` (`hi = uint256(claimDigest) >> 128`, `lo = uint256(claimDigest) & ((1 << 128) - 1)` for `r > 2^128`) while checking `limb < r`, or commit `claimDigest` inside a hashed public-values journal retaining at least `253` bits of preimage resistance. The verifier MUST check that the proof public inputs or journal bind the full `claimDigest`.

### Core synchronous verifier (`IInferenceVerifier`, `0x3479cc03`)

Every compliant verifier MUST implement ERC-165 (`0x01ffc9a7`) and `IInferenceVerifier` (`0x3479cc03`):

```text
function verifyInference(bytes32 claimDigest, bytes calldata evidence) external view returns (bool valid, AssuranceClass assurance);
function supportedAssuranceClasses() external view returns (uint8 mask);
```

1. `verifyInference` MUST be `view` or `pure` (`STATICCALL`-safe). On failure it MUST return `(false, AssuranceClass.Unverified)` or revert.
2. A verifier MUST return only a supported, nonzero assurance class on success. Bit `0` of `supportedAssuranceClasses()` MUST be `0`.
3. EIP-712 `SignerAttested` and `TeeAttested` verifiers SHOULD verify signatures over `\x19\x01 || domainSeparator || claimDigest` (binding `chainId` and `verifyingContract = address(this)`). Verifiers recovering a secp256k1 signer MUST enforce the [EIP-2](./eip-2.md) lower-half `s` bound (`uint256(s) <= 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0`). Signer-attested verifiers SHOULD support [ERC-1271](./eip-1271.md) contract signers.

### Optional asynchronous verifier (`IAsyncInferenceVerifier`, `0x5f497785`)

Multi-transaction, batch-aggregated, blob-backed, or challenge-window verifiers MAY implement `IAsyncInferenceVerifier` (`0x5f497785`), inheriting `IInferenceVerifier`:

```text
error DirectInitiationUnsupported();
event InferenceSettlementInitiated(bytes32 indexed claimDigest, AssuranceClass indexed targetAssurance, uint64 resolvesAt, bytes32 settlementRef);
event InferenceClaimSettled(bytes32 indexed claimDigest, AssuranceClass indexed assurance, bytes32 indexed settlementRef);
event InferenceClaimDisputed(bytes32 indexed claimDigest, address indexed challenger, bytes32 reasonRef);
function initiateSettlement(bytes32 claimDigest, bytes calldata payload) external payable returns (bytes32 settlementRef, uint64 resolvesAt);
function getSettlementStatus(bytes32 claimDigest, bytes calldata evidence) external view returns (SettlementStatus status, AssuranceClass assurance, uint64 finalizedAt);
```

1. `supportsInterface` MUST return `true` for `0x01ffc9a7`, `0x3479cc03`, and `0x5f497785`.
2. `verifyInference` MUST NOT return `valid == true` while status is `None`, `Pending`, or `Disputed`. Once `Settled`, `getSettlementStatus` MUST return `(SettlementStatus.Settled, assurance, finalizedAt)` and `verifyInference` MUST return `(true, assurance)`.
3. Batch-only verifiers MAY revert in `initiateSettlement` with `DirectInitiationUnsupported()`, emit `InferenceClaimSettled(bytes32(0), assurance, batchRoot)` upon batch verification, and verify Merkle witnesses in `evidence`.
4. Optimistic verifiers MUST enforce `resolvesAt > block.timestamp` at initiation, and MUST permit a valid fraud proof to prevent finalization during the challenge window. A blob-backed dispute MUST finish before the chain's minimum blob retention period expires, measured from blob inclusion.

### Optional proof-gated consumer (`IInferenceActionGate`, `0x3aa454ab`)

Contracts gating state transitions on verified claims MAY implement `IInferenceActionGate` (`0x3aa454ab`). Implementations MUST support the gate interface ID through ERC-165:

```text
error ActionNotFound(bytes32 actionId);
error ActionNotPending(bytes32 actionId, ActionStatus currentStatus);
error ProofWindowExpired(bytes32 actionId, uint64 deadline, uint64 currentTimestamp);
error ProofWindowNotExpired(bytes32 actionId, uint64 deadline, uint64 currentTimestamp);
error InvalidInferenceVerification(bytes32 claimDigest);
error DisallowedAssuranceClass(AssuranceClass actual, uint8 allowedMask);
error InvalidAssuranceMask(uint8 mask);
error InvalidVerifierContract(address verifier);
error ConfigTimelockNotElapsed(uint64 activatesAt, uint64 currentTimestamp);

event InferenceActionQueued(bytes32 indexed actionId, uint32 indexed configEpoch, bytes32 inputCommitment, uint64 deadline);
event InferenceActionSettled(bytes32 indexed actionId, bytes32 indexed claimDigest, bytes32 outputCommitment, AssuranceClass assurance);
event InferenceActionFallback(bytes32 indexed actionId, uint64 triggeredAt);
event InferenceGateConfigProposed(
    uint32 indexed nextEpoch, address indexed verifier, bytes32 modelCommitment,
    bytes32 policyCommitment, uint8 allowedAssuranceMask, uint64 gracePeriod, uint64 activatesAt
);
event InferenceGateConfigApplied(
    uint32 indexed epoch, address indexed verifier, bytes32 modelCommitment,
    bytes32 policyCommitment, uint8 allowedAssuranceMask, uint64 gracePeriod
);

function settleAction(bytes32 actionId, bytes calldata output, bytes calldata evidence) external;
function triggerFallback(bytes32 actionId) external;
function claimDigestOf(bytes32 actionId, bytes calldata output) external view returns (bytes32);
function getActionState(bytes32 actionId)
    external view returns (ActionStatus status, uint32 configEpoch, bytes32 inputCommitment, uint64 deadline);
```

1. Queueing MUST snapshot `inputCommitment` from on-chain state (or a verified state root), `deadline = queuedAt + gracePeriod` (`gracePeriod > 0`), and the active `configEpoch`.
2. `claimDigestOf` MUST reconstruct the same digest that `settleAction` verifies. Both MUST use the queued input and configuration epoch and derive `outputCommitment` from the canonical output bytes according to the policy. An unknown action MUST report `None` through `getActionState` and MUST revert with `ActionNotFound` in `claimDigestOf`.
3. Any caller MAY call `settleAction` for a pending action through its deadline, inclusive. The gate MUST use the verifier and allowed assurance mask from the queued epoch. It MUST reject invalid evidence and disallowed assurance classes, including `Unverified`. A successful call MUST enter `SettledByProof` and emit `InferenceActionSettled`. Replay protection MUST use action status or claim identity and hold across alternate encodings of the evidence.
4. Once `block.timestamp > deadline` while `Pending`, `triggerFallback` MUST let any caller execute a deterministic fallback without a proof. A successful call MUST enter `FallbackTriggered` and emit `InferenceActionFallback`. Terminal actions MUST NOT be settled or fall back again.
5. Configuration updates MUST enforce a nonzero timelock (`configDelay > 0`) and increment `configEpoch` so queued actions remain bound to their original epoch.

## Rationale

### Claim granularity, EIP-712 hashing, and scalar field bounds

Separating `inputCommitment` from `outputCommitment` supports both tensor classifiers and token-buffer language models. It also lets a consumer store one 32-byte `inputCommitment` at queue time, before any model output exists. Requiring `policyCommitment` pins IEEE 754 rounding, fixed-point scales, lookup tolerances, or greedy exact-match decoding rules so non-associative GPU reductions cannot flip verdicts for the same weights and inputs. Hashing the five `bytes32` words with `INFERENCE_CLAIM_TYPEHASH` (`192` B, `66` gas `KECCAK256`; `actionContext` hashes `128` B for `54` gas) equals EIP-712 `hashStruct` directly, so hardware wallets and enclaves can sign named fields without double-hashing.

A uniform 256-bit `keccak256` digest exceeds the BN254 scalar modulus (`r = 21888242871839275222246405745257275088548364400416034343698204186575808495617`, `~2^253.60`) with probability `81.10%` (`1 - r / 2^256`), and exceeds BLS12-381 `r` (`0x73eda753299d7d483339d80809a1d80553bda402fffe5bfeffffffff00000001`, `~2^254.86`) with probability `54.72%`. Passing two 128-bit limbs through `toFieldLimbs128` keeps `bytes32 claimDigest` proof-system-agnostic. On BN254 Groth16, the extra public input adds one `ecMul` (`6,000` gas) and one `ecAdd` (`150` gas), totaling `6,150` gas under [EIP-1108](./eip-1108.md).

Small quantized Halo2-KZG tensor classifiers can still skip in-circuit `keccak256` by passing `abi.encode(claim, publicInputElements, publicOutputElements, snarkProof)` inside `evidence`. The Solidity adapter checks `hashClaim(claim) == claimDigest` along with the pinned `(modelCommitment, policyCommitment)`, hashes the field elements on-chain against `(inputCommitment, outputCommitment)`, and passes native field elements plus `toFieldLimbs128(claim.context)` to the SNARK verifier.

### Assurance classes and asynchronous settlement

Returning `AssuranceClass` alongside `valid` lets consumers select which trust assumptions their application accepts. A wrapped proof depends on the inner verifier, the program that runs it, and the outer proof system. Enclave attestations depend on the attestation chain and measured program. Signer attestations depend on the authorized keys and signing policy. The enum identifies the mechanism and leaves acceptance to the consumer.

The synchronous interface lets stateless verifiers validate compact evidence directly. The optional asynchronous interface lets a verifier first finalize a batch or complete a dispute window. A caller can then use the same `verifyInference` entry point to check a settled record or present a batch inclusion witness.

## Backwards Compatibility

This proposal defines new ERC-165 identifiers (`0x3479cc03`, `0x5f497785`, `0x3aa454ab`) and introduces no breaking changes. `InferenceClaims.hashClaim` produces standard EIP-712 `hashStruct` digests that can be used to construct the typed-data digest for ERC-1271 wallets. View callers can pair `IInferenceVerifier` with [ERC-3668](./eip-3668.md) off-chain lookups. ERC-7007 tokens can delegate `verify` to `IInferenceVerifier` with pinned model and policy commitments, [ERC-7579](./eip-7579.md) account hooks and validators can implement `IInferenceActionGate` to screen executions, and validators in the proposed ERC-8004 validation registry could store `claimDigest` as `responseHash` and indicate the assurance class in the string `tag`.

### ERC-8183 evaluator example

The client can designate an evaluator contract at job creation. The evaluator pins the verifier, model, evaluation policy, and accepted assurance classes for the job. Once the job is `Submitted`, it derives `inputCommitment` from the authenticated deliverable commitment and the job's evaluation inputs. If the escrow only emits the deliverable commitment, an authenticated `afterAction` hook for `submit` can record it for the evaluator to read on-chain. The evaluator binds the claim to the chain and evaluator address with `actionContext(address(this), keccak256(abi.encode(escrow, jobId)))`.

Before `expiredAt`, the evaluator passes the expected digest and submitted evidence to `IInferenceVerifier` and checks that verification succeeded with an accepted assurance class. It applies the job's decision rule to the verified output and forwards `claimDigest` as the optional `reason` on `complete` or `reject`. If acceptable evidence never arrives, the job can use ERC-8183's existing `claimRefund` path at expiry. This integration is optional and uses the existing escrow interface.

## Test Cases

A conforming implementation produces the following identifiers and digest.

- Interface IDs: `IInferenceVerifier = 0x3479cc03`, `IAsyncInferenceVerifier = 0x5f497785`, `IInferenceActionGate = 0x3aa454ab`.
- For `modelCommitment = bytes32(uint256(1))`, `inputCommitment = bytes32(uint256(2))`, `outputCommitment = bytes32(uint256(3))`, `policyCommitment = bytes32(uint256(4))`, and `context = bytes32(0)`, `hashClaim` equals `0x17a7b7af8c89505f5ab74c6233a7fc4d862ac9df4fa5e6986bb7d7caf56b6852` (`hi = 0x17a7b7af8c89505f5ab74c6233a7fc4d`, `lo = 0x862ac9df4fa5e6986bb7d7caf56b6852`).

## Reference Implementation

[ZkVmWrappedVerifier.sol](../assets/eip-0/reference/ZkVmWrappedVerifier.sol) adapts wrapped zkVM proofs. The [signer verifier](../assets/eip-0/reference/Eip712SignerVerifier.sol) checks EIP-712 attestations from externally owned accounts. [AsyncSettlementVerifier.sol](../assets/eip-0/reference/AsyncSettlementVerifier.sol) demonstrates asynchronous settlement and Merkle inclusion. [ReferenceWithdrawalGate.sol](../assets/eip-0/reference/ReferenceWithdrawalGate.sol) implements an ETH withdrawal gate with reserved-balance accounting, assurance bitmask checks, a minimum fallback review period, and timelocked configuration epochs.

The asynchronous example delegates dispute and batch decisions to privileged addresses. A production verifier needs a fraud-proof mechanism or batch proof validation before it can report the corresponding assurance class. The wrapped example requires an underlying proof verifier and a pinned verification key.

## Security Considerations

### Soundness versus model accuracy

The assurance class determines what a verified claim establishes about evaluation of the committed weights and inputs under the committed policy. Model accuracy and feature completeness require separate evaluation. When weights are public, an attacker can search candidate inputs offline until finding an adversarial bypass. Value-bearing gates should combine verified inference with rate limits, reserved-balance caps, or human review locks.

### Bytecode trust and assurance spoofing

`STATICCALL` blocks state mutation during verification. A verifier can still make read-only callbacks or falsely return `(true, AssuranceClass.ValidityProof)`. A verifier behind an upgradeable proxy can also change the behaviour of an already queued epoch. Governance must audit `verifier` bytecode before activation, keep bit `0` (`Unverified`) cleared in the assurance mask, enforce `configDelay > 0`, and isolate pending actions by `configEpoch`.

### Field aliasing and proof malleability

Unchecked `uint256` SNARK inputs allow `d` and `d + r` (`< 2^256`) to alias modulo `r`, so verifiers must enforce `limb < r`. Because sumcheck transcripts and unnormalized encodings can carry malleable padding bytes, consumers need to key replay protection on action status or claim identity.

### Input canonicality, solvency, and late fallbacks

Consumers must snapshot canonical tensor or token-ID commitments at queue time so intra-block balance drift and subword tokenization quirks cannot alter what gets evaluated. Vault-style gates must also reserve queued liabilities (`reservedBalance`) so fast-path payouts cannot leave locked actions insolvent, and bound fallback review locks by `max(queuedAt + lockPeriod, block.timestamp + minReviewPeriod)` so delayed `triggerFallback` calls cannot shrink human review windows.

### Weight setup, privacy, and blob pruning

Multi-hundred-billion-parameter weight commitments only amortize across fixed `modelCommitment` epochs. Data published in calldata or blobs is public. A commitment to a low-entropy value can also reveal it through guessing unless it uses a suitable blinding salt. A blob-backed dispute can become unchallengeable if the data needed by challengers is pruned before the dispute ends. The challenge period and all response rounds need to fit within the chain's retention window.

## Copyright

Copyright and related rights waived via [CC0](../LICENSE.md).
