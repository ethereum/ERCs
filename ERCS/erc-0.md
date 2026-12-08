---
eip: 0
title: Winner-Only Weighted Voting
description: An interface for consuming verifiable threshold decisions without disclosing weighted vote totals.
author: CryptographyBloke (@CryptographyBloke)
discussions-to: https://github.com/CryptographyBloke/DAOVoting/issues/4
status: Draft
type: Standards Track
category: ERC
created: 2026-12-08
requires: 6372
---

## Abstract

This ERC specifies how EVM applications read and act on the outcome of a private weighted vote. For a fixed threshold `threshold` and eligible ballot contributions of zero or the voter's snapshot weight, the certified outcome is whether their sum reaches `threshold`. The interface binds the outcome to the configured poll, sealed ballot board, and verification policy. It distinguishes a verified rejection from a poll that failed to produce a verified result.

## Motivation

A grants committee can authorize a fixed transfer with one bit. Publishing the exact weighted tally can disclose individual choices even if the ballots are encrypted. With known weights `1, 2, 4, 8, 16`, an exact yes-weight of `26` identifies the holders of `2, 8, 16` as the yes voters. A tallying committee that reconstructs the total has access to the same signal.

Grant executors, governance front ends, and independent auditors need a common way to discover the decision, its exact ballot commitment, and the trust assumptions under which it becomes executable. This lets an application adopt a different conforming voting backend without changing how it reads decisions. The initial rule is a fixed threshold on yes-weight. Rules that require a separate participation quorum, abstentions, or a comparison with no-weight need a different predicate.

## Specification

