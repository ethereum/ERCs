---
eip: 8593
title: Accounts with Rolling One-Time Keys
description: Interface and wallet rules for smart accounts whose signing key is used up by signing
author: Artem Martiukhin (@artemmartyhin)
discussions-to: https://ethereum-magicians.org/t/erc-8593-accounts-with-rolling-one-time-keys/31026
status: Draft
type: Standards Track
category: ERC
created: 2026-12-29
requires: 1271, 4337, 7562
---

## Abstract

Hash-based signatures are the post-quantum signatures that need nothing but a hash function, and the
short ones are one-time: a key that signs two different messages is broken. A smart account can hold
such a key if every transaction installs the next key. This document specifies what such an account
exposes, what it must bind into the signed message, and what a wallet must and must not do with the key.
It does not specify a signature scheme. An account names its scheme, and the same wallet rules apply to
a single Winternitz key per transaction, to a small Merkle tree of keys per transaction, and to schemes
not yet written.

## Motivation

Several accounts of this kind exist as prototypes. They verify different signatures, but they all had to
answer the same questions, and they answered them differently or not at all:

1. **Which key is in force?** A wallet that has lost its counter, or a second device, has to learn it
   from the chain.
2. **How does the next key get there?** If it is not inside the signed message, anyone who sees a
   signature can install a key of their own.
3. **What happens when a transaction is replaced?** A fee bump with different contents, or a user
   operation that a bundler rejected and the wallet corrected, is a different message. With one one-time
   key per transaction the wallet must either reuse the key, which breaks it, or wait for a transaction
   that may never land.
4. **What does `isValidSignature` mean?** Signing an off-chain message uses up a key, and the chain does
   not know. The next transaction then reuses it.
5. **What if the signer's state is lost or wrong?** Restoring a seed from paper says which keys exist,
   not which were used.
6. **What does a failed inner call do?** The signature is public by the time the call fails.

These are properties of one-time keys, not of a particular scheme. A wallet that supports one such
account today cannot drive another, and each new account rediscovers the same failures. The third one
appeared on the first live run of the reference implementation: the EntryPoint of
[ERC-4337](./eip-4337.md) rejected the account's first user operation for a gas limit that was too low,
and the corrected operation was a different message.

There is a cost argument for fixing this now. Where a transaction pays a floor price per calldata byte
(64 gas per byte under the rules live on Sepolia since 2026), the size of the signature decides the cost
of a post-quantum transaction, and one-time signatures are several times shorter than stateless ones.
They will be used. The state they need should be handled the same way everywhere.

## Specification

The key words "MUST", "MUST NOT", "REQUIRED", "SHALL", "SHALL NOT", "SHOULD", "SHOULD NOT", "RECOMMENDED",
"NOT RECOMMENDED", "MAY", and "OPTIONAL" in this document are to be interpreted as described in RFC 2119
and RFC 8174.

### Terms

* **Key**: a 32-byte commitment stored by the account, for example a Merkle root over one-time public
  keys or the hash of a single one-time public key.
* **Sequence number**: the number of actions the account has accepted, recoveries included.
* **Action**: anything the key authorises: a call, a batch of calls, a user operation.
* **Rolling**: replacing the key in force by the key committed to in the action just accepted.

### Interface

```solidity
interface IRollingKeyAccount {
    event Recovered(uint64 indexed sequence, bytes32 newKey);

    function keyState() external view returns (bytes32 key, uint64 sequence);
    function keyScheme() external view returns (bytes32 schemeId);
    function signaturesPerKey() external view returns (uint256 count);

    function recoveryKey() external view returns (bytes32 key);
    function recoveryScheme() external view returns (bytes32 schemeId);
    function recoveryBudget() external view returns (uint256 count);
    function recoverDigest(bytes32 newKey) external view returns (bytes32);
    function recover(bytes32 newKey, bytes calldata signature) external;
}
```

`keyScheme` and `recoveryScheme` return the keccak256 hash of a published name that fixes the scheme and
every parameter a signer needs, for example `TS-XMSS-keccak256/N16/S16/R24/C32/T314/L20`. Parameters that
differ per account, such as a public seed, are exposed by functions the scheme defines.

`signaturesPerKey` is the number of different messages the key in force can sign for one sequence number:
1 for a single one-time key, `2^h` for a tree of height `h`.

### Rules for the account

