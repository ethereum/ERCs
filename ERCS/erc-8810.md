---
eip: 8810
title: Post-Quantum Recovery Registry
description: Accounts commit early to a post-quantum key. Only a hash secret can change it, never ECDSA.
author: z0r0z (@z0r0z)
discussions-to: https://ethereum-magicians.org/t/erc-8810-post-quantum-recovery-registry/30626
status: Draft
type: Standards Track
category: ERC
created: 2026-12-05
requires: 712, 1271, 7702, 7932
---

## Abstract

This ERC defines a singleton registry. Any account (an EOA, an [EIP-7702](./eip-7702.md) EOA, or a smart account) can use it to commit to a post-quantum (PQ) key now, while secp256k1 is still safe. The account can register itself, or sign an [EIP-712](./eip-712.md) message so that anyone can pay the gas. The entry records when it was registered, whether the account's own key authorized it, and when (if ever) the account tried to register something different. After registration, ECDSA can never change the entry: rotation needs the preimage of a hash secret, sealed first and revealed after a delay. The entry can also be made permanent. The registry records these facts and leaves the recovery policy to whoever reads it, so any future fork rule can use it. The registry has no owner, no upgrade path and no fees.

## Motivation

A quantum computer running Shor's algorithm recovers any secp256k1 key whose public key is on chain. After that, a signature cannot tell the owner from an attacker. Only two things still can: a secret that was never derived from the key, or a commitment that was made while signatures were trustworthy and that a forged signature cannot change later.

Earlier drafts of [EIP-8425](./eip-8425.md) admitted recovery commitments registered before a separate safe-recovery deadline. Its 27 November 2026 revision removed them, and kept seed proofs after the freeze and [EIP-8298](./eip-8298.md) migration before it. The reasons given were to avoid a separate commitment state machine and conflicts between commitments and seed proofs, and that a commitment could have been registered after a private break. That leaves two cases open, which this ERC handles at the application layer, without touching EIP-8425:

1. **Owners without a seed.** Raw keys, exchanges, HSMs and MPC setups cannot make a seed proof. Their only path is to migrate before the freeze, authorized by the key that is about to break.
2. **Owners who register early.** The private-break objection holds for any registration made after a break. It need not hold for one made before. Here the first entry is final against ECDSA: once an owner registers, a later break of their key cannot replace, append to or revoke the entry. Corrections use a hash secret, not the key.

Validators already get this: [EIP-8483](./eip-8483.md) has them commit PQ material long before BLS breaks, through a channel that does not depend on BLS. This ERC is the account-side counterpart. It needs no fork and works today. The registry only records commitments. Whatever reads it checks signatures or proofs against them: a future fork rule, a PQ smart account, or a 4337 validator.

### How it fits with the protocol proposals

- **[EIP-7932](./eip-7932.md)** numbers signature algorithms and derives their addresses from `keccak256(ALG_TYPE || pubkey)`. This registry uses the same numbers and the same hash, so an entry made today names the native PQ address its key would control.
- **[EIP-8288](./eip-8288.md)** aggregates PQ signatures and STARKs into one recursive STARK per block, which makes verifying them cheap. It says how a PQ signature is checked. This registry says which PQ key an account committed to before the break. A fork or account can check a key used under EIP-8288 against the account's entry.
- **[EIP-8425](./eip-8425.md)** recovers frozen accounts by seed proof. This registry covers owners without a seed, and its dispute record lets a fork decide how entries and seed proofs interact.
- **[ERC-8373](./eip-8373.md)** and PQ smart account proposals can read the registry to learn an account's committed key without a scheme table of their own.
- **PQ smart accounts,** whether they check PQ signatures in contract code (hash-based verifiers already run in the EVM) or under [EIP-8141](./eip-8141.md) frames. An account that moves its assets to one before an emergency needs nothing from this registry. An EOA that only delegates to such code under EIP-7702 keeps its secp256k1 key, which the protocol accepts until a fork turns it off; registering the same PQ key here tells that fork which key to keep. The registry serves every account that has not moved: an owner can commit today to the key their future account will use, for the cost of one storage write.

