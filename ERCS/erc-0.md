---
eip: 0
title: Chained Winternitz One-Time Keys
description: A hash-based one-time signature format, key chain and verifier interfaces for post-quantum account and vault authorization
author: Alexandros Titonis (@alextitonis)
discussions-to: https://ethereum-magicians.org/t/add-erc-chained-winternitz-one-time-keys/30693
status: Draft
type: Standards Track
category: ERC
created: 2026-12-08
requires: 4337, 7579, 7913
---

## Abstract

This ERC specifies a Winternitz one-time signature (WOTS) over keccak256 with a tweakable chain hash, and a **key
chain** discipline in which every signed message commits to the hash of the signer's next one-time key. A verifier
stores only the current key hash and its index. It accepts a signature only from the current key, then installs the
committed next key, so no key ever signs twice. Security rests on keccak256 alone, which quantum computers are not
known to break beyond Grover's square-root speed-up.

The ERC defines:

1. The signature scheme, byte for byte: parameters, digits and checksum, the chain step, the public key hash.
2. The key context that binds a key to one chain, verifying contract, account and index.
3. The key chain rules.
4. An optional seed derivation, so any compliant wallet can recover the same keys from one phrase.
5. An [ERC-7913](./eip-7913.md) verifier for a single one-time key.
6. An [ERC-7579](./eip-7579.md) validator module that makes a smart account's authorization post-quantum.

## Motivation

Every Ethereum account is controlled by an ECDSA (secp256k1) key, which a large enough quantum computer could break.
Protocol-level post-quantum signature checks are not scheduled: the ML-DSA and Falcon precompile proposals are drafts.
Until they ship, accounts that want post-quantum authorization must verify in contract code, where a hash-based scheme
is the cheapest and most conservative choice.

Several independent projects already do this: ERC-7579 validator modules, [ERC-4337](./eip-4337.md) wallets and vaults
built on Winternitz or Lamport signatures. Each defines its own parameters, chain hash, key encoding and key rotation.
So a signer built for one cannot be used with another, a user cannot recover keys in a different wallet, and every
implementation is reviewed on its own. This ERC fixes one format so that signers, verifiers and modules interoperate,
and so audits and test vectors are shared.

It also fills a gap between two drafts that cover the rest of the picture. [ERC-8373](./eip-8373.md) binds an
identity's classical key to a post-quantum key for **signed statements**, and says explicitly that it does not govern
which keys can move funds or send transactions. The Post-Quantum Agent Attestations proposal (ethereum/ERCs PR 2319)
uses such keys to sign an AI agent's daily activity log. Neither protects the assets themselves. This ERC is that
layer: post-quantum **authorization** of what
an account does on chain.

One-time keys are only safe if no key signs twice. Leaving rotation to each application is where real deployments go
wrong. This ERC makes the next key part of the signed message itself, so rotation is enforced by the signature check.

## Specification

The key words "MUST", "MUST NOT", "REQUIRED", "SHALL", "SHALL NOT", "SHOULD", "SHOULD NOT", "RECOMMENDED", "NOT
RECOMMENDED", "MAY", and "OPTIONAL" in this document are to be interpreted as described in RFC 2119 and RFC 8174.

`H` is keccak256. `||` is byte concatenation. `uint8(x)` and `uint64(x)` are big-endian fixed-width encodings.

### Parameters

| Name | Value | Meaning |
|---|---|---|
| `n` | 32 | bytes per hash value |
| `w` | 16 | Winternitz parameter: each digit is base 16 |
| `len1` | 64 | message digits (a 32-byte digest, one per nibble) |
| `len2` | 3 | checksum digits |
| `len` | 67 | chains per key; a signature is 67 values (2,144 bytes) |

### Digits

A message is a 32-byte digest `m`. Its digits are:

- `d[0..63]`: the 64 nibbles of `m`, high nibble of byte 0 first;
- `csum = Σ_{i<64} (15 − d[i])` (at most 960);
- `d[64] = (csum >> 8) & 0xf`, `d[65] = (csum >> 4) & 0xf`, `d[66] = csum & 0xf`.

### Chain step

The chain step is a tweakable hash, so no two positions of any key share a hash input:

```
F(ctx, j, s, x) = H(ctx || uint8(j) || uint8(s) || x)        66 bytes in
```

