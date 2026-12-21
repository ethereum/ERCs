# ERC-8378 Reference Implementation

This folder contains reference implementations and tests for the Parametric Token Standard (ERC-8378).

## Assets Structure

```text
contracts/
├── base/                         # Shared ERC-8378 base contracts
│   ├── BaseStorage.sol
│   ├── BaseCore.sol
│   ├── BasePermissions.sol
│   ├── BaseToken.sol
│   └── BaseRouter.sol
├── interfaces/                   # Implementation token/engine interfaces and ERC spec
│   └── spec/                     # ERC interfaces
│       ├── IERC8378.sol
│       ├── IERC8378NonZeroSum.sol
│       └── IERC8378Permissions.sol
├── libraries/
│   └── Lib.sol                   # Pure mutation functions
├── mock/
│   └── AssetToken.sol            # Sample ERC-20 collateral mock
├── agentic/                      # Agentic token and engine implementation
├── bundle/                       # Bundle token and engine implementation
├── prediction/                   # Prediction token and engine implementation
└── tenure/                       # Tenure token and engine implementation

test/
├── Agentic.t.sol
├── Bundle.t.sol
├── Prediction.t.sol
└── Tenure.t.sol
```

> Compiling and running `test/` requires Foundry (`solc 0.8.30`) with `openzeppelin-contracts` and `forge-std` installed and remapped.

## The Four Implementations

All token implementations use a router-proxy pattern (to manage contract size) inheriting shared ERC-8378 logic from `contracts/base/`, accompanied by an external engine contract.

### 1. Tenure – Age‑Based Economics Token

Concept: A token where the parameter is `mintTime` (timestamp of mint). The engine awards progressive rewards on redemption that are proportional to the token's age.

- Parameter: `mintTime` (mutable, weighted average on transfer)
- Mutation: `weightedAverage` – when two holdings merge, the new mint time is a weighted average of the two
- Mint: Engine‑controlled (engine calls `mint`). `mintTime` is set to `block.timestamp` or `weightedAverage` as applicable
- Burn: Engine‑controlled (engine calls `burn` with a reward computed from age)
- Rewards are proportional to `(block.timestamp - mintTime)` – the older the token, the higher the reward points granted.

#### Use cases:

A. Yield-bearing (or credentials-bearing) tokens: link rewards to the age of the token.
B. Utility‑bearing tokens: stimulate token turnover to avoid holding costs whenever holders don't use the token for its designated purpose.

---

### 2. Prediction – Scalar Prediction Market

Concept: A token where traders mint predictions about the price of an asset at a given future resolution time. The token has two parameters: `prediction` (mutable, weighted average) and `round` (immutable, must match when merging). Token implements `permissions` (`IERC8378Permissions`) to filter inbound transfers/mints.

- Parameters:
  - `prediction` (mutable, weighted average on transfer)
  - `round` (immutable, 0–4; tokens with different rounds cannot merge). Every `round` has its resolution time
- Mutation: `weightedAverage` for `prediction`; conflict check for `round`
- Mint: Self‑mint – traders call `mint` directly with their preferred predicted price and round
- Burn: Engine‑controlled – engine calls `burn` when traders report their predictions
- The engine manages rounds (`active → reporting → claiming`). After the round closes, traders report by burning their tokens. Points are distributed inversely to prediction deviation
- Token contract does not allow `mint`/`transfer` to an account/sub-account with a different `round` parameter.

#### Use case:

Scalar prediction markets where liquidity is consolidated into a single pool, unlike binary markets that fragment liquidity by outcome layers.

---

### 3. Bundle – Portfolio Tokenization

Concept: A token representing a tokenized portfolio (bundle) of an underlying like WBTC and its inverse INV (`BUN`). The parameter is `anchor` – the WBTC price at which the portfolio's USD value is minimised. When two BUNs with different anchors merge, both `anchor` and total balance are recomputed using the convexity formula. `BUN` implements NZS transfers (`IERC8378NonZeroSum` with `debitAmount != creditAmount`).

- Parameter: `anchor` (mutable, complex non‑linear mutation)
- Mutation: `combine` – recomputes `anchor` and total balance when two holdings merge; resulting `creditAmount` may differ from `debitAmount` (and can be negative)
- Mint: Engine‑controlled – engine computes `anchor` from WBTC/INV deposit amounts and mints `BUN`
- Burn: Engine‑controlled – engine computes underlying WBTC/INV amounts from `anchor` and burns `BUN`

#### Use case:

Advanced derivatives engineering.

---

### 4. Agentic – Agentic Economy Token

Concept: A token carrying performance requirements for autonomous agents with two mutable parameters (`speed`, `quality`) and one immutable parameter (`sector`). Minting requires mock USDT collateral at a multiplicative price; redemption pays USDT minus a `sector`-dependent fee.

- Parameters:
  - `sector` (immutable, `0` = commercial, `1` = nonprofit)
  - `speed` (mutable, `clampedWeightedAverage` on transfer)
  - `quality` (mutable, `mutateQuality` preserving `(speed + 1) * (quality + 1) * balance`)