### Prior work

- **"Quantum disaster recovery" (ethresear.ch, 2018).** It commits to an HD secret and a new PQ key after a fork, then reveals them.
- **Michael Connor's "Post-quantum account recovery registry" (Ethereum Magicians, December 2024).** It stores a hash of a secret per address, proven later with a STARK. It disallows overwrites and leaves rotation and front-running open.
- **Pre-freeze commitments in earlier EIP-8425 drafts,** and the discussion of them in its Magicians thread, summarized above.
- **10102's `QuantumRecoveryRegistry`.** An ownerless contract that keeps an append-only history of commitments per account. Append-only means a forged signature can add entries after a break, so a consumer must choose between earliest-wins, which allows no correction, and latest-wins, where the attacker wins. This ERC keeps one entry that ECDSA cannot touch after the first write and rotates it with a secret. That gives earliest-wins with correction.
- **ACE-GF (ethresear.ch, December 2026).** It proposes committing to hashes of PQ public keys before the threat, and asks whether that should be standardized. This ERC is one answer.
- **[ERC-8373](./eip-8373.md).** It binds classical keys to PQ keys for signed artifacts and identity. This ERC covers recovering accounts, and the two are complementary.
- **Owner-managed key registries.** Rotation and revocation there are authorized by the address itself, so after Shor a forged signature rewrites them.

## Specification

The key words "MUST", "MUST NOT", "REQUIRED", "SHALL", "SHALL NOT", "SHOULD", "SHOULD NOT", "RECOMMENDED", "NOT RECOMMENDED", "MAY", and "OPTIONAL" in this document are to be interpreted as described in RFC 2119 and RFC 8174.

### Values

- `alg`: an [EIP-7932](./eip-7932.md) algorithm type. `0` is invalid here: it is secp256k1, the key being replaced.
- `commitment = keccak256(abi.encodePacked(alg, pk))`, where `pk` is the scheme's standard public-key encoding (for ML-DSA-44, the 1,312-byte FIPS 204 public key), not an expanded form a verifier may precompute from it.
- `secret`: 32 bytes, non-zero. It MUST NOT be derived from the account's secp256k1 key, and MUST be unique per chain, account and rotation epoch. Revealing a secret makes it public, so one secret shared between two accounts or two chains hands the other to anyone watching. A wallet MAY derive it from a 32-byte seed `E` that is not the secp256k1 key, as `keccak256(abi.encode(keccak256("PQRecoveryRegistry/secret/v1"), E, chainid, account, nonce))`, where `nonce` is the entry's rotation count.
- `rotationHash = keccak256(abi.encode(ROTATION_TAG, block.chainid, registry, account, secret))`, or `0` for a permanent entry that can never be rotated. `registry` is the registry's own address.
- `seal = keccak256(abi.encode(SEAL_TAG, block.chainid, registry, account, alg, commitment, nextRotationHash, secret))`
- `ROTATION_TAG = keccak256("PQRecoveryRegistry/rotation/v1")`
- `SEAL_TAG = keccak256("PQRecoveryRegistry/seal/v1")`
- `ROTATION_DELAY = 604800` seconds (7 days) and `MAX_SIGNATURE_LIFETIME = 604800` seconds (7 days)
- `REGISTER_TYPEHASH = keccak256("Register(address account,uint8 alg,bytes32 commitment,bytes32 rotationHash,uint256 deadline)")`, with the EIP-712 domain `name = "PQRecoveryRegistry"`, `version = "1"`, `chainId`, and `verifyingContract` = the registry

| `alg` | Scheme | Defined by |
|---|---|---|
| `0xD1` | ML-DSA-44 (FIPS 204) | [EIP-8051](./eip-8051.md) |
| `0xFA` | Falcon-512, SHAKE256 hash-to-point | [EIP-8052](./eip-8052.md) |
| `0xFB` | Falcon-512, Keccak hash-to-point | [EIP-8052](./eip-8052.md) |

