# ERC-8291 reference implementation

Non-normative TypeScript reference implementation of ERC-8291 (SIWE-Gated NFT Media URI).

- `src/challenge.ts` builds the SIWE challenge for one exact private media resource.
- `src/authorization-header.ts` encodes and parses the `Authorization: SIWE` proof.
- `src/resource-binding.ts` builds and parses token-form and policy-form resource bindings.
- `src/authorization.ts` verifies the signature, consumes the nonce, and rechecks ownership,
  balance, approval, policy, or delegation.
- `src/nonce-store.ts` is an in-memory nonce store for development; production servers need
  durable, atomic nonce consumption.
- `examples/resource-server.ts` is a minimal resource server integration.
- `test/authorization.test.ts` covers the success and failure cases listed in the Test Cases section.

The code depends on `siwe` (v3), `viem` (v2) and `ethers` (v6, used by `siwe`); the tests use
`vitest`. Chain reads, delegation policy, protected storage, caching, rate limiting and auditing are
left to the resource server.