1. **The next key is signed.** The message verified for every action MUST contain the key that will be
   in force after it. The account MUST NOT accept a next key from outside the signed message.
2. **The message is bound.** The message MUST also contain the chain id, the account's address, the
   current sequence number and a tag that differs between kinds of action. A signature for one kind of
   action MUST NOT verify as another kind.
3. **Accepting is rolling.** When a signature verifies, the account MUST, before any external call,
   store the next key and increase the sequence number by one.

   **Where validation cannot write.** Some transaction formats check the signature in a step that may
   not change state, and some designs keep the key outside the account, in a contract that only answers
   which key signed. There the code that accepts the signature MUST NOT accept it unless the same
   transaction contains a step that rolls the key and that nothing after the acceptance can undo: not a
   failure of a later step, not a batch it belongs to, not a lack of gas. The next key MUST be covered
   by the signature as in rule 1.
4. **A failed call still rolls.** If the authorised call or batch fails, the account MUST keep the new
   key and sequence number. It MAY report the failure. It MUST NOT revert the whole transaction for that
   reason alone, because the signature has been published and would stay valid.

   **But the call must have had its gas.** Where somebody other than the owner chooses the gas of the
   transaction, as with a direct call that anyone may relay, the signed message MUST contain the gas the
   account must still have when it makes the call, and the account MUST revert the whole transaction,
   key and sequence number unchanged, when it has less. Otherwise the relayer can give enough gas for
   the signature check and too little for the call, which then fails and, by this rule, spends the key.
   A revert here leaves the signature usable for the same message only, which is what the owner signed.
   Paths where the gas of the call is already under the signature, such as an ERC-4337 user operation,
   need nothing more.
5. **No off-chain signatures by the rolling key.** The account MUST NOT accept the rolling key for
   `isValidSignature` of [ERC-1271](./eip-1271.md), for permits, or for any check that does not roll the
   key. If it implements ERC-1271 at all, it MUST use a different key whose scheme is not one-time.
6. **One-time keys are bound to their position.** If the key commits to several one-time keys, the
   scheme MUST bind each one-time key to the sequence number, so that a key of one sequence number
   cannot be presented for another.

### Rules for recovery

7. The account MUST have a recovery key, fixed at creation or replaceable only by itself, whose scheme
   needs no signer state: a signature is determined by the secret and the message. A few-time scheme
   such as FORS qualifies. A one-time scheme does not. The recovery scheme MUST NOT be weaker against a
   quantum attacker than the scheme of the rolling key.
8. `recover(newKey, signature)` MUST verify `signature` over `recoverDigest(newKey)`, which is bound as
   in rule 2, then store `newKey`, increase the sequence number by one and emit `Recovered`. It MUST be
   callable by anyone.
9. `recoveryBudget` MUST return the number of recoveries after which the recovery scheme falls below
    its stated security level. Wallets SHOULD warn before that number is reached.
10. The recovery secret SHOULD NOT be derivable from the secret of the rolling key. The account cannot
    check this. Wallets MUST NOT derive both from one seed without telling the user that recovery then
    protects against lost state only, not against a stolen signer.

### Rules for the wallet

11. **Write before release.** The wallet MUST record that a one-time key is used, in durable storage,
    before the signature leaves the signer.
12. **Same message, same signature.** For a message it has already signed for the current sequence
    number, the wallet MUST return the stored signature and MUST NOT sign again, including with a
    different randomizer. The message here is the digest the account verifies, and two requests are the
    same message only if that digest is the same. Whatever changes it makes a new message, a fee
    included where the transaction format puts the fee under the signature. The wallet SHOULD keep the
    signatures of a sequence number until the block that moved the chain past it is final.
13. **Different message, different one-time key.** For each new message under one sequence number the
    wallet MUST use a one-time key that has not signed. When `signaturesPerKey` are used and nothing has
    landed, the wallet MUST stop and offer recovery.
14. **The chain is the counter.** Before signing, the wallet MUST read `keyState` and sign for that
    sequence number. If the chain is ahead of the wallet's record, the wallet moves to the chain's number
    and SHOULD check that the key in force is one it can derive; if it is not, somebody else recovered
    the account and the wallet MUST NOT sign. If the chain is behind a number the wallet has already
    signed for there, the wallet MUST NOT sign a new message: it is looking at the wrong network or
    another account, or the chain was reorganised. It MAY return the signatures it stored for the
    chain's number and for the numbers after it, as rule 12 says, if the key in force is the one they
    were made under. The wallet MUST keep this record separately for each chain id and account.
