# Account secrets for Ethereum applications

This separate draft describes how a wallet can recover an application secret, such as a shielded pool secret, along with an Ethereum account. It is outside the conformance requirements of ERC-8499.

## Derivation

Use the SLIP-0021 master node and account number from ERC-8499. The first label is provisional and for tests only.

```text
m / "SLIP-XXXX" / "60" / account / application_label / secret_label
```

The application label uses the account type naming rules in ERC-8499. A definer must reserve a distinct label for each application and keep it separate from account type and scheme labels. Each application defines the exact byte string for each secret label.

For the node `N` at that path, the secret is the 32 bytes of `Key(N)`. To obtain more bytes, define distinct secret labels and specify the order in which the resulting values are concatenated.

An application must never use these secrets as inputs to a scheme's key generation. For key pairs, define an account type with its own scheme labels and recovery rules.

## Recovery and export

On restore, check each discovered account for each supported application. The same account number gives the same secret across chains and account types for a given application and secret label. An application that needs separate secrets must assign distinct labels.

To export a secret, return only the requested value. A complete SLIP-0021 node would also give the recipient access to all descendants.

## Test case

The `account_secrets` entries in [vectors.json](./vectors.json) use account 0 and the single labels `example.org/app` and `secret`. The slash in the application name is part of the label.
