---
eip: 8570
title: leanXMSS Leaf Management
description: Splits the leaves of a leanXMSS key into ranges, one per kind of signer, and sets how signers pick their leaves
author: Manu Nalepa (@nalepae), Thorsten Behrens (@yorickdowne), Jacob Shufro (@jshufro)
discussions-to: https://ethereum-magicians.org/t/TBD
status: Draft
type: Standards Track
category: ERC
created: 2026-12-18
requires: 8483, 8559
---

## Abstract

This standard sets how signers of a leanXMSS key pick the leaves they sign at. It splits the leaves of a key into ranges, and each signer signs only in the range of its kind. Occasional signers, such as the tool that signs the proof of possession of [EIP-8483](./eip-8483.md), sign in the `OCCASIONAL` range, from leaf `0` to `2**20 - 1`, at a leaf picked uniformly at random. Duty signers, such as validator clients, remote signers and builders, sign in the `GENERAL` range, from leaf `2**20` to `2**32 - 1`. Signers also check each leaf against the record of the leaves the key used.

## Motivation

A leanXMSS key is made of `2**32` one-time keys, called leaves, and every signature is made at one of them. Two different signatures at the same leaf may let anyone forge signatures at that leaf. Verifiers do not enforce which leaf a message is signed at: the signer picks it.

[EIP-8559](./eip-8559.md) defines a file that records the leaves a key used, and moves this record between signers. It protects a key only when the record is handed over. Operators make mistakes: a common one is to import a keystore into a validator client without the signing protection file of its key.

## Specification

The key words "MUST", "MUST NOT", "REQUIRED", "SHALL", "SHALL NOT", "SHOULD", "SHOULD NOT", "RECOMMENDED", "NOT RECOMMENDED", "MAY", and "OPTIONAL" in this document are to be interpreted as described in RFC 2119 and RFC 8174.

### Definitions

- The *leaves* of a leanXMSS key are numbered from `0` to `2**32 - 1`.
- An *occasional signer* is a tool that signs a few messages with a key over its whole life, outside any validator client, remote signer or builder. Examples are deposit and registration tools that sign the proof of possession of [EIP-8483](./eip-8483.md), and tools that sign a voluntary exit offline.
- A *duty signer* is a signer that performs the recurring duties of a validator or a builder, such as attestations, blocks and bids, for as long as its key is active. Validator clients, remote signers and builders are duty signers.
- The *history* of a key, for a signer, is the set of leaves the signer knows the key used: the `used_leaf_ranges` of the [EIP-8559](./eip-8559.md) files it imported for this key, and the leaves it used itself.

### Leaf ranges

The leaves of a key are split into the following ranges. Both bounds are included.

| Name | First leaf | Last leaf | Signers |
| - | - | - | - |
| `OCCASIONAL` | `0` | `2**20 - 1` (= 1,048,575) | Occasional signers |
| `GENERAL` | `2**20` (= 1,048,576) | `2**32 - 1` (= 4,294,967,295) | Duty signers |

A signer:

- MUST sign only in the range of its kind.
- MUST NOT sign at a leaf of the history of the key, whatever its range.

### The `OCCASIONAL` range

An occasional signer MUST sign every message at the leaf returned by `occasional_leaf`, where `history` is the history of the key:

```python
import secrets

OCCASIONAL_COUNT = 2**20

def occasional_leaf(history: set[int]) -> int:
    free_leaves = [leaf for leaf in range(OCCASIONAL_COUNT) if leaf not in history]

    if not free_leaves:
        raise Exception('The OCCASIONAL range of this key is used up')

    return secrets.choice(free_leaves)
```

An occasional signer:

- MUST draw the leaf from a cryptographically secure random number generator, uniformly among the leaves of the `OCCASIONAL` range that are not in the history of the key.
- MUST NOT sign if `occasional_leaf` raises an exception.
- SHOULD ask for the [EIP-8559](./eip-8559.md) file of the key before signing, and, after signing, MUST output a file that contains the history of the key, as [EIP-8559](./eip-8559.md) requires.

### The `GENERAL` range

A duty signer MUST pick each leaf from the `GENERAL` range, and MUST NOT sign at a leaf of the history of the key.

## Rationale

### A separate standard

Verifiers accept a signature at any leaf, and [EIP-8559](./eip-8559.md) only records which leaves were used. Neither needs to know how leaves are shared between signers. Keeping this agreement in a separate standard keeps those proposals small, and lets new ranges be added without changing them.

### A safeguard against operator mistakes

This standard protects keys whose [EIP-8559](./eip-8559.md) file is not handed over correctly between signers. When every signer imports the file of the key before signing, and exports the updated one after signing, [EIP-8559](./eip-8559.md) alone prevents signing twice at the same leaf, and leaf ranges add nothing. When an operator skips this step, this standard still keeps signers of different kinds in different ranges, and they cannot sign at each other's leaves.

Within the `OCCASIONAL` range, a random leaf is a best-effort protection between occasional signers that do not hand over the [EIP-8559](./eip-8559.md) file of the key correctly: any two signatures are unlikely to get the same leaf.

leanXMSS signing is not deterministic: signing the same message twice at the same leaf gives two different signatures. Deriving the leaf from the message would therefore make a signer that signs the same message twice, for example after a retry, reuse a leaf every time. A uniformly random leaf makes the probability of a collision the same for any two signatures, whatever their messages.

### The size of the `OCCASIONAL` range

With `2**20` leaves, the `OCCASIONAL` range makes random collisions between occasional messages negligible, and leaves more than 99.97% of the leaves of a key to the `GENERAL` range. These 4,293,918,720 leaves are enough for a key that signs one message every second for more than 136 years.

## Security Considerations

### Not a substitute for signing protection

Leaf ranges reduce the probability of leaf reuse when the record of a key is lost. They do not remove it. Signers MUST still import and export the [EIP-8559](./eip-8559.md) file of a key, as that standard requires. An occasional signer that signs twice for the same key without a record, whether for the same message or for two different ones, reuses a leaf with probability `2**-20` for each pair of signatures.

### Signers outside their range

A duty signer that signs in the `OCCASIONAL` range, for example after a configuration error, may sign at a leaf an occasional signer picks. An importer of the [EIP-8559](./eip-8559.md) file of such a key still never reuses these leaves, but an occasional signer without that file may.

## Copyright

Copyright and related rights waived via [CC0](../LICENSE.md).