Other schemes, such as SLH-DSA, take the algorithm type their EIP assigns under EIP-7932. The registry accepts any non-zero byte, so schemes added later need no new registry. A consumer MUST check a key against the stored `alg` and `commitment` together, and MUST ignore an `alg` it does not know.

With EIP-7932 types, `commitment` is `keccak256(ALG_TYPE || pubkey)`, the same hash from which EIP-7932 derives an algorithm's account address: its last 20 bytes are the native PQ address the committed key would control.

A wallet that makes the key from the same seed `E` SHOULD use, for ML-DSA-44, the FIPS 204 key generation from the 32-byte seed `keccak256(abi.encode(keccak256("PQRecoveryRegistry/ml-dsa-44/v1"), E, account))`, so that the key and the rotation secret come back from `E` and the account address alone, with any FIPS 204 implementation. `E` MAY be written as 24 BIP-39 words (its 256 bits and an 8-bit SHA-256 checksum).

### Interface

```solidity
interface IPQRecoveryRegistry {
    struct Entry {
        bytes32 commitment;
        bytes32 rotationHash;
        uint64 registeredAt;
        uint64 updatedAt;
        uint32 nonce;
        uint8 alg;
        bool keyAuthorized;
        uint64 contestedAt;
    }

    event Registered(address indexed account, uint8 alg, bytes32 commitment, bytes32 rotationHash, bool keyAuthorized);
    event Contested(address indexed account, uint8 alg, bytes32 commitment, bool keyAuthorized);
    event Sealed(bytes32 indexed seal);
    event Rotated(address indexed account, uint32 nonce, uint8 alg, bytes32 commitment, bytes32 rotationHash);

    function register(uint8 alg, bytes32 commitment, bytes32 rotationHash) external;
    function registerFor(
        address account,
        uint8 alg,
        bytes32 commitment,
        bytes32 rotationHash,
        uint256 deadline,
        bytes calldata signature
    ) external;
    function seal(bytes32 sealHash) external;
    function rotate(address account, uint8 alg, bytes32 commitment, bytes32 nextRotationHash, bytes32 secret) external;

    function entryOf(address account) external view returns (Entry memory);
    function entriesOf(address[] calldata accounts) external view returns (Entry[] memory);
    function domainSeparator() external view returns (bytes32);
    function registeredBy(address account, uint256 cutoff) external view returns (bool);
    function sealedAt(bytes32 sealHash) external view returns (uint256);
    function spent(bytes32 rotationHash) external view returns (bool);
    function commitmentOf(uint8 alg, bytes calldata pk) external pure returns (bytes32);
    function rotationHashOf(address account, bytes32 secret) external view returns (bytes32);
    function sealOf(address account, uint8 alg, bytes32 commitment, bytes32 nextRotationHash, bytes32 secret)
        external view returns (bytes32);
}
```

### Rules

All times are `block.timestamp`.

- `register` MUST revert if `alg` or `commitment` is zero.
  - If `msg.sender` has no entry, it MUST store one, set `registeredAt = updatedAt = block.timestamp` and `keyAuthorized = (tx.origin == msg.sender && msg.sender has no code)`, and emit `Registered`. A zero `rotationHash` is allowed and makes the entry permanent.
  - If `msg.sender` has an entry with the same `alg` and `commitment`, it MUST revert.
  - If `msg.sender` has an entry with a different `alg` or `commitment`, it MUST NOT change the entry. It MUST set `contestedAt = block.timestamp` if `contestedAt` is zero, and emit `Contested`.