15. **Restored wallets assume the worst.** A wallet rebuilt from seeds MUST treat every one-time key of
    the current sequence number as used, and MUST obtain a new key by recovery before signing.
16. **One signer per one-time key.** A wallet MUST NOT sign from two copies of the same state. A wallet
    that supports several devices MUST give each device its own one-time keys of every sequence number,
    so that no two devices can choose the same one.
17. **One chain and one account per one-time key.** A one-time key MUST NOT sign messages for more than
    one chain, or for more than one account on a chain. The wallet MUST derive the keys of each chain
    separately, with the chain id in the derivation, so that no key of one chain is a key of another. It
    MUST also put the account's address in the derivation wherever the address is known before the key
    is made, which is every key except one the address itself depends on. Where chains have to share a
    key, such as a first key that gives an account the same address on each of them, the wallet MUST
    assign each one-time key of that key to one chain before any of them signs, as rule 16 assigns them
    to devices, and the key that the first action on each chain installs MUST be derived for that chain.
    A chain that has no one-time key of the shared key left to it MUST start by recovery. So does an
    account at an address whose first key was made for another chain: that key MUST NOT sign there, and
    the recovery installs a key derived for that chain and that address.
    After a chain split both sides hold the same key in force. On a side that takes a new chain id that
    key was made for another chain: it MUST NOT sign there, and that side starts by recovery as well.

### ERC-4337

An account that is also an ERC-4337 account:

* MUST take the next key from the `signature` field of the user operation, as its first 32 bytes, and
  MUST verify the rest of the field over a digest of `userOpHash` and that next key;
* satisfies rule 2 through `userOpHash`, which carries the chain id, the EntryPoint and the account, and
  through rule 6, which ties the one-time key to the sequence number;
* MUST roll in `validateUserOp`. Rule 4 then holds by construction: the EntryPoint does not revert
  validation when execution fails;
* MUST return `SIG_VALIDATION_FAILED` and MUST NOT roll when the signature does not verify;
* SHOULD use nonce key 0 only. Parallel nonce keys of the EntryPoint do not give parallel one-time keys.

During validation the account reads and writes one storage slot of its own, which
[ERC-7562](./eip-7562.md) allows.

## Rationale

**Why the key is opaque.** One 32-byte commitment covers a hash of a one-time public key, a Merkle root,
and a root of a hypertree. The wallet rules do not depend on which.

**Why a count of signatures per key and not just one.** A single one-time key per transaction makes
every replaced transaction a choice between key reuse and a stuck account. A small tree of keys per
transaction costs one or two extra hash values in the signature and removes that choice. The interface
lets an account say 1 and lets the wallet act accordingly.

**Why no event for an ordinary roll.** `keyState` already tells a wallet everything, and an event costs
gas on every transaction. Recovery is rare and worth watching for, so it has one.

**Why recovery must be stateless.** The recovery key exists for the moment when the signer's state
cannot be trusted. A recovery key that itself needs a counter fails in the same moment. A stateless
signature is long, and that is acceptable for an operation that should almost never happen.

**Why a failed call still rolls.** If the account reverted, the published signature would remain valid
for the same sequence number, and anyone could replay it later under conditions where the call succeeds.

**Why a rule for validation that cannot write.** Rule 3 assumes that the step which checks the signature
can store the next key. A frame transaction of [EIP-8141](./eip-8141.md), a draft, validates in a frame
that is read-only, and a shared key registry answers a question and changes nothing. In both the key
change is a separate step, and a step can fail, be part of a batch that is undone, or be given too little
gas. The reference implementation got the conditions wrong twice before its tests caught them: a
key-change step that carried value reverted and left the signed key in force, and a mode number changed
its meaning between two releases of the draft. The rule states the property and leaves the conditions to
each format.

**Why a rule about chains.** Rule 2 puts the chain id into the message so that a signature made for one
chain is worth nothing on another. The same binding makes the messages of two chains different, so a key
that signs on both has signed twice. An account sees its own chain and no other, and only the wallet can
keep the keys apart. The account's address is in the message for the same reason and has the same
effect. A wallet can come to hold two accounts on one chain, the one it made there and one recovered at
an address that was first made for another chain, and it must not use one key for both. The first
version of this document did not say so, and its reference wallet kept one record per file without
asking which chain the file was for.

