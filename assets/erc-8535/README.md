# Reference implementation and tests

Unaudited. Every file here is dedicated to the public domain under CC0-1.0.

| Path | What it is |
|---|---|
| `src/IProofAdapter.sol` | The adapter interface. The check passes it the entry's `vkHash`. |
| `src/IVerifierRegistry.sol` | `VerifierEntry` and the registry interface. |
| `src/VerifierRegistry.sol` | The registry. Its entries hold code hashes and no addresses. |
| `src/ProofCheck.sol` | `ProofStatus` and the check, steps 1 to 6, as an internal library. The caller names the copies of the code and the gas. |
| `src/Halo2EzklAdapterV4.sol` | An adapter for EZKL-generated Halo2 verifiers (KZG, BN254). It reverts if a precompile the verifier calls is missing. It accepts `vkHash` and does not read it, because the verifier embeds its own key. |
| `src/IProofCheckRecord.sol`, `src/ProofCheckRecord.sol` | The optional two-step record. |
| `test/` | Foundry tests. They run against mock verifiers (`test/mocks/Mocks.sol`). |

## Running the tests

With Foundry installed:

```
forge install foundry-rs/forge-std@v1.16.2 --no-git
forge test
```

Keep `foundry.toml` as it is. The adapter's code hash is part of every verifier id, so the compiler settings are part of the two reference ids that `test/ReferenceIds.t.sol` checks.

## What runs on mocks, and what does not

The verifiers behind the tests are `MockVerifier` contracts, not EZKL-generated verifiers.
- They have the same interface: `verifyProof(bytes, uint256[])`.
- They fail the same way, rejecting by reverting with no data.
- They spend a fixed amount of gas before deciding, as a generated verifier does before its final pairing.

The registry, the check, the exhaustion rule, the gas reservation and the record are therefore tested here in full. Forge cannot remove a precompile, so `test/MissingPrecompile.t.sol` runs the adapter's code with an account that has no code in place of each precompile it probes. `test/PinnedHelper.t.sol` covers a target that calls a helper contract, or a linked library through `DELEGATECALL`, with an adapter that pins the helper or library by address and code hash; the reference adapter's verifiers call no helper. Two files cover what an entry leaves to the presenter:
- `test/DestroyedCopy.t.sol`: a copy is created, registered and destroyed in one transaction, in five ways. In two of them the copied code has no `SELFDESTRUCT` or `DELEGATECALL`, and only its init code does. The attack runs in `setUp`, because Forge commits that as a transaction of its own.
- `test/SuppliedGas.t.sol`: the gas comes from the caller. It sweeps supplied amounts and gas limits, and raises a verifier's cost by half without changing any registered code.

Tests against real EZKL proofs and verifiers are in the reference implementation's repository. They cover an earlier version of the check, in which the entry stored the addresses and the exact gas; its measurements on the real verifiers are summarised below.

The two reference ids in `test/ReferenceIds.t.sol` need no verifier code. `computeId` takes the verifiers' code hashes and verifying-key hashes as declared values.

## Measurements on the real verifiers

These come from the reference implementation's repository, not from the tests here. A probe there called the earlier `Halo2EzklAdapter`, which answers `false` when its target runs out of gas, with `STATICCALL` and the allowance shown, on the Osaka schedule, against the two EZKL-generated verifiers of the reference entries. "Allowance" is the gas handed to the adapter, which the ERC calls `verifyGas`; "unspent" is `allowance - used`; step 6 is the ERC's 1/16 rule.

Caveat: the probe's code-hash reads were meant to warm both accounts, as a check does, but the compiler removed them as unused. The K=8 valid row therefore ran with the K=8 verifier cold; every other row ran after an earlier call had warmed both accounts.

| Case | Allowance | `used` | Unspent | Step 6 (1/16) |
|---|---:|---:|---:|---|
| Solo, valid proof | 600,000 | 580,620 (585,622 as the first call in a transaction) | 3.23% | `Valid` |
| Solo, valid proof, allowance swept 300,000 to 585,500 in steps of 500: 572 answers of `false` | swept | — | at most 1.80% (at 584,000); none at or above 6.25% | `Unverifiable`, all 572 |
| Solo, wrong output (fails at the final pairing) | 600,000 | 580,605 | 3.23% | `Unverifiable` (headroom too small) |
| Solo, proof byte flipped (fails early) | 600,000 | 23,244 | 96.1% | `Invalid` |
| Solo, wrong output, allowance 1.10 × valid path | 638,682 | 580,602 | 9.09% | `Invalid` |
| K=8, valid proof | 660,000 | 643,865 (verifier cold; 641,365 in a check) | 2.44% | `Valid` |
| K=8, wrong output (fails at the final pairing) | 660,000 | 641,350 | 2.83% | `Unverifiable` (headroom too small) |
| K=8, proof byte flipped (fails early) | 660,000 | 33,888 | 94.9% | `Invalid` |
| K=8, wrong output, allowance 1.10 × valid path | 708,251 | 641,347 | 9.45% | `Invalid` |

- **The real verifier stays shallow.** Its own exhaustion never left more than 1.80% unspent across the sweep, well under the 6.25% of step 6.
- **The first call costs more.** The first call in a transaction used exactly 5,000 more gas than a repeat call (585,622 against 580,622): the EIP-2929 cold-account charge, 2,500 each for the adapter and the verifier. `test_first_call_surcharge_is_eip2929_and_entries_are_sized_over_it` shows the same on a mock verifier. A check's code-hash reads warm both accounts first, but floors are sized from first calls, the larger figure.