- `registerFor` MUST revert if `block.timestamp > deadline` or `deadline >= block.timestamp + MAX_SIGNATURE_LIFETIME`. Every signature therefore expires before the earliest possible rotation. It accepts:
  - `account`'s secp256k1 signature of the EIP-712 digest of `Register(account, alg, commitment, rotationHash, deadline)`, 65 bytes, with `s` at most `secp256k1n / 2` and `v` 27 or 28. It then behaves as `register` for `account` with `keyAuthorized = true`.
  - Otherwise, if `account` has code that is not an EIP-7702 delegation (`0xef0100 || address`), the [ERC-1271](./eip-1271.md) magic value for that digest and signature. It then behaves as `register` for `account` with `keyAuthorized = false`.
  - Anything else MUST revert. Anyone MAY call it.
- `seal` MUST revert on zero or on a seal already recorded. Otherwise it MUST record `sealedAt[sealHash] = block.timestamp` and emit `Sealed`. Anyone MAY call it.
- `rotate` MUST revert if `alg`, `commitment` or `secret` is zero, if `account` has no entry, if the secret does not match the stored `rotationHash`, or if a non-zero `nextRotationHash` equals the stored `rotationHash` or is marked `spent`. A zero `nextRotationHash` is allowed and makes the entry permanent. On success it MUST mark the old `rotationHash` as `spent`.
  - Let `at = sealedAt[seal(...)]`. It MUST revert unless `at != 0`, `block.timestamp >= at + ROTATION_DELAY`, and `at >= updatedAt`.
  - Otherwise it MUST replace `alg`, `commitment` and `rotationHash`, set `updatedAt = block.timestamp`, increment `nonce`, and emit `Rotated`.
  - It MUST NOT change `registeredAt`. Anyone MAY call it.
- `registeredBy(account, cutoff)` MUST return `registeredAt != 0 && registeredAt <= cutoff`.
- `rotate` MUST NOT change `registeredAt`, `keyAuthorized` or `contestedAt`.
- The registry MUST have no owner, admin, upgrade path or fees. It SHOULD be deployed at the same address on every chain.

### Deployment

The registry is deployed on Ethereum mainnet at `0x0000000000002128fD14004c9f5EA831e93f2022` (transaction `0xea1dbac6276646510461d821ce0425e61e8dc1164d6e0cfbf221d2e23ae006b8`, block 26563370), with the reference implementation below. It was deployed through CreateX's `deployCreate3`, so the same deployer and salt give the same address on any chain where CreateX exists, whatever the bytecode. Its source is verified on Etherscan and Sourcify. The same creation data deployed it at the same address on Base (chain id 8453, transaction `0x0a30a0b0f98ce5e26d381d9fa13878d64df0b528d5653226be1df4db3cfd7342`, block 66418646), Arbitrum One (chain id 42161, transaction `0x9c6ed7868a2c940482df6fe6349eaa7fd8dc160b72df891b89bade70afaea26a`, block 530450388) and OP Mainnet (chain id 10, transaction `0xdeb85e1bf997df841e7796534bae0ca56e79434bb986992d0aaa177ed715e34c`, block 160438353), each verified on Sourcify. On every chain, the registry's runtime code hash (`extcodehash`) is `0x7f1f76240688d5064125d2a3601cd0e23e1296ca2703394140729d6929bbc59d`.

### Storage layout

So that a fork can read entries directly from state, the registry's layout is part of this standard:

- `_entries` is a `mapping(address => Entry)` at slot `0`. For an account, let `base = keccak256(abi.encode(account, uint256(0)))`.
  - `base` holds `commitment`.
  - `base + 1` holds `rotationHash`.
  - `base + 2` packs, from the least significant bits: `registeredAt` (bits 0-63), `updatedAt` (64-127), `nonce` (128-159), `alg` (160-167), `keyAuthorized` (168-175) and `contestedAt` (176-239).
- `sealedAt` is a `mapping(bytes32 => uint256)` at slot `1`. `sealedAt[seal]` is at `keccak256(abi.encode(seal, uint256(1)))`.
- `spent` is a `mapping(bytes32 => bool)` at slot `2`.

### Consumers

