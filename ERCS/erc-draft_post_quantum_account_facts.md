---
eip: TBD
title: Post-Quantum Account Facts
description: A read-only interface that lets wallets, explorers and trackers see whether a smart account can be controlled without a post-quantum signature
author: soli0x (@soli0x)
discussions-to: https://ethereum-magicians.org/t/add-erc-post-quantum-account-facts/30661
status: Draft
type: Standards Track
category: ERC
created: 2026-12-06
requires: 165, 4337
---

## Abstract

Smart accounts are starting to use post-quantum signatures: hash-based one-time keys (WOTS), few-time keys (FORS),
SPHINCS-family and lattice schemes. Whether such an account is actually safe against a quantum attacker depends on
more than its signature scheme: an ECDSA owner, an ECDSA co-signer, a recovery module or an upgrade key held by an
ECDSA address each undo it. Today the only way to know is to read the source. This proposal defines a small read-only
interface, discoverable through [ERC-165](./eip-165.md), through which an account states five facts: its post-quantum
scheme, its current key commitment and key index, every classical key that can act without a post-quantum signature,
every classical key that must act alongside it, and every address that can change its code or validation logic. It
also defines one event for key rotation, and the procedure a tracker runs to turn the facts into a label.

## Motivation

- **Trackers need a machine-checkable test.** Wallet rating projects are adding a "post-quantum secure" attribute
  whose criteria include a post-quantum default account and no on-chain ECDSA key footprint. Checking that by reading
  Solidity does not scale to every deployment, every fork and every module setup.
- **The signature scheme is not the whole answer.** An account that verifies a post-quantum signature but also lets an
  ECDSA owner call `execute`, or sits behind a proxy whose admin is an ECDSA address, is exactly as weak as ECDSA.
  The facts that matter are about authority, not cryptography.
- **One-time and few-time keys rotate.** Wallet software, indexers and recovery tools need the current key index and
  commitment to sign the next operation and to warn before a key is ever used twice. A shared event lets them follow
  rotation without per-implementation decoding.

## Specification

The key words "MUST", "MUST NOT", "REQUIRED", "SHALL", "SHALL NOT", "SHOULD", "SHOULD NOT", "RECOMMENDED", "NOT
RECOMMENDED", "MAY", and "OPTIONAL" in this document are to be interpreted as described in RFC 2119 and RFC 8174.

### Interface

```solidity
interface IPostQuantumAccount /* is IERC165 */ {
    /// Emitted every time the account moves to a new post-quantum key.
    event PQKeyRotated(uint256 indexed keyIndex, bytes32 nextCommitment);

    /// The scheme of the key that authorizes the next operation, as a scheme identifier (see below).
    function pqScheme() external view returns (string memory);

    /// A commitment to the key that must sign the next operation (for example the hash of a WOTS public key,
    /// or a Merkle root of few-time keys). Opaque to callers; stable until the next PQKeyRotated.
    function pqKeyCommitment() external view returns (bytes32);

    /// How many keys the account has used. For one-time schemes, the index of the key that signs next.
    function pqKeyIndex() external view returns (uint256);

    /// Every address whose ECDSA signature, or whose being msg.sender, is ENOUGH on its own to authorize an
    /// operation, a module change, an ownership change or a withdrawal. Empty for a post-quantum-only account.
    function classicalAuthorities() external view returns (address[] memory);

    /// Every address whose ECDSA signature or msg.sender is REQUIRED in addition to the post-quantum signature.
    function classicalCosigners() external view returns (address[] memory);

    /// Every address that can change the account's code, implementation, validator, modules or fallback handler.
    /// The account's own address MAY appear when such a change needs the account's post-quantum signature.
    function upgradeAuthorities() external view returns (address[] memory);
}
```

The ERC-165 interface identifier is the XOR of the six function selectors. An account implementing this proposal
MUST return `true` from `supportsInterface` for it.

### Rules for implementers

1. The three address lists MUST be complete: an address that can act in the stated way and is missing from the list
   makes the account non-compliant. When the account cannot enumerate an authority (for example a module whose own
   rules decide), it MUST list the module's address in `classicalAuthorities`.
2. `pqKeyIndex` and `pqKeyCommitment` MUST change only together, in the same call that emits `PQKeyRotated`.
3. An account using one-time keys MUST rotate the key in the same call that accepts a signature from it, including
   when the authorized operation later fails, so that no key is ever accepted for two messages.
4. Each scheme identifier is a string naming the scheme, hash and parameters, for example
   `WOTS-keccak256-w16-n32`, `FORS+C-keccak256-k26-a5`, `SLH-DSA-SHA2-128s` or `ML-DSA-44`. Identifiers are case
   sensitive and MUST NOT name a scheme the account does not verify.