**Why not ERC-1271.** An application that asks for a signature expects to be able to ask again. A
one-time key cannot give that. Applications can use on-chain approvals instead, which roll the key like
any other action.

**What this does not cover.** Accounts with one long-lived Merkle tree and a leaf counter are stateful
too, and rules 5 and 11 to 17 apply to them unchanged with the leaf index in place of the sequence
number. Their key does not roll, so rules 1 and 3 do not apply. Stateless schemes need none of this.

### Relation to other proposals

Several proposals in progress touch the same accounts. This document does not replace any of them.

**Chained Winternitz One-Time Keys** (ethereum/ERCs pull request 2347) fixes one scheme byte for byte,
with a single Winternitz key per step, and requires that every signed message commits to the next key.
Rules 1 to 3 and 5 here state the same discipline without fixing a scheme. The two differ on what
happens to an operation that never lands. That proposal keeps one key per step, gives every signature a
deadline and lets anyone retire the key after it. This document also allows a key that commits to
several one-time keys of one sequence number (rule 6): a replaced operation costs one of them and
nothing has to be waited for. That proposal's rationale counts an on-chain record of the used keys
among the costs of committing to several. No such record is needed when the keys belong to one
sequence number, because accepting any of them replaces them all. It also differs on recovery. There a
second authority, which may be a classical key, starts a delayed replacement. Here the recovery key is
checked by the account, needs no signer state and is no weaker than the rolling key (rule 7). The
derivation it recommends for a signer's secrets takes the chain id, the verifier and the account, so
keys derived that way follow rule 17 as they are.

**Post-Quantum Account Facts** (ethereum/ERCs pull request 2327) defines a read-only interface through
which an account states its scheme, its key commitment, its key index and every classical key that can
act on it. `keyState` returns the same commitment and index, and an account can expose both interfaces.
That proposal recommends a small Merkle root of one-time keys for operations that can expire.
`signaturesPerKey` tells a wallet how many such keys it has, and rules 6 and 13 say how they are used.

**Key derivation and signer state.** [ERC-8499](./eip-8499.md) specifies how a wallet derives
post-quantum keys from a recovery phrase, and its note on stateful keys requires the signer to store
its state before releasing a signature and to start a new instance after a restore from the phrase
alone. Rules 11, 12 and 15 agree with it. Rules 13, 14, 16 and 17 add what follows from the account
holding the sequence number: which one-time key signs a replaced operation, what the wallet does when
the chain and its record disagree, and how two devices, or two chains, share one account.

**Validator keys.** [EIP-8559](./eip-8559.md) defines a file that carries the record of used one-time
keys of a leanXMSS validator key between signers. A verifier there accepts a signature by any one-time
key, so the record is the whole protection. An account can ask more of the chain: under rule 6 it
refuses a one-time key that does not belong to the current sequence number, so a signer that lost its
record can misuse the keys of one sequence number and no others, and rule 15 sends it to recovery.

## Backwards Compatibility

The interface adds functions and does not change any existing standard. An ERC-4337 account that follows
it remains an ERC-4337 account. Applications that rely on ERC-1271 will not work with the rolling key;
that is intended.

## Test Cases

An account that follows this document passes at least these:

* a signature made for another chain, another account, another sequence number or another kind of action
  is rejected;
* a valid signature presented with a next key other than the signed one is rejected;
* an action whose call fails leaves the next key in force and the sequence number increased;
* an action relayed with less gas than its signed floor reverts and changes neither;
* `isValidSignature` does not accept a signature by the rolling key;
* `recover` succeeds when sent by an address that holds no key, increases the sequence number and emits
  `Recovered`, and an action signed before it no longer verifies.

A wallet that follows it passes at least these:

* asked twice to sign one message, it returns the same bytes;
* after a restart, asked again for a message it had signed, it returns the same bytes;
* when the record of a one-time key cannot be made durable, no signature leaves the signer; after a
  restart the same request is still refused while the record is not durable, even if it can be read;
* asked to sign a second message for the same sequence number, it uses another one-time key, and when
  none is left it refuses;
* restored from its seeds, it refuses to sign until a recovery has installed a new key;
* it refuses to sign a new message when the chain is behind its record, and any message when the key in
  force is not one of its own;
* it keeps a sequence number for each chain id and account, and no one-time key of it signs for two
  chains or for two accounts.

