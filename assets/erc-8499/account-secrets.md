# Account secret test case

Use the first mnemonic in [vectors.json](./vectors.json) with an empty passphrase.

Treat `example.org/app` as one label.

```json
["SLIP-0028", "60", "0", "example.org/app", "secret"]
```

Expected secret (32 bytes, hex)

```text
bc9aaeb1eb05e2683f8bf42429de251034d3b87432214e6549039dd4a15f0677
```
