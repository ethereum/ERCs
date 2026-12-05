# Reference implementation assets

These files are a non-normative copy of the reference package for this proposal, taken from
[Oraclizer/erc-trust](https://github.com/Oraclizer/erc-trust/tree/af5a5c6ff96b6f41f6d5d232b9822840a8dc9da8) at commit `af5a5c6`.

- `contracts/`: the Solidity sources of `implementation/src` in that commit. `TrustToken.sol` is the
  native endpoint, `profiles/ERC3643TrustAdapter.sol` with `profiles/ProfileGovernor.sol` is the ERC-3643
  Partial adapter and its governor, and `profiles/ERC3643HookAdapter.sol` is the development hook adapter
  for fresh ERC-3643 deployments. `generated/IERCTrustKernel.sol` is generated from the machine-readable
  kernel definition.
- `vectors/conformance-v2.json`: the conformance vectors for the kernel interface in this proposal.

The build configuration, tests, TypeScript SDK, formal verification artifacts and evidence records stay in
the source repository. These files are licensed under the BSD 3-Clause License in `LICENSE`; the proposal
text itself is CC0.