## Reference Implementation

A minimal account that follows rules 1 to 4 and 8, with the signature scheme left abstract. It shows the
order of the steps and is not the implementation the figures below were measured on.

```solidity
abstract contract RollingKeyAccount is IRollingKeyAccount {
    bytes32 private constant CALL_TAG = keccak256("RollingKeyAccount.call");
    bytes32 private constant RECOVER_TAG = keccak256("RollingKeyAccount.recover");

    bytes32 private _key;
    uint64 private _sequence;

    error BadSignature();
    error InsufficientGas();

    /// Whether `signature` signs `message` under `key`, by a one-time key bound to `sequence` (rule 6).
    function _verify(bytes32 key, uint64 sequence, bytes32 message, bytes calldata signature)
        internal
        view
        virtual
        returns (bool);

    /// Whether `signature` signs `message` under the recovery key, whose scheme needs no state (rule 7).
    function _verifyRecovery(bytes32 message, bytes calldata signature) internal view virtual returns (bool);

    function keyState() external view returns (bytes32 key, uint64 sequence) {
        return (_key, _sequence);
    }

    /// Rules 1 and 2: the next key, the chain, the account, the sequence number and the kind of action.
    function callDigest(address to, uint256 value, bytes calldata data, bytes32 nextKey, uint256 gasFloor)
        public
        view
        returns (bytes32)
    {
        return keccak256(
            abi.encode(CALL_TAG, block.chainid, address(this), _sequence, to, value, keccak256(data), nextKey, gasFloor)
        );
    }

    function execute(
        address to,
        uint256 value,
        bytes calldata data,
        bytes32 nextKey,
        uint256 gasFloor,
        bytes calldata signature
    ) external payable returns (bool success, bytes memory result) {
        bytes32 message = callDigest(to, value, data, nextKey, gasFloor);
        if (!_verify(_key, _sequence, message, signature)) revert BadSignature();
        // Rule 3: the key rolls before any external call.
        _key = nextKey;
        ++_sequence;
        // Rule 4, second part: the call gets the gas the owner signed for, or nothing happens at all.
        if (gasleft() < gasFloor) revert InsufficientGas();
        // Rule 4: a call that fails does not undo the roll.
        (success, result) = to.call{value: value}(data);
    }

    function recoverDigest(bytes32 newKey) public view returns (bytes32) {
        return keccak256(abi.encode(RECOVER_TAG, block.chainid, address(this), _sequence, newKey));
    }

    /// Rule 8: anyone may send it.
    function recover(bytes32 newKey, bytes calldata signature) external {
        if (!_verifyRecovery(recoverDigest(newKey), signature)) revert BadSignature();
        emit Recovered(_sequence, newKey);
        _key = newKey;
        ++_sequence;
    }
}
```

The author's full implementation is the `rolling-xmss` project. Its key is the root of a Merkle tree of four
target-sum Winternitz keys and its recovery key is FORS, both over keccak256. It has an ERC-4337 account, a
clone factory for per-user instances, an account for frame transactions, and two wallets that implement
rules 11 to 16: a command-line signer, which can also split the one-time keys of every sequence number
between two devices, and a page that signs in a browser tab. Neither implements rule 17 yet: they derive
keys from the seeds alone, so one pair of seeds has to stay with one account on one chain. Rules 1 to 4 and
8 are checked symbolically for every answer a verifier could give, and the account has sent user operations
on Sepolia through two public bundlers.

As the sender of an EIP-8141 frame transaction, on the executable specification of that draft's devnet, the
same account pays 70,722 gas for a transaction with one call.

Measured cost of following these rules, whole transactions with an empty inner call:

| | Old gas rules | Rules live on Sepolia |
|---|---|---|
| direct call, 572-byte signature | 67,379 | 69,879 |
| user operation through EntryPoint v0.7 | 113,299 | 135,899 |
| the same from a minimal ECDSA account | 78,857 | 93,357 |
| recovery, 3,352-byte stateless signature | 156,340 | 236,440 |

## Security Considerations

**Key reuse cannot be prevented on chain.** If a signer breaks rules 11 to 17, two signatures by one
one-time key exist and the account cannot know. For the reference scheme this was measured: two or four
signatures by one key did not yield a forgery in about a thousand attempts each, eight did in
1 to 3% of attempts and sixteen in a quarter to a third, depending on the parameter set. Reuse is never
safe; these figures only say how fast it fails.

