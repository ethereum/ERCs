# Agent Coevolution: reference assets

Reference material for the Agent Coevolution proposal (ERC-9999 placeholder number).

| Path | Content |
|---|---|
| `contracts/IAgentCoevolution.sol` | Normative interface, role bits (`CoevolutionRoles`) and statement codes (`CoevolutionCodes`). |
| `contracts/AgentCoevolutionRegistry.sol` | Reference registry: one contract, no owner, no funds, ERC-165 and ERC-6372 (`mode=timestamp`). |
| `contracts/interfaces/` | Minimal ERC-165 and ERC-6372 interfaces. |
| `test/` | Foundry-compatible Solidity tests: registry behaviour, the three acceptance cases, the blind first round profile, a fuzz test of the commitment binding. |
| `vectors/vectors.json` | Interface identifiers, selectors, event topics, error selectors, enumeration orders, commitment vectors. |
| `schemas/coevolution-material.schema.json` | Envelopes for the off-chain material referenced by hash. |

## Running the tests

With Foundry (forge-std v1.9.x in `lib/forge-std`):

```
forge test -vv
```

With Hardhat 3, which runs the same Solidity tests (`npm install hardhat@3 forge-std@github:foundry-rs/forge-std#v1.9.7`):

```
npx hardhat test solidity
```

Compiler: Solidity 0.8.28, optimizer 200 runs, via-IR, EVM version cancun. The tests read the clock through `vm.getBlockTimestamp()` because via-IR may cache `block.timestamp` across cheatcode calls.

## Interface identifier

`IAgentCoevolution`: `0xeab0a16a` (XOR of the selectors of all functions in the interface; ERC-165 and ERC-6372 functions excluded).
