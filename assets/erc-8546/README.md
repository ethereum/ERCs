# Reference implementation assets

These files are a non-normative copy of the reference package for this proposal, taken from
[Oraclizer/erc-trust](https://github.com/Oraclizer/erc-trust/tree/bcfa1777c4c12671efe4afbbc1c70631a32c419c) at commit `bcfa177`.
They implement kernel version 3 of this proposal. The ERC-3643 adapter departs from two rules of this
version, which the native token follows: it checks a nonzero `destination` of an `UNFREEZE` or
`UNRESTRICT` after the current effect rather than with the common rule, and it does not reject a `RELEASE`
whose nonzero `destination` is the declared prior holder.

- `contracts/`: the Solidity sources of `implementation/src` in that commit. `TrustToken.sol` is the
  native endpoint. `TrustDependencyBinding.sol` is the boundary to the four bound dependencies,
  `TrustNativeDecision.sol` and `TrustNativeTypes.sol` hold the pure helpers and records of the native
  profile, `TrustStorage.sol` its storage, `TrustErrors.sol` the shared errors, and
  `ERC7943RouteTicket.sol` the exact-use route ticket. `generated/IERCTrustKernel.sol` is generated
  from the machine-readable kernel definition, and `interfaces/` declares the ERC-20 and ERC-7943 interfaces
  that the native endpoint implements.
- `contracts/profiles/`: the ERC-3643 profiles for T-REX 5.0.1. `ERC3643V5Adapter.sol` is the endpoint of
  both the Partial and the Verified Full profile, with its holding engine (`TrexV5HoldingEngine.sol`), its
  checks (`TrexV5ProfileChecks.sol`), its records (`TrexV5ProfileTypes.sol`), and its sealing library
  (`TrexV5Sealing.sol`). `TrexV5TrustModules.sol` holds the two compliance modules, the rule module and the
  tracker module. `TrexV5SuiteGovernor.sol` deploys and seals an isolated Verified Full suite in one
  transaction, using `TrexV5SuiteWiring.sol` for the permissions of the suite, creation code held by
  `TrexV5CreationStore.sol`, and `TrexV5EmptyIdentityFactory.sol`, the identity factory of the suite, which
  binds no wallet. `ITrexV5.sol`, `TrexV5SuiteWiring.sol`, and `TrexV5TrustModules.sol` declare the
  T-REX 5.0.1 functions and module types that these contracts call.
- `vectors/conformance-v3.json`: the conformance vectors for the kernel interface in this proposal, kernel
  version 3.
- `case-lifecycle.svg`: the figure of the Specification section, drawn from the case transition table. It
  is part of the proposal text and is CC0.

The ERC-3643 contracts target T-REX 5.0.1 (tag `5.0.1`, commit `7b4fc4f`) and declare the upstream
functions they call instead of importing them, so no T-REX source is included. The build configuration,
tests, TypeScript SDK, formal verification artifacts and evidence records stay in the source repository.
The files under `contracts/` and `vectors/` are licensed under the BSD 3-Clause License in `LICENSE`; the
proposal text and its figure are CC0.
