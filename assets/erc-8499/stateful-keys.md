# Stateful signing keys for Ethereum wallets

This optional extension to ERC-8499 covers schemes such as LMS and XMSS. The recovery phrase can reproduce key material, but it cannot tell the signer which one-time keys have already signed. The account needs a way to authorize a fresh instance when the device is lost.

The terms MUST, MUST NOT, SHOULD and MAY have the meanings given in RFC 2119 and RFC 8174.

## Creating an instance

Replace the key index in the ordinary path with two binary labels.

```text
m / "SLIP-XXXX" / "60" / account / account_type / scheme / context / instance / input_labels
```

- `context` is exactly 32 bytes. The account type MUST specify how it commits to the chain ID and SHOULD include the address in that commitment.
- `instance` is exactly 32 fresh bytes from a cryptographically secure random number generator. The signer MUST seed the generator with fresh entropy across restarts. It MUST NOT derive this label from the recovery phrase or other repeatable inputs.

Use SLIP-0021 and SLIP-0027 as in the main proposal. The provisional first label is for testing only. An instance MUST sign only for its committed chain.

## Releasing a signature

A signer MUST NOT hold an instance if it lacks reliable persistent storage or if its live memory or storage can be cloned.

1. Store the instance label with the signing state, including all one-time indices. Ensure concurrent requests cannot use the same index.
2. Before releasing any signature, persist the updated state and read it back to verify that the index cannot be allocated again. This applies to signatures given to a host for simulation and gas estimation.
3. If persistence or verification fails, withhold the signature. On suspected loss, copying or rollback, the signer MUST stop signing with that instance. The wallet SHOULD retire it on every chain where it was registered.

Two different signatures at one index can enable forgery even if a contract rejects a transaction. A signer cannot rely on the chain to detect every use.

## Restoring a device

A phrase-only restore MUST create new instances. A backup may resume signing only if the signer can establish that the restored state is current and no other copy can sign.

A stale record cannot establish that an index is unused. For a digest and index already recorded as signed, the signer MAY return the original signature byte for byte. It can replay the stored signature or verify the bytes against a stored hash before release. It MUST NOT release any different signature from stale state.

## Test case

The LMS entries in [vectors.json](./vectors.json) use a fixed context and instance for testing key derivation only. Decode the hexadecimal labels at the zero-based positions in `binary_labels` before deriving the inputs. A device test should also interrupt a state update, restore a stale backup and simulate two concurrent requests. No two different signatures may leave the device for the same index.
