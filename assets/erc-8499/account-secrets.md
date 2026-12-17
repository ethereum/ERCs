# Account secret test case

Use the first mnemonic in [vectors.json](./vectors.json) with an empty passphrase.

Treat `example.org/app` as one label.

```json
["SLIP-XXXX", "60", "0", "example.org/app", "secret"]
```

Expected secret (32 bytes, hex)

```text
4439628a41bf74331e0eb2569bb84fdcff232c8d942a0a4f16d6d8f953a7c63f
```