`ctx` is the key context (below), `j` the chain (0..66), `s` the step (0..14) and `x` a 32-byte value.
`chain(ctx, j, x, a, b)` applies `F(ctx, j, s, ·)` for `s = a .. b−1` in order, starting from `x`.

### Keys and signatures

- Secret key: 67 values `sk[0..66]`, 32 bytes each.
- Public key: `pk[j] = chain(ctx, j, sk[j], 0, 15)`.
- Key hash: `K = H(pk[0] || … || pk[66])`. Verifiers store `K`, never the public key.
- Signature of digest `m`: `sig[j] = chain(ctx, j, sk[j], 0, d[j])`.
- Verification: `K' = H(chain(ctx, 0, sig[0], d[0], 15) || … || chain(ctx, 66, sig[66], d[66], 15))`. The signature is
  valid if and only if `K' == K`.

A signature MUST have exactly 67 values of 32 bytes. Anything else is invalid.

### Key context

```
ctx = H(abi.encode(uint256 chainId, address verifier, address account, uint64 index))
```

`verifier` is the contract that stores the key hash, `account` the account whose authorization it is, and `index` the
key's position in that account's key chain. A key hash is therefore bound to one chain, contract, account and index.
A signature made for one of them does not verify for any other.

### Key chain

A verifier implementing this ERC keeps, per account, `key` (the current key hash) and `index` (its position, starting
at 0). Every authorization signed under this ERC MUST commit to `nextKey`, the hash of the next one-time key, inside
the 32-byte digest that is signed. When it accepts a signature, a verifier MUST:

1. check the signature against `key` under `ctx(chainId, verifier, account, index)`;
2. reject `nextKey == 0` and `nextKey == key`;
3. set `key = nextKey` and `index = index + 1` in the same transaction, before any external call;
4. emit `KeyUsed(account, index_before, nextKey)`.

A verifier MUST NOT accept a signature from any key other than the current one, and MUST NOT accept two signatures
from the same key. A rejected signature leaves `key` and `index` unchanged.

```solidity
event KeyUsed(address indexed account, uint64 index, bytes32 nextKey);
```

### Digest construction

Applications define their own digests. Each digest MUST include a domain tag, `chainId`, the verifier, the account,
`index`, `key`, every value that the authorization acts on, a deadline, and `nextKey`. For example, a vault
withdrawal of fungible tokens ([ERC-20](./eip-20.md), and ether as `address(0)`) is:

```
H(abi.encode(H("<app>.withdraw"), chainId, verifier, account, index, key,
             H(abi.encodePacked(tokens)), H(abi.encodePacked(amounts)), to, uint64 deadline, nextKey))
```

Non-fungible tokens are authorized the same way, under their own domain tag so a fungible withdrawal can never be
read as an NFT one. The digest names each item by collection and token id, and for [ERC-1155](./eip-1155.md) the amount:

```
H(abi.encode(H("<app>.withdrawNft"), chainId, verifier, account, index, key,
             H(abi.encodePacked(collections)), H(abi.encodePacked(tokenIds)), H(abi.encodePacked(amounts)),
             to, uint64 deadline, nextKey))
```

`collections`, `tokenIds` and `amounts` have the same length; an [ERC-721](./eip-721.md) item has amount 1. A verifier
that holds NFTs MUST accept them only through `onERC721Received` / `onERC1155Received` (or their batch forms), and
MUST send them with the safe transfer functions, so an item never lands in, or leaves to, a contract that cannot
handle it.

### Seed derivation (OPTIONAL)

So that any compliant wallet can derive the same keys from one backup, a signer SHOULD derive key `i` as follows:

```
seed      = H(utf8(domain || "|" || phrase))         phrase: 24 BIP-39 English words, lowercase, single spaces
sk[i][j]  = H(seed || uint64(i) || uint8(j))
```

`domain` is a string that names the application and version, e.g. `"fly.ai QuantumVault v1"`. Two applications
SHOULD use different domains, so one phrase gives unrelated keys in each.

### ERC-7913 verifier

A stateless [ERC-7913](./eip-7913.md) verifier for a single one-time key, with:

- `key = abi.encodePacked(bytes32 ctx, bytes32 keyHash)` (64 bytes);
- `signature` = the 67 values concatenated (2,144 bytes);
- `verify(key, hash, signature)` returning the ERC-7913 magic value if the signature of `hash` is valid for `keyHash`
  under `ctx`, and `0xffffffff` otherwise.