The key words "MUST", "MUST NOT", "REQUIRED", "SHALL", "SHALL NOT", "SHOULD", "SHOULD NOT", "RECOMMENDED", "NOT RECOMMENDED", "MAY", and "OPTIONAL" in this document are to be interpreted as described in [RFC 2119](https://www.rfc-editor.org/rfc/rfc2119) and [RFC 8174](https://www.rfc-editor.org/rfc/rfc8174).

### Consumer interface

The contract MUST implement the following interface and the [ERC-6372](./erc-6372.md) clock used by all poll timepoints.

```solidity
interface IWinnerOnlyVoting {
    enum Status { Unknown, Pending, Rejected, Approved, Expired }
    enum VerificationMode { Reserved, Attested, ProofVerified }

    struct PollConfig {
        bytes32 snapshotRoot;
        bytes32 profileHash;
        bytes32 actionHash;
        bytes32 clockModeHash;
        address ballotBoard;
        address verifier;
        uint256 threshold;
        uint48 snapshotTimepoint;
        uint48 opensAt;
        uint48 closesAt;
        uint48 finalizeBy;
        VerificationMode verificationMode;
    }

    event PollConfigured(bytes32 indexed pollId, bytes32 indexed configHash, string profileURI);
    event BoardSealed(bytes32 indexed pollId, bytes32 indexed boardCommitment, uint256 ballotCount);
    event DecisionFinalized(
        bytes32 indexed pollId,
        bytes32 indexed boardCommitment,
        bytes32 indexed evidenceHash,
        bool approved,
        string evidenceURI
    );

    function pollConfig(bytes32 pollId)
        external view returns (PollConfig memory config, bytes32 configHash);

    function decision(bytes32 pollId)
        external view returns (Status status, bytes32 boardCommitment, bytes32 evidenceHash);

    function finalize(bytes32 pollId, bool approved, bytes32 evidenceHash,
        string calldata evidenceURI, bytes calldata authorization) external;
}
```

### Poll configuration and ballot board

- Before `opensAt`, the contract MUST register a unique `pollId`, pin its configuration, and emit `PollConfigured`. The timepoints MUST satisfy `snapshotTimepoint < opensAt < closesAt < finalizeBy`. `clockModeHash` MUST equal `keccak256(bytes(CLOCK_MODE()))`, and clock mode MUST stay fixed for the poll. `threshold` MUST be positive and within the selected profile's supported aggregate range.
- `configHash` MUST be `keccak256(abi.encode(keccak256(bytes("WinnerOnlyVoting.config.v1")), block.chainid, address(this), pollId, config))`, computed at registration using the tuple types and field order above. The ballot board and verifier MUST be nonzero. Their poll-specific acceptance rules, key material, and verification mode MUST be fixed before voting opens. Deployments MUST prevent upgrades or mutable dependencies from changing those rules for a registered poll.
- `profileURI` MUST locate public manifest bytes whose Keccak-256 digest is `profileHash`. The manifest MUST define snapshot eligibility, delegation and duplicate-registration handling where applicable, weight units and integer conversion, ballot encoding, admission proof, duplicate-ballot rule, board construction, evidence encoding, audit procedure, and verification policy. An optional [ERC-5805](./erc-5805.md) snapshot adapter MUST use a consistent clock and MUST derive the registered weights according to that manifest. The profile MUST identify who has authority over the snapshot root and how auditors can check it.
- Admission MUST accept ballots only when `opensAt <= clock() < closesAt`. Each accepted ballot MUST prove that it represents a uniquely eligible snapshot credential and that its encrypted contribution is either zero or that credential's registered weight. Admission MUST reject duplicate use of a credential for the same poll, including via permissionless relays. The aggregate MUST use integer arithmetic with an explicit overflow bound.
- When `closesAt <= clock() < finalizeBy`, the decision contract MUST recognize at most one sealed board, derived from every accepted ballot in canonical admission order. It MUST obtain or verify a nonzero commitment against `ballotBoard` under the pinned profile. It MUST emit `BoardSealed` when it records the commitment. The commitment format MUST bind the poll configuration, ballot count, and ordered canonical ballots. A fixed-capacity profile MUST publish its capacity and a deterministic rule for incomplete boards. An unsealable board expires.

### Evidence and finalization

- Settlement MUST certify the predicate `approved = (sum >= threshold)` over the contributions of the exact sealed board. The backend MUST compute the comparison without opening any plaintext ballot contribution, partial total, total, or margin. It MAY disclose vote-independent protocol data and the decision bit. The profile MUST describe its privacy assumptions, including any committee corruption bound.
- `evidenceHash` MUST be the nonzero Keccak-256 digest of the canonical public evidence bytes defined by the profile. `evidenceURI` MUST be a nonempty locator for those bytes. Auditors MUST be able to check the evidence against the configured poll, exact sealed board, and claimed bit. The evidence digest authenticates retrieved bytes. It provides no availability guarantee on its own.
- `finalize` MUST be callable by any sender with valid authorization. It MUST revert without a sealed board, before `closesAt`, at or after `finalizeBy`, after a prior finalization, or if authorization fails. The contract MUST bind verification to `configHash`, the sealed `boardCommitment`, `approved`, and `evidenceHash`. These fields MUST be identical in the verified statement and the finalization event. `Reserved` MUST be rejected at registration.
- In `Attested` mode, the verifier MUST authenticate the configured attesting authority's approval of the statement. The authority MUST run independent off-chain replay and check evidence availability before signing. The attestation MUST be domain bound to the chain and verifying contract. In `ProofVerified` mode, the verifier MUST validate on chain a proof of the outcome for the sealed board under the pinned profile. The proof MUST establish the ballot relation or explicitly rely on the immutable admission logic bound to the board. A signature from a committee or auditor alone cannot qualify as `ProofVerified`.
- Unknown poll IDs MUST return `Unknown` and zero commitments from `decision`, and MUST cause `pollConfig` to revert. A registered poll MUST return `Pending` before finalization and before `finalizeBy`. After valid finalization it MUST return `Approved` or `Rejected` according to the certified bit. An unfinalized poll MUST return `Expired` when `clock() >= finalizeBy`. The board commitment MUST be zero until recorded. The evidence hash MUST be zero until finalization. Terminal decisions MUST be immutable.

### Application execution

An executor that consumes the result MUST pin the decision contract and poll ID and enforce a minimum verification mode acceptable to its application. It MUST authorize an action only for `Approved`, verify that the exact target, value, and calldata match the precommitted `actionHash`, and consume the approval atomically with the action to prevent reuse. A single-call executor MUST use `keccak256(abi.encode(target, value, keccak256(callData)))` with types `address`, `uint256`, and `bytes32`. The application MUST handle `Rejected` and `Expired` as distinct outcomes. Applications SHOULD apply their chain's finality policy before irreversible external action.

## Rationale

The consumer interface fixes the result and evidence bindings. The manifest lets different implementations choose how to represent ciphertexts, prove admission, and compute the comparison. Pinning the verification mode gives a relying contract enough information to enforce its own trust policy. A separate expired state makes missing evidence visible when the tallying committee stalls.

[ERC-1202](./erc-1202.md) defines a voting interface whose core event includes voter, support, and weight. [ERC-5805](./erc-5805.md) exposes historical voting power and delegation. [ERC-8436](./erc-8436.md) defines a general collective decision framework. This proposal specifies how to consume privately computed weighted threshold decisions bound to a sealed ballot board and a declared verification policy. A decision framework can consume this result through an adapter for an individual decision body.

## Backwards Compatibility

Applications can opt in per poll. Existing tally-oriented dashboards need a view that renders the terminal state and evidence without reconstructing vote totals. An existing Governor whose success rule includes a quorum or a majority comparison would need a backend that proves its full rule before using private outcomes for execution.

## Test Cases

For threshold `10` and snapshot weights `[6, 3, 4, 1]`, the following vectors exercise strict rejection, equality, and approval above the boundary. All four ballots are admitted in each case.

| Choices in board order | Private yes-weight in fixture | Expected status after valid settlement |
| --- | ---: | --- |
| `[1, 1, 0, 0]` | 9 | `Rejected` |
| `[1, 0, 1, 0]` | 10 | `Approved` |
| `[1, 0, 1, 1]` | 11 | `Approved` |

Additional conformance cases include the following.

- A credential reused through a different relayer, or a ballot submitted exactly at `closesAt`, is rejected at admission.
- Settlement fails when the valid transcript is reused with a changed threshold, board order, ballot count, decision bit, poll ID, action hash, verifying contract, or chain domain.
- An incomplete fixed-capacity board or a missing trustee share leaves the result `Pending` before `finalizeBy` and `Expired` from `finalizeBy` onward. A certified `Rejected` remains `Rejected` after the deadline.
- A signature satisfies a correctly configured attested deployment only. A proof-verifying deployment calls its proof verifier and rejects signature-only authorization.
- When an approved action succeeds, the approval can be consumed once. An action with changed calldata, target, or value fails the action binding.

## Reference Implementation

Li and Li's research prototype for enforced winner-only disclosure implements Groth16 admission, threshold ElGamal with CGY gate evaluation, and public replay. The Arbitrum Sepolia experiment reports roughly 774,100 gas per admitted ballot and 107,841 gas for a separately measured signature-authorized execution. The distributed experiment used 1,024 ballots and took 268.24 seconds to tally, with an 80.85 MB transcript. These measurements describe the research prototype. The proposed ABI and conformance cases await implementation.

The first deployment target is a standalone fixed-award test poll on Arbitrum Sepolia. Proposed pilot work includes matching the admission and replay checks for the Edwards identity, defining snapshot weight conversion and incomplete-poll handling, publishing a replayable evidence bundle, and exercising an independent relying executor. The prototype requires a power-of-two ballot count and uses eight-bit weights in its measured profile. A production profile needs a suitable weight range, a distributed key ceremony and proof setup, and authenticated common-view trustee communication. ArbitrumDAO AIP votes use both a majority and a quorum rule. That procedure would require a separate profile and governance approval.

## Security Considerations

Public replay and on-chain authorization have separate trust assumptions. A false attestation can authorize an incorrect decision in an attested deployment even if public replay would reject it. The chosen authority, verifier policy, and data availability determine which actions are safe to authorize. A relying application should select the verification mode accordingly.

Snapshot correctness, ballot inclusion, and resistance to censorship are distinct from correctness on the sealed board. Auditors need a canonical chain view and access to admission data and the full evidence. The reference protocol protects tally plaintext against static coalitions below its decryption threshold under its stated assumptions. A threshold coalition can decrypt, and a missing share can block a 5-of-5 tally. Publication of the bit can itself reveal a pivotal vote, especially when combined with known weights, prior votes, or repeated queries over related ballots. Transaction metadata and turnout can remain public. The profile establishes neither receipt-freeness nor coercion resistance.

## Copyright

Copyright and related rights waived via [CC0](../LICENSE.md).