- Mint / Burn: `AgenticEngine.mint` prices tokens at `BASE_PRICE * (speed + 1) * (quality + 1) * amount / 1e8` USDT (`sector == 1` gated by origination whitelist); `AgenticEngine.redeem` burns tokens and pays USDT minus 3% (`sector == 0`) or 1% (`sector == 1`) fee.
- `upperSpeedLimit` (set via engine, default `10`) and `upperQualityLimit` (default `1000`) cap `speed` and `quality` independently on mint and mutation. Scaling `quality` 100× to `0..1000` (`N = 1001`) cuts `mutateQuality` floor-rounding loss (roughly `100\% / N / 2`) from ~4.5% to ~0.05%, while validators can still score `0..10` using parameter buckets (`0: 0–50`, `1: 51–150`, etc.). Time performance can be assessed against `K / 2**speed` formula.

#### Use case:

Trustless agent economies (e.g., ERC-8183 escrow settlements) where tokens carry parametric SLA guarantees.

## Scope & Disclaimer

This directory is a **reference implementation** of the ERC-8378 standard. Its sole purpose is to demonstrate the core parametric primitives—mutable/immutable parameters, sub‑account management, and deterministic mutation logic—in an executable, minimally complex form.

To keep the focus on these novel mechanics, the `Prediction` and `Tenure` examples deliberately abstract away economic safeguards and security layers:

- Minting is permissionless and does not require collateral.
- There are no supply caps, minting fees, or rate limits.
- Rewards are issued as illustrative virtual `POINTS` rather than a production‑ready incentive mechanism.

In contrast, `Bundle` introduces mock `WBTC` and `INV` tokens to demonstrate convex portfolio recombination (`combine`), and `Agentic` introduces a mock `USDT` token to demonstrate fee-differentiated redemption and SLA parameter conservation.

**When evaluating this standard, focus strictly on the on‑chain parameter semantics, sub‑account allowances, and transfer mutations.** Production economic, game‑theoretic, and security safeguards are out of scope for this demo.

## Gas Efficiency

The table below shows median gas consumption across 12 warm executions per function across the four reference implementations (`solc 0.8.30`, unoptimized):

| Function                 | Tenure    | Prediction               | Bundle          | Agentic                  |
| ------------------------ | --------- | ------------------------ | --------------- | ------------------------ |
|                          | _1 param_ | _2 params + permissions_ | _1 param + NZS_ | _3 params + permissions_ |
| `approveForSub`          | 46,165    | 46,187                   | 46,165          | 46,187                   |
| `allowanceOf`            | 14,905    | 14,905                   | 14,905          | 14,905                   |
| `parameterOf`            | 14,554    | 14,576                   | 14,554          | 14,576                   |
| `parametricBalanceOf`    | 14,117    | 14,139                   | 14,117          | 14,139                   |
| `transfer`               | 86,837    | 103,929                  | 121,090         | 120,497                  |
| `transferFrom`           | 98,472    | 115,674                  | 132,836         | 132,199                  |
| `parametricTransfer`     | 93,074    | 110,276                  | 127,438         | 126,712                  |
| `parametricTransferFrom` | 108,321   | 125,479                  | 142,685         | 141,981                  |
| `mint`                   | 72,129    | 93,614                   | 104,127         | 103,510                  |
| `burn`                   | 64,232    | 67,233                   | 65,996          | 70,024                   |
| `permitForSub`           | n/a       | 42,178                   | n/a             | 42,082                   |
| `permissionOf`           | n/a       | 13,551                   | n/a             | 13,551                   |

#### Methodology:

- Values represent the median gas cost across 12 warm executions with Super accounts (`subId = 1` for sub-account operations) and non-trivial mutations/permissions.
- `Router` `delegatecall` overhead is included; refunds are not included.

## Pure Functions in Libraries

All mutation logic is implemented as pure functions in `contracts/libraries/Lib.sol`:

```solidity
function weightedAverage(
  uint64 p1,
  uint256 b1,
  uint64 p2,
  uint256 b2
) external pure returns (uint64 newParameter);

function combine(
  uint64 a1,
  uint256 b1,
  uint64 a2,
  uint256 b2
) external pure returns (uint64 newAnchor, uint256 newBalance);

function clampedWeightedAverage(
  uint64 fromParam,
  uint256 fromAmount,
  uint64 toParam,
  uint256 toAmount,
  uint64 upperLimit
) public pure returns (uint64);

function mutateQuality(
  uint64 fromSpeed,
  uint64 fromQuality,
  uint256 fromAmount,
  uint64 toSpeed,
  uint64 toQuality,
  uint256 toAmount,
  uint64 newSpeed,
  uint64 upperLimit
) external pure returns (uint64 newQuality);
```

This emphasises their stateless, deterministic nature – they depend only on their inputs, never on contract state. This is a core requirement of the ERC for mutable parameter mutation functions.