The verifier cannot rotate keys. A contract that uses it MUST apply the Key chain rules itself, including the
commitment to `nextKey` inside `hash`.

### ERC-7579 validator module

A validator module (module type 1) that stores `key` and `index` per account:

- `onInstall(data)`: `data = abi.encode(bytes32 key)`; `index = 0`.
- `validateUserOp(userOp, userOpHash)`: `userOp.signature = abi.encode(bytes32[67] sig, bytes32 nextKey)`. The signed
  digest is `H(abi.encode(H("ChainedWots.userOp"), chainId, module, account, index, key, userOpHash, nextKey))`.
  On success the module applies the Key chain rules and returns 0 (valid). On failure it returns 1 and changes
  nothing.
- `isValidSignatureWithSender` ([ERC-1271](./eip-1271.md)): MUST return the failure value. A one-time key cannot
  sign off-chain messages without rotating, and a view call cannot rotate.

The account's userOp nonce MUST also be enforced: the module's key rotation does not replace it.

```solidity
interface IChainedWotsValidator {
    event KeyUsed(address indexed account, uint64 index, bytes32 nextKey);
    function keyOf(address account) external view returns (bytes32 key, uint64 index);
    function keyContext(address account, uint64 index) external view returns (bytes32);
}
```

An account using this module SHOULD also implement the interface of the Post-Quantum Account Facts proposal
(ethereum/ERCs PR 2327), with `pqScheme()` = `"WOTS-T-keccak256-w16-n32"`, `pqKeyCommitment()` = the current `key`,
`pqKeyIndex()` = the current `index`, and its `PQKeyRotated` event emitted in the same call as `KeyUsed`. Then wallets
and explorers can see which keys and classical addresses can act on it without reading its code. This ERC names the
scheme **Chained WOTS** and identifies it as `WOTS-T-keccak256-w16-n32` wherever a scheme identifier is needed; the
`T` names the tweakable chain step: `WOTS-keccak256-w16-n32` already identifies a deployed scheme with the same parameters whose
chain step is plain `keccak256(x)`, and signatures from one do not verify under the other.

### Recovery (OPTIONAL)

An application MAY let a second authority start a key replacement that takes effect only after a delay, cancelled
by any valid signature from the current key. Our reference vault uses the owner's ECDSA wallet and 30 days. With
this, an attacker who holds only the second authority loses the race as long as the key holder acts within the delay.

### Relation to other proposals

The Post-Quantum Account Facts proposal describes what a post-quantum account states about itself; this ERC defines
one scheme such an account can use, and the module above fills in its facts. The Post-Quantum Account proposal
(ethereum/ERCs PR 2308) authenticates user operations with ML-DSA or SLH-DSA through precompiles that are not yet
scheduled for any fork;
this ERC needs no precompile and works on every EVM chain today, at the cost of one-time keys. The two can coexist in
one account: a key chain now, a lattice or stateless hash-based key once precompiles ship.

### Relation to ERC-8373 and the Post-Quantum Agent Attestations proposal

The three standards are separate layers, and an agent or wallet MAY use all three:

| Layer | Standard | Key | Protects |
|---|---|---|---|
| Statements | [ERC-8373](./eip-8373.md) | ML-DSA or SLH-DSA, bound to the classical key | what an identity says (attestations, receipts) |
| Agent records | Post-Quantum Agent Attestations (PR 2319) | an ML-DSA key, which ERC-8373 can bind | what an agent says it did, day by day |
| Authorization | this ERC | a chain of one-time Winternitz keys | what an account can do on chain (moving assets) |

**Linking a key chain to an ERC-8373 identity (OPTIONAL).** An identity MAY announce its key chain as an ERC-8373
signed statement: a JSON object with `schema` `"chained_wots.v1"`, `chainId`, `verifier`, `account` and the first key
hash `key0`. It is anchored and signed under the identity's in-force ERC-8373 binding like any other artifact. This
does not make the key chain an ERC-8373 key: ERC-8373 admits only ML-DSA and SLH-DSA, and one-time keys cannot make
its repeated companion signatures. It gives verifiers a post-quantum signed record of which key chain the identity
set up, so an attacker who has broken the classical key cannot claim a different one.

