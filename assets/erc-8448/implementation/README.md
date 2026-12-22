# ERC-8448 implementation

`AgentOrderAmendments` is one contract that is both the ERC-8001 coordinator and the order application, as the
profile requires. It was written from the ERC-8448 and ERC-8001 texts and the deterministic vector, without reading
another implementation, and it uses no third-party contract library: EIP-712 hashing, ECDSA recovery (65-byte low-s
and 64-byte ERC-2098), ERC-1271 validation by STATICCALL, token calls and the reentrancy guard are in `src/`. It has
no constructor arguments; the EIP-712 domain is derived from `block.chainid` and `address(this)`.

It is a test implementation. It has not been audited and is not meant to hold value.

| Path | Content |
| --- | --- |
| `src/AgentOrderAmendments.sol` | The combined coordinator and order contract |
| `src/interfaces/` | ERC-8001 structs and interface; ERC-8448 terms, amendment data, views, errors and events |
| `src/lib/SignatureValidation.sol` | ECDSA, ERC-2098 and ERC-1271 validation selected by the signer's code |
| `test/` | 184 Foundry tests; `test/vectors/` holds copies of `../order-amendment-v1.json` and `../order-amendment-v1-chained.json` |

## Build and test

Solidity 0.8.30, EVM version `prague` (for the EIP-7702 delegated-buyer tests), Foundry 1.7.1. forge-std is used by
the tests only.

```sh
git clone --depth 1 --branch v1.17.0 https://github.com/foundry-rs/forge-std lib/forge-std
forge test
```

Expected: `184 tests passed, 0 failed, 0 skipped`.

`ChainedVectorTest` replays the chained vector in both signature forms, `ExecutionGasTest` finds the smallest gas
limit `executeCoordination` accepts and checks that the application receives the same gas at any limit, and
`Delegate7702Test` drives an EIP-7702 delegated buyer through ERC-1271.

Order creation, agreement, work submission and settlement are application-defined by the profile; this contract's
`createOrder`, `agreeOrder`, `cancelOrder`, `submitWork`, `acceptAndPay` and `refundAfterDeadline` are one choice
among many.
