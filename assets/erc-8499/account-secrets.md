# Account secret test case

The Account secrets section of ERC-8499 defines the derivation. This example uses the first mnemonic in [vectors.json](./vectors.json), `abandon` repeated 23 times followed by `art`, with an empty passphrase.

For account 0, the application label `example.org/app` and the secret label `secret` give five labels. The slash inside the application label is part of the label.

```json
["SLIP-XXXX", "60", "0", "example.org/app", "secret"]
```

The expected 32-byte secret in hexadecimal is

```text
4439628a41bf74331e0eb2569bb84fdcff232c8d942a0a4f16d6d8f953a7c63f
```

Switching EVM chains or rotating the signing key leaves this value unchanged. An application that needs separate secrets must give them distinct labels.