The registry records facts. Each consumer chooses its own policy. For a fork, the main choices are:

- **Cutoff.** Accept only entries with `registeredAt` at or before a cutoff, read from finalized state. A fork MAY then let a signature from the committed key install successor code.
- **Authorization.** A fork MAY accept only entries with `keyAuthorized`, that is, written by the account's own secp256k1 key rather than by code acting for it.
- **Disputes.** `contestedAt` supports several rules:
  - *first wins:* ignore disputes;
  - *order-independent:* exclude any entry disputed at or before the cutoff, then fall back to seed proofs;
  - *hybrid:* pick a date `S` by which ECDSA is presumed sound, and exclude an entry only if it was disputed before `S`, treating later disputes as forgeries.
  - Only *first wins* keeps every entry made before a break that nobody has noticed yet. See Security Considerations.
- **Rotation.** Rotations are authorized by the hash secret, not by ECDSA, so a fork MAY honor the live entry. A fork that wants the state at the cutoff reads it from that block.
- A consumer MUST read the stored `contestedAt`, not count `Contested` events: a signature for a different key can be replayed until its deadline and emits the event each time without changing state. Rotation does not clear `contestedAt`.
- A consumer that also accepts seed proofs MUST define which wins when the two conflict. It SHOULD let a valid seed proof prevail, since only the owner can make one. The entry then serves owners without a seed.
- An account or validator MAY accept `pk` for `account` when `keccak256(abi.encodePacked(alg, pk)) == entryOf(account).commitment`.

## Rationale

- **Registering once, never changed by ECDSA.** If a secp256k1 signature could overwrite an entry, a quantum attacker would do so for every account. Registration itself uses ECDSA, which is why `registeredAt` exists: a fork trusts only entries made before its cutoff. The registry cannot tell whether a first registration came after a private break. Nothing can, which is why registering early matters.
- **Disputes are recorded, never applied.** Discussions of pre-freeze commitments raised two needs that pull against each other. An owner who registers early should be protected from a later break. But an owner whose key was taken by a thief, who then registers first, needs a way to object. Recording the first dispute time without changing the entry serves both, and lets a fork choose between first-wins, order-independent and hybrid rules.
- **Recording who authorized the entry.** Code acting for an account (an EIP-7702 delegate, a session key, a module) can call the registry without the account's key. `keyAuthorized` lets a fork require the key itself. A direct call counts only when the account is the transaction's origin and has no code. Delegate code runs as the origin inside any transaction its EOA sends, for example in a callback, and under EIP-8141 a frame-validated account becomes the origin without any secp256k1 signature. Such accounts get `keyAuthorized` by signing `registerFor` with their key. For the same reason, an EIP-7702 EOA cannot register through ERC-1271: it always has its own key.
- **Rotation is needed.** People lose keys and make mistakes. Without rotation, a wrong entry is stuck forever, because a second registration is not allowed.
- **A hash secret, not a PQ signature, for rotation.** Verifying a PQ signature in the EVM costs over a million gas today, and the precompiles are drafts. A preimage is post-quantum, cheap, and works with any scheme. A wallet can derive the secret from the seed along a hardened, hash-only path, so there is no extra backup.
- **Seal then reveal.** A bare preimage in the mempool can be copied. The seal fixes the new key to the secret before the secret is public. An attacker's seal, made after the reveal, is newer and still has to wait the delay, and by then the secret has been spent. The rule `at >= updatedAt` stops seals left over from an earlier epoch.
- **Timestamps.** The cutoffs in EIP-8425 and related designs are timestamps, and block times differ between chains, so a time-based delay is the same everywhere.
- **Chain id, registry and account in every hash.** The registry has the same address on every chain, so a secret can't be replayed on another chain, at another registry or for another account.

## Backwards Compatibility

This ERC adds a new contract and changes nothing existing. Contracts that cannot call `register` cannot use it.

## Test Cases

