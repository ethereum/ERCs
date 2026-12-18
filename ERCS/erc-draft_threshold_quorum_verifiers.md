---
title: Threshold Quorum Verifiers
description: A contract interface for verifying that distinct members of a committed roster approved an action digest under a threshold policy
author: Samuele Martinalli (@bernalli)
discussions-to: https://ethereum-magicians.org/t/proposal-for-a-threshold-quorum-verifier-interface-iquorumverifier/30833
status: Draft
type: Standards Track
category: ERC
created: 2026-12-18
requires: 165, 1271
---

## Abstract

This proposal defines `IQuorumVerifier`, a read-only interface for checking whether distinct members of a committed roster approved a 32-byte action digest. A verifier checks a proof against the roster commitment, digest and threshold policy. It returns a boolean. The application controls which statement it accepts and when an approval can be used.

## Motivation

A council may require nine members to approve an upgrade and a different threshold to pause a system. Both decisions can involve the same keys. An integration must make clear which roster, action and rule it checked, even when a proof system combines them into a single hash.

A common call lets accounts and executors supply those inputs explicitly. It also lets a contract signer translate a quorum decision into a signature validation result without implementing the proof system itself.

## Specification

The key words "MUST", "MUST NOT", "REQUIRED", "SHALL", "SHALL NOT", "SHOULD", "SHOULD NOT", "RECOMMENDED", "NOT RECOMMENDED", "MAY", and "OPTIONAL" in this document are to be interpreted as described in RFC 2119 and RFC 8174.

### Interface and discovery

```solidity
// SPDX-License-Identifier: CC0-1.0
pragma solidity 0.8.30;

interface IERC165 {
    function supportsInterface(bytes4 interfaceId) external view returns (bool);
}

interface IQuorumVerifier is IERC165 {
    function verifyQuorum(bytes32 rosterRoot, bytes32 actionDigest, uint256 policy, bytes calldata proof)
        external
        view
        returns (bool);
}
```

A verifier MUST implement [ERC-165](./eip-165.md). The selector of `verifyQuorum(bytes32,bytes32,uint256,bytes)` is `0xcf61b5e4`. It is the only function declared directly by `IQuorumVerifier`, so its selector is also the interface identifier. The inherited selector is excluded.

`supportsInterface` MUST return `true` for `0x01ffc9a7` and `0xcf61b5e4` and `false` for `0xffffffff`.

### Inputs

| Input | Meaning |
| --- | --- |
| `rosterRoot` | Commitment to the eligible members, their identities and any weights used by the policy |
| `actionDigest` | Exact 32-byte value approved by the members |
| `policy` | Verifier-defined 256-bit encoding of the threshold rule and any associated parameters |
| `proof` | Evidence for this particular combination of roster, digest and policy |

A verifier MUST specify its member identity rule, roster commitment, policy encoding, proof format and any constraints on the digest preimage. These conventions form its verification profile. Profiles MAY use different signature schemes and proof systems.

### Verification

For supported inputs and sufficient resources, the verifier MUST return `true` if and only if the proof establishes all of the following.

1. Every counted approval belongs to a member of the committed roster and covers exactly `actionDigest`.
2. Each distinct member contributes at most once.
3. The contributions satisfy `policy`. In count mode each member contributes one. In weighted mode each member contributes its authenticated weight.

The verifier MUST bind all three public inputs. Changing any one of them while retaining the proof MUST invalidate the proof, subject to the profile's cryptographic assumptions. Unsupported policies and malformed proofs MUST NOT be accepted. Verifiers SHOULD return `false` for these inputs and for failed verification.

Verification MUST NOT modify state. Given sufficient resources and unchanged code, the result MUST depend only on the inputs and fixed verifier configuration. It MUST NOT depend on the caller, block context or mutable application state. A verifier relying on helper contracts MUST ensure that the code implementing its verification rules cannot change undetected.

### Consumers

The consumer MUST select a trusted verifier and obtain the expected roster and policy independently of the untrusted proof. It MUST derive or authenticate the expected digest independently as well. Before relying on the verifier, the consumer MUST reject an address with empty code or a 23-byte delegation indicator beginning with `0xef0100`. It SHOULD pin and recheck the verifier's runtime code hash.

The consumer MUST accept only a successful static call returning exactly 32 bytes whose unsigned integer value is one. A revert, an empty response, an extra word or any other value MUST be treated as failure.

For one-time actions, the application MUST bind the chain, authorizing account or executor, action contents and a nonce or unique action identifier into the approved digest. It MUST enforce replay protection at execution and MUST NOT use proof bytes or their hash as a replay key. Failed verification MUST NOT consume an authorization.