**Front-running.** Anyone can submit a signed action or a signed recovery. That is harmless because the
message fixes what happens, the gas the call is given included (rule 4). A wallet MUST NOT sign two
actions for one sequence number unless it accepts that either may land.

**Gas chosen by the relayer.** A call receives at most 63/64 of the gas its caller has left. An account
that rolls its key before the call and keeps the roll when the call fails hands whoever relays a way to
burn a signed action. In the reference implementation without a floor it works on calls that need about
200,000 gas or more; below that the account itself runs out after the call and the transaction reverts.
The attacker pays the gas and gains nothing but the owner's lost action, and in a call that swallows
the failure of an inner call it can do more than that. The second part of rule 4 closes it. Reported
for the reference implementation by Zealynx in December 2026.

**Recovery is a second way in.** Whoever holds the recovery secret controls the account. It deserves
more protection than the everyday key, not less, and rule 10 exists because the natural implementation,
one seed for everything, defeats the purpose.

**Griefing through recovery.** A recovery invalidates pending actions. Only the holder of the recovery
key can do that.

**More than one chain.** An account made from the same secrets on two chains has the same keys on both.
A wallet that keeps a correct record for each chain then signs two messages with every one-time key, and
neither account can know. A factory that derives the address from the first key makes this easy to reach:
the same address on two chains is the same first key. Rule 17 is the only protection.

**Recovery is per chain.** `recover` replaces the key on the chain it runs on and on no other. When a
signer's secret is stolen, the owner has to recover on every chain where keys from that secret are in
force, each time to a key from a new secret. That includes chains where the account does not exist yet
but can: where the same factory is deployed, anyone can create the account with its first key, and funds
may already be waiting at the address. There the owner creates the account and recovers, in one
transaction if the format allows. A recovery key shared between chains has one budget. The recoveries on
all of them count towards the number `recoveryBudget` reports, and an account can count only its own.

**An address made for another chain.** A wallet that derives per chain has a different address on each
chain where the address depends on the first key. The address of one chain can still come to exist on
another: where the same factory is deployed, anyone can create the account there with the first key of
its original chain, and people do send funds to the right address on the wrong chain. Under rule 17
that first key does not sign there. The owner creates the account and recovers it to a key derived for
that chain and that address, so the funds stay reachable, at the cost of one recovery from the shared
budget for each such address. A factory that put the chain id into the address would make these funds
unreachable instead.

The cases in these three paragraphs were raised in the discussion of this document by
douglasborthwick-cry.

**Reorganisations.** A reorganisation can remove the transaction that rolled the key after the wallet
has signed for the next sequence number. The chain is then behind the wallet's record with the old key in
force. The removed signature is public and verifies again, for the same message, so sending it again
uses no one-time key twice, and once it lands the signature for the next number verifies too. What the
wallet must not do there is sign something new (rule 14). A wallet that has dropped its stored
signatures can take them from the removed block, and if it cannot, it waits or recovers. Raised by
siriusthemaster in the review of this document.

**Chain splits.** After a split both sides hold the same account with the same key in force, and that key
was derived for the chain id before the split. While the two sides share a chain id, a signed action is
valid on both. Sending it to the other side is the same message under the same one-time key, so no key is
used twice, and rule 14 keeps the wallet from signing a new message where a side is behind its record.
Once a side takes a new chain id, its messages differ, and the key in force must not sign there
(rule 17). The owner recovers on that side to a key derived for the new chain id. The recovery key is
shared as well: its messages on the two sides differ, and both count towards one budget. A wallet that
knows for certain which one-time keys of the key in force have signed could give the others to the new
chain, as rule 17 does for a shared first key. A wallet that is not certain recovers. Raised by wighawag
in the discussion of this document.

**Lifetime.** Security bounds of hash-based schemes count the one-time keys made under one public
parameter. An account that never stops rolling has to move to fresh public parameters at a bounded
interval. The reference implementation derives a new seed every 2^20 one-time keys.

**Scheme identifiers are claims.** `keyScheme` tells a wallet how to sign. It does not prove that the
account verifies that scheme. Wallets SHOULD only drive account code they recognise.

**This document has not been reviewed.** Neither the rules nor the reference implementation have been
audited, and the security analysis of the reference scheme is the author's reading of the source papers.

## Copyright

Copyright and related rights waived via [CC0](../LICENSE.md).