With `chainid = 1`, `account = 0x0000000000000000000000000000000000000001`, `secret = 0x1111…11`, and `nextRotationHash = 0x2222…22` (each repeated to 32 bytes):

- `ROTATION_TAG = 0x5b9acc0dcd36a62b367ebaad5855bca5dce6feecca208aaa41d631d79ccdd0ef`
- `SEAL_TAG = 0xceab92070aa4aa79d2d6cd2b5a28e03c653dd3a4f8ab777f40f64e590ed5832d`
- `commitment(0x01, 0xaabbccdd) = 0xb22c9c1b6aa397011057df77b9353dcf86a8f3ea68a1c71e5070ed941a08fdcf`
- With `registry = 0x0000000000002128fD14004c9f5EA831e93f2022`:
  - `rotationHash(account, secret) = 0xbba4c63cd84a5354ae49b8b8d6e18ba1e41da24df60005bbb1bfa88eeb6f9c79`
  - `seal(account, 0x02, 0xb22c…fdcf, nextRotationHash, secret) = 0x4ec1740b4c43a1b041681baafd88e84a7f5fefb324570951eca4e212e2241395`

EIP-712, with chain id 1 and the same registry, signer key `0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80` (account `0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266`), `alg = 1`, `commitment = 0x…01`, `rotationHash = 0x…02`, `deadline = 2000000000`:

- `REGISTER_TYPEHASH = 0x0b251b8887f01cc6746b8f5a50915a84f5cb395b598df16dc5daff7fdaed7da5`
- struct hash `0x4b253fb8aac44c79955fafdf033cd27065cbd02cd866efc1d7f7c1a9a9934959`
- domain separator `0x18c84868eac47095eada2832323122d01a7103495ccd2e6c63e790efdb9a3a79`
- digest `0xff5bb7601a3a9bc72f1b9e2878d609c56c14c344d0ea19757a328c5312c75aa5`
- signature `0xc52f4dbd4ac91bb1fdfeb2c8e67c4a00e4878fe2b598e28370a4524ebd0c61d415bfd0024f1cf43775d0b598b710daa2c5af753b201d12bb4d8941581650de061c`

Key and secret from a seed, with `E = 0x68a79eaca2324873eacc50cb9c6eca8cc68ea5d936f98787c60c7ebc74e6ce7c` (the BIP-39 words `hamster diagram private dutch cause delay private meat slide toddler razor book happy fancy gospel tennis maple dilemma loan word shrug inflict delay length`), `account = 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266`, chain id 1, `nonce = 0` and the registry above:

- ML-DSA-44 seed `0x19da5e0c82c56f078bec4692824571e5aff83851a5b6d4b32485bfebcb55de04`
- `sha256(pk) = 0x684431a8574eedb0808095a1783caa1c44a6b4db41aa466a55a3ac43302995a8`
- `commitment = 0xc251c642014d96a4e928a3df1daa6fe84bb3809946e8356133303f16876a270e`
- `secret = 0x65dc925a47735651a83ecad741612d4dee4988489c8588047191bc695fcd4558`
- `rotationHash = 0x2806ebe5525632616a296ea98737df76ed1e1a0bdcef0b3fa71fb6b7d49a3c4e`

The reference tests also check that:
- a second registration never changes an entry: a different commitment only sets `contestedAt` once, and the same one reverts; registering from another address never touches an entry;
- `keyAuthorized` is true for a direct transaction from an account without code and for an ECDSA signature, and false for code, ERC-1271 and an EIP-7702 delegate running inside its EOA's own transaction; an EIP-7702 delegate cannot approve for its EOA;
- a spent rotation hash can never be set again (A→B→A is refused), a signature valid for seven days or more is refused, and no signature can be replayed after the earliest rotation;
- the storage layout matches the specification bit for bit;
- `rotate` reverts on a wrong secret (fuzzed), on a missing or too-young seal, on a seal older than the last update, on a zero secret, and on keeping the same rotation hash;
- `registerFor` accepts an EOA signature and an ERC-1271 approval, and rejects the wrong signer, changed fields, an expired deadline, a high-`s` copy, another chain, and a reverting wallet;
- an invariant run of 128,000 random calls, with the victim as `msg.sender`, never changes a registered entry;
- a front-running seal is useless;
- the hashes differ across accounts and chains.

