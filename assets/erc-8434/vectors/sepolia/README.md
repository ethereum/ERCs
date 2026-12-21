# Recorded resolver run — Sepolia reference deployment

`AIDRegistry` `0x01C05738eebD20DC80bBb9Fa1Ceb1165af8dA00F` (chain `11155111`), bound to ERC-8004 Identity Registry `0x8004A818BFB912233c491871b3d84c89A494BD9e`, agent `11039`. Both anchors were resolved by `tools/aid-resolve/resolve.js` with the chain pinned at block `11921903` (timestamp `1792085136`).

| File | Content |
| --- | --- |
| `resolved-A.json` | anchor A `0x7B21E11Cd89826cB76784d6f780514432f34dAAD`: `snapshot` (the on-chain reads and the Document the resolver consumed) and `resolved` (its output). A bound first, lost the predicate when the agent was transferred, was taken over by B, and retired naming B as successor; its identity facet is reported not attributable because it was observed outside A's authority interval. |
| `resolved-B.json` | anchor B `0xd6b24DF77E6f5e7BEFf51460a1d60C2fb7ac9eb2`: `ACTIVE`, one authority interval open from the takeover, identity facet in-interval. |
| `aid-document-A.json`, `aid-document-B.json` | the AID Documents as published on chain (`data:` URIs) at the pinned block. |
| `registration-file.json` | the agent's ERC-8004 registration file at the pinned block. |

Re-running `resolve.js` against a Sepolia RPC endpoint at the same block reproduces `resolved` from `snapshot`.
