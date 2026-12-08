# Agent Coevolution: reference assets

Reference material for ERC-8537, Agent Coevolution.

| Path | Content |
|---|---|
| `contracts/IAgentCoevolution.sol` | Normative interface, role bits (`CoevolutionRoles`) and statement codes (`CoevolutionCodes`). |
| `contracts/AgentCoevolutionRegistry.sol` | The registry: a router that implements ERC-165 and serves every interface function from a module by delegatecall. No owner, no funds, immutable module addresses. |
| `contracts/modules/` | `SessionModule`, `CandidateModule`, `StatementModule`, `ViewModule`. Each is deployed once and has no state of its own. |
| `contracts/CoevolutionStorage.sol` | Storage layout and internal logic shared by the modules; block timestamps as the time base. |
| `contracts/ICoevolutionErrors.sol` | Custom errors. |
| `contracts/interfaces/` | Minimal ERC-165 interface. |
| `test/` | Foundry-compatible Solidity tests (56): registry behaviour, the router, the four acceptance cases, objection scope across sessions, minimum intake, the blind first round profile, a fuzz test of the commitment binding. |
| `vectors/vectors.json` | Interface identifiers, selectors, event topics, error selectors, enumeration orders, commitment vectors, a material hash. |
| `schemas/coevolution-material.schema.json` | Envelopes for the off-chain material referenced by hash, including derivation notes that mark each part as inherited from a parent or new. |

## Running the tests

With Foundry (forge-std v1.9.x in `lib/forge-std`):

```
forge test -vv
```

With Hardhat 3, which runs the same Solidity tests (`npm install hardhat@3 forge-std@github:foundry-rs/forge-std#v1.9.7`):

```
npx hardhat test solidity
```

Deployment order: the four modules, then `AgentCoevolutionRegistry(sessionModule, candidateModule, statementModule, viewModule)`. The largest unit has under 6 KB of runtime bytecode, so each deployment fits under a 2^24 per-transaction gas cap even where code deposit and new storage are priced several times higher than on mainnet.

Compiler: Solidity 0.8.28, optimizer 200 runs, via-IR, EVM version cancun. The tests read the clock through `vm.getBlockTimestamp()` because via-IR may cache `block.timestamp` across cheatcode calls.

## Interface identifier

`IAgentCoevolution`: `0x60892142` (XOR of the selectors of all functions in the interface; the ERC-165 function excluded).