**Agent wallets under the agent-attestations proposal (informative).** An agent whose wallet is a smart account using
the module above gets post-quantum protection for its funds as well as its log. The module's
`KeyUsed(account, index, nextKey)` event is emitted only by a transaction that the account's current one-time key
authorized. A completeness source under that proposal MAY therefore count a transaction carrying that event, emitted by
the module for the agent's wallet, as one the wallet executed: the same kind of rule it already applies to Safe and
[ERC-4337](./eip-4337.md) execution events.

## Rationale

- **Winternitz over keccak256.** It is the one-time scheme inside XMSS and LMS (NIST SP 800-208). Hash-based
  signatures rest only on the hash function, and keccak256 is native to the EVM, so verification needs no precompile.
- **w = 16.** A signature costs at most 67 × 15 = 1,005 hashes of 66 bytes, half that on average. It is affordable
  on L2s and possible on L1, with 2,144-byte signatures. Smaller `w` gives longer signatures; larger `w` costs more
  hashes.
- **Tweakable chain hash.** Putting the context, chain and step into every hash input stops multi-target and
  cross-key attacks, as in SPHINCS+ and XMSS. That's why there are no WOTS+ bitmasks: the tweak does their job.
- **Next key inside the signature.** Rotation enforced by the same check that accepts the signature can't be
  forgotten, reordered or front-run.
- **Key hash, not public key.** Storing 32 bytes instead of 2,144 keeps the state small. The signature reveals
  everything needed to recompute it.
- **A layer of its own, not an ERC-8373 algorithm.** One-time keys can't sign repeated statements, and statement
  keys (ML-DSA, SLH-DSA) are not one-time. So the two standards keep their own keys and link through an optional
  signed statement instead of one standard stretching to cover both.
- **Stateless verifier plus stateful module.** ERC-7913 lets any account that supports it check a key. ERC-7579 makes
  rotation automatic for smart accounts.

## Backwards Compatibility

Additive. Existing accounts and modules are unaffected. Wallets add support by implementing the signer, and accounts
by installing the module.

## Test Cases

- [`wots-vectors.json`](../assets/eip-0/wots-vectors.json): a fixed phrase and domain, then for several key indices the
  key context, a digest, its 67 digits, the 67 signature values and the key hash;
- [`digest-vectors.json`](../assets/eip-0/digest-vectors.json): withdrawal and cancel digests for fixed inputs.

They come from the reference deployment. A compliant implementation reproduces every value; an implementation written
from this text alone reproduces all of them.

## Reference Implementation

- [`Wots.sol`](../assets/eip-0/Wots.sol): verification as specified above, in about 60 lines of Solidity with an
  assembly inner loop. It is the verifier of a two-factor vault deployed on Robinhood Chain, where withdrawing needs the
  owner's wallet AND a one-time signature and a lost phrase is recovered after 30 days. That vault holds fungible
  tokens; the NFT digest above is specified for vaults that hold NFTs too and is not part of it.
- A JavaScript signer and verifier and a server-side verifier from the same deployment reproduce the test vectors byte
  for byte.
- The ERC-7913 verifier and ERC-7579 module specified above are to be written against `Wots.sol` and added here.

## Security Considerations

- **Never sign twice.** Each signature reveals part of the secret chains. Two signatures from one key of different
  digests let an attacker forge a third. Signers MUST persist which index they used before releasing a signature, and
  MUST NOT sign a second digest with the same index even if the first never reached the chain.
- **Only the current key.** A verifier that accepted signatures from earlier keys would turn every used key into a
  forgery target.
- **Off-chain signatures.** Contracts MUST NOT accept these signatures for ERC-1271 or other off-chain messages unless
  the key also rotates on chain.
- **Hybrid authorization.** Applications that require both an ECDSA signature (or `msg.sender`) AND a one-time
  signature stay safe if either one breaks. The reference vault does this.
- **Upgradeable contracts.** A verifier behind an upgradeable proxy is only as safe as its upgrade key, which is
  usually ECDSA. The reference vault puts upgrades behind a 30-day timelock, so holders can leave first.
- **Seed handling.** The phrase is the whole secret for every key it derives. It MUST be stored and treated like a
  wallet seed.
- **Grover.** A 256-bit hash keeps about 128-bit security against quantum search.

## Copyright

Copyright and related rights waived via [CC0](../LICENSE.md).