5. An account whose runtime code is an [EIP-7702](./eip-7702.md) delegation designator (`0xef0100 || address`)
   MUST include its own address in `classicalAuthorities`, whatever the delegate verifies: the EOA's ECDSA key can
   always send directly or sign a new authorization.

### Tracker procedure

A tracker, wallet or explorer labels an account at a stated block by running these steps in order and stopping at
the first that applies:

1. The account's runtime code is an EIP-7702 delegation designator (`0xef0100 || address`): **classical**, whatever
   the functions return. The EOA key can always act; this step reads the code, so a delegate cannot answer it away.
2. The account does not answer `supportsInterface` for this interface: **not stated**.
3. `classicalAuthorities` is not empty: **classical**. An ECDSA key alone can move the funds.
4. `upgradeAuthorities` contains any address other than the account itself: **upgradeable by others**. Name them.
5. `classicalCosigners` is not empty: **hybrid**. Both an ECDSA and a post-quantum signature are needed; a quantum
   attacker cannot act alone, but the account still has an on-chain ECDSA footprint.
6. Otherwise: **post-quantum only**, with the scheme from `pqScheme`.

The answers are claims made by the account's code. A tracker that gives a label SHOULD also check the runtime code
(or the implementation behind a proxy) against implementations it has reviewed, and MUST say when it has not.

## Rationale

- **Authority lists, not booleans.** A boolean `isPostQuantum()` would let an account summarize away its own recovery
  module. Lists force every path to be named, and let a tracker show which key breaks the label.
- **Separate co-signers from authorities.** A hybrid account (ECDSA sender plus post-quantum signature) is a useful,
  common migration step: it is already safe against a quantum attacker who has only broken ECDSA, but it does not
  meet the stricter "no ECDSA footprint" bar. The two lists keep that difference visible.
- **Opaque commitment.** Schemes commit to keys differently; a `bytes32` is enough for every scheme listed above and
  keeps the interface scheme-agnostic.
- **No verification function.** This proposal states facts and leaves verification to each account ([ERC-4337](./eip-4337.md)
  `validateUserOp`, native account abstraction or future precompiles). [ERC-1271](./eip-1271.md) for one-time keys is a separate problem: a view
  function cannot rotate a key.

## Backwards Compatibility

The interface is additive. Existing accounts that do not implement it are labeled **not stated**, never as classical
or as safe.

## Reference Implementation

An ERC-4337 v0.7 account using WOTS with keccak256 (w = 16, n = 32, 67 chains) implements the interface with all three
lists empty. It rotates its key inside `validateUserOp`, binding the next commitment into the signed message, so a
signature that is accepted always moves the account to a key that has never signed. It is deployed through a clone
factory at the same address on chain ids 1 and 4663 (implementation `0x11144A74a6da66ABfF3D10Ea3A2908356a8Ff13B`,
factory `0x76A31bEE8Ce462911f05a4828f09D3fEa4313F92`), with source verified as an exact match on Sourcify for both chains.
Its wallet sends operations without a paymaster and carries `handleOps` itself, so an operation that does not land is
resent unchanged; it does not cover the stranded case above.

## Security Considerations

- **Self-reported facts.** A malicious contract can return empty lists. The label is only as good as the code check
  in the tracker procedure; an unreviewed account's answers are claims, not verified facts.
- **Key reuse off chain.** Rule 3 prevents an account from accepting a one-time key twice, but a client that signs two
  different operations with the same key before either lands has already leaked enough for a forgery. A client that
  reads `pqKeyIndex` and keeps a record of what it signed for each index avoids this.
- **Pending operations.** Between signing and inclusion, a one-time signature is public in the mempool. Because the
  signed message binds the next commitment and the whole operation, a relayer can only include it or drop it; it cannot
  change it or reuse the key.
- **Stranded operations.** An operation can be signed and then never pass validation, for example when a paymaster's
  `validUntil` passes before inclusion: the EntryPoint reverts the whole bundle, so the rotation does not stick, the
  index does not move, and the old signature is already public. Resending that same operation is safe; signing any
  different operation with that key is reuse. An account with a single one-time key per commitment and no other
  authority then cannot move again. Accounts that accept sponsored or otherwise expiring operations should commit to a
  small Merkle root of one-time keys (`pqKeyCommitment` already allows this), so a dead operation costs one leaf, and
  clients should mark a leaf as spent once its signature has left the client.
- **Proxies.** For a proxy, the proxy's admin belongs in `upgradeAuthorities`, not only the implementation's.
- **Delegated EOAs ([EIP-7702](./eip-7702.md)).** An EOA with delegated code keeps its ECDSA key, which can always send directly or re-delegate.
  Implementer rule 5 puts its own address in `classicalAuthorities`, and tracker step 1 labels it classical from its
  code alone, so a delegate to a post-quantum validator cannot read as post-quantum only.

## Copyright

Copyright and related rights waived via [CC0](../LICENSE.md).