An [ERC-1271](./eip-1271.md) signer using a quorum as its sole authorization rule MUST return `0x1626ba7e` from `isValidSignature(bytes32,bytes)` if verification succeeds. On a completed negative check it MUST return a different value. The example uses `0xffffffff`. Signature validation MUST NOT consume a nonce.

## Rationale

Explicit arguments let a reviewer see the application's chosen roster and policy at the call site. A verifier that expects a statement hash can derive it internally. A single policy word accommodates a threshold, a mode and an epoch while leaving the bit layout to each profile.

A boolean keeps the verifier usable by executors and contract signers alike. [ERC-7913](./eip-7913.md) could represent a roster and policy as an opaque key. This interface makes the two inputs separately visible and defines how distinct approvals contribute to a threshold.

## Backwards Compatibility

Existing accounts and verifiers need no changes. An adapter can expose this interface over a verifier with a different ABI. A change of profile can require new roster commitments, digests and proofs. ERC-165 discovery alone cannot establish profile compatibility.

## Test Cases

For a known valid tuple, a verifier must accept the original proof. The following cases exercise the boundaries between verification and execution.

| Case | Expected outcome |
| --- | --- |
| Keep the proof fixed and independently change the root, digest or policy | Reject each substitution |
| Repeat one member's approval to reach an otherwise unmet threshold | Reject |
| Supply a malformed proof or unsupported policy | Reject |
| Return two words with the first equal to one, or revert with a true word | Consumer rejects |
| Validate the same valid tuple twice with unchanged configuration | Both validations succeed |
| Submit the same one-time action after successful execution | Executor rejects replay |

## Reference Implementation

The Zero-DKG example uses independent SLH-DSA-SHA2-128s approvals and a recursive STARK. Its `ZeroDkgQuorumVerifierAdapter` computes the native statement hash as follows.

```solidity
bytes32 statementHash = keccak256(abi.encodePacked(Runtime.PROGRAM_ID, rosterRoot, actionDigest, policy));
```

It calls `verifyQuorumProof(bytes32,uint256,bytes)` with that hash, the same policy and the unmodified proof. The adapter checks the pinned verifier code hash and accepts only a canonical true response.

`SafeQuorumErc1271Signer` passes the supplied digest through unchanged and uses the signature bytes as the proof. Its subclass `ZeroDkgSafeTxSigner` embeds a Safe transaction hash in the 416-byte execute preimage required by the profile and hashes that preimage. Both use an immutable verifier, roster root and policy.

`Safe9of12QuorumSigner` illustrates a separate integration that calls the native verifier directly. It uses count mode, threshold 9, capacity 16 and a nonzero epoch. The roster commitment determines membership. The constant `COUNCIL_SIZE = 12` does not enforce member registration.

For epoch 1, the example encodes version 1, count mode, tree depth 7, capacity 16 and threshold 9 as `0x0100071000000000000000090000000000000001000000000000000000000000`. This layout is specific to the example.

The controller fixture contains two weighted approvals at capacity 16. Its 100,177-byte proof cost 2,966,675 gas to verify on both Prague and Osaka. Controller execution cost 3,095,101 gas including verification and the target call. The calculated transaction total was 4,692,557 gas after refund, or 4,725,381 gas with all calldata priced as nonzero and no refund. These figures exclude Safe execution. The Safe 1.5.0 binding tests check the preimage and signature encoding separately from real proof verification.

## Security Considerations

### Trust and upgrades

Any contract can claim interface support. Check the verifier and its dependencies before configuration. The example rejects empty code and 23-byte delegation indicators beginning with `0xef0100`, then pins the immediate dependency's runtime code hash. Pinning cannot establish that the initial code was correct or detect an implementation change behind an unchanged proxy.

### Roster and replay

Member registration must prevent duplicate identities and assign weights that can be summed without overflow. Whoever can replace the roster or lower the threshold controls future authorizations. The example controller permits its roster administrator to rotate the roster and advance the policy epoch without a quorum proof. The immutable signers require replacement. A Safe configured for council-only execution also needs to exclude modules that can execute independently of owner approval.

Bind an epoch or the roster and policy into the signed digest when rotation must invalidate earlier approvals. Distinct proofs can represent the same action. Executors must enforce freshness even if validation is repeatable.

### Resource limits and privacy

Applications should budget for proof copying, verification and execution. Exhausting the caller's gas can prevent any return value. A failed call never establishes approval.

The example is unaudited and unsuitable for protecting funds or upgrades. Its transparent proofs provide no signer anonymity. The coordinator sees the approvals. The interface provides no common soundness level or guarantee of post-quantum security.

## Copyright

Copyright and related rights waived via [CC0](../LICENSE.md).