## Reference Implementation

See [`PQRecoveryRegistry.sol`](../assets/erc-8810/PQRecoveryRegistry.sol) (Solidity 0.8.39, no dependencies; built with `via_ir`, optimizer runs 200, EVM version `cancun`) and [its tests](../assets/erc-8810/PQRecoveryRegistry.t.sol) (run with EVM version `prague` for the EIP-7702 cases).

## Security Considerations

- **Register early.** An entry made after quantum attackers exist could be theirs. Consumers MUST check `registeredAt` against a cutoff they trust.
- **Reveal carefully.** Calldata is public even when a transaction reverts. A reveal that fails, for example because its seal never landed, still publishes the secret, and an attacker can then seal first. Wallets MUST check with `eth_call` that the reveal will succeed, and SHOULD send it privately.
- **Censorship.** If the owner's reveal is censored for `ROTATION_DELAY` after an attacker has seen the secret, the attacker's seal can mature first. Seven days is chosen to make that impractical.
- **Unique secrets.** A secret reused across accounts or chains is exposed by its first reveal. See `secret` above.
- **Signed registrations.** A `registerFor` signature authorizes one registration with the stated values, for less than seven days, so it expires before the entry can be rotated. A leaked signature can only register what the owner chose. Clients SHOULD use short deadlines, and SHOULD NOT re-send an old registration after a rotation: it would record a dispute. ERC-1271 accounts decide for themselves what they approve.
- **Squatting.** Whoever first controls an account's key can register first. An owner who still holds the key can object, which sets `contestedAt`. The owner's policy choices are covered under Consumers.
- **Disputes after an undisclosed break.** Whoever can forge an account's signature can dispute its entry, which sets `contestedAt`. A rule that excludes disputed entries therefore trusts ECDSA up to its date. If someone breaks ECDSA before that date and nobody notices, they can void every entry, including those of owners without a seed, who have no other path. Only *first wins* keeps every entry made before the break, whether or not anyone has noticed it. A consumer SHOULD use it, and let valid seed proofs prevail, unless it can rule out an undisclosed break before the disputes it honors.
- **Registering publishes the public key.** An account that has never signed anything keeps its secp256k1 public key behind its address, where Shor's algorithm cannot reach it. Registering is a signature, so it publishes that key, and an early quantum attacker could then move the account's assets before any freeze. Wallets SHOULD tell an account that has never sent a transaction before it registers.
- **Seeds under classical protection.** A seed `E` that is stored, synced or recoverable under classical cryptography is only as strong as that cryptography: for example, one sealed with a secp256k1 key, or synced over elliptic-curve key exchange. Wallets SHOULD keep `E` offline, for example as its 24 words.
- **The same address on other chains.** CREATE3 fixes the address from the deployer and salt, not from the code. On a chain where the registry is not yet deployed, the deployer's key could place other code at its address. Consumers MUST check the code hash given under Deployment before they trust the registry on any chain.
- **Chain splits.** Stored hashes include the chain id, so on a split chain with a new chain id, entries keep working for consumers but cannot be rotated.
- **Secrets are single-use.** A secret that leaks before its reveal lets an attacker seal first. A secret derived from the secp256k1 key is worthless.
- **Rotation changes the key.** A consumer that caches `pk` SHOULD re-check that the commitment is still current.
- **Timestamps.** Block proposers can shift `block.timestamp` by a few seconds, which is negligible next to a cutoff or a seven-day delay.
- **The registry moves no funds.** Protection comes from a fork rule or an account that honors it. Assets moved before a freeze are out of scope.

## Copyright

Copyright and related rights waived via [CC0](../LICENSE.md).
