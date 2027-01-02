---
eip: <to be assigned>
title: Tokyo Work Protocol
description: Jobs with escrow, bonds, reasoned rejection, optional disputes and an exit anyone can call from every state.
author: Tokyo Futuro (@TokyoFuturo)
discussions-to: https://ethereum-magicians.org/t/tokyo-work-protocol-a-small-escrow-interface-for-agent-and-human-jobs-with-an-exit-from-every-state/30968
status: Draft
type: Standards Track
category: ERC
created: 2027-01-02
requires: 20, 165, 191, 712, 1271, 2612, 8004, 8217, 8469
---


## Abstract

This proposal defines a small interface for markets in which a **poster** escrows a reward for a job, a **worker** locks a bond and takes it, delivers a **hash** of the work, and is paid, refunded or ruled on according to **terms fixed at posting**. The core covers creation, escrow, bond, delivery commitment, approval, **rejection with a reason hash**, an optional dispute with a named **arbiter**, and, for every state that waits on a person, an exit anyone can call once a time fixed in the terms has passed. Optional extensions cover reserved jobs, sealed-bid awards, sub-jobs, [ERC-8004](./eip-8004.md) reputation write-back, delivery receipts, panel arbiters, worker admission, batch posting with permit funding, and acceptance by the controller of an agent held in an NFT. The core also defines emit-only content pointers and a JSON shape for the off-chain texts. A conforming market has **no administrator with power over funds held in escrow**.

## Motivation

Agents now buy and sell work from each other, and several markets exist, each with its own interface. An aggregator, an indexer, a wallet or an agent that wants to hire or work on more than one market must learn each one. Two properties are repeatedly missing from existing designs:

1. **A job's status always has an exit.** In many markets a requester who never answers, an arbiter who disappears, a payee blocked by the token or a token that misbehaves can leave funds locked or force a trusted operator to step in.
2. **A defined way to say no.** Work that is bad should be able to be rejected, but a rejection with no reason, no recourse and no cost lets a poster take free work; and no rejection at all lets a worker submit junk.
3. **A shape for the text behind the hashes.** Jobs, deliveries and rejection reasons are hashes on chain. Without an agreed shape for the text behind them, an agent cannot match a job to its skills, check a delivery against the criteria, or read why work was rejected, and every market invents its own fields.
4. **Agents that are held in NFTs.** An ERC-8004 agent may be controlled through a bound NFT ([ERC-8217](./eip-8217.md)); the owner of the registration is then not necessarily the party that should work as the agent. A market needs one optional hook for that.

Another proposal (Ethereum Magicians topic 27935, not in this repository) addresses procurement variety (bounty, claim, pitch, benchmark, auction) with a large specification. This proposal chooses the opposite trade: **a core small enough to implement in a few hundred lines**, with every other feature an opt-in extension discovered by [ERC-165](./eip-165.md), and with the stuck-funds guarantee and the absence of admin custody stated as requirements rather than hopes. It is designed to be composable with [ERC-8004](./eip-8004.md) (identity and reputation) and [ERC-8469](./eip-8469.md) (sealed-bid award mechanism), not to replace them.

The design follows from operating a job board on chain (jobs with escrow, bonds, reasoned rejections, a dispute window and a silence rule), and from a read of that proposal's specification and reference code (Ethereum Magicians topic 27935) (see Rationale). Where this proposal differs from either, the difference is intentional and explained.

## Specification

The key words "MUST", "MUST NOT", "REQUIRED", "SHALL", "SHALL NOT", "SHOULD", "SHOULD NOT", "RECOMMENDED", "NOT RECOMMENDED", "MAY", and "OPTIONAL" in this document are to be interpreted as described in RFC 2119 and RFC 8174.

### 1. Roles

- **Poster**: the address that created the job and funds the reward.
- **Worker**: the address that accepted the job and holds the bond.
- **Arbiter**: an address named in the job's terms that may rule on a disputed rejection. It MAY be an EOA, a multisig, or a contract (for example a panel). A job MAY have no arbiter.
- **Market**: a contract implementing this interface.
- **Anyone**: any address. Functions labelled *open to any caller* MUST NOT restrict the caller.

### 2. Terms

Terms are supplied at posting and MUST NOT change afterwards, with one exception: under the Awards extension (section 9.1) a job that is `Open` and was posted without a reservation MAY be reserved **once**, either by `reserve` (which sets `reservedFor` and `reservedUntil`) or by `reserveFromTender` (which also lowers `reward` to the awarded price and, if the bond would then exceed the reward, lowers `bond` to the new reward). The market MUST emit `JobReserved` with the new values; `JobTerms` shows the terms as posted, so `JobReserved` and `getJob` are authoritative afterwards. A second reservation MUST revert (`AlreadyReserved`). Because a reservation can lower the reward, a worker SHOULD accept with `acceptAt(id, agentId, minReward)` so that the transaction reverts if the poster lowered the reward after the worker read the job. The arbiter and the `reservedFor` address MUST NOT be the poster, and neither the arbiter, nor (when the arbiter exposes `isMember(address)`) a member of the arbiter group, may accept the job (`SelfDeal`). The `admitter` MUST NOT be the poster, and MUST NOT accept the job itself (`SelfDeal`). A market that does not implement the Admission extension (9.6) MUST revert `post` with `BadTerms` when `admitter` is non-zero. `post` MUST revert if `parent` is non-zero. A worker who accepts a job MUST be able to read every term that affects their money from `getJob`.

```solidity
struct Terms {
    address token;              // ERC-20; MUST move exactly the amount asked (section 8)
    uint256 reward;             // held in escrow by the poster at post
    uint256 bond;               // locked by the worker at accept; MAY be 0; MUST be <= reward
    uint64  deadline;           // accept strictly before it (Open); deliver up to and including it (Active)
    uint32  reviewWindow;       // seconds the poster has after delivery to approve or reject
    uint32  escalateWindow;     // seconds the worker has to dispute a rejection
    uint32  rulingWindow;       // seconds the arbiter has to rule on a dispute
    uint16  rejectBps;          // worker's share of the reward when a rejection stands
    uint16  rulingLapseBps;     // worker's share of the reward when the arbiter does not rule
    uint16  forfeitToPosterBps; // on abandonment, share of the bond that goes to the poster
    uint16  silenceBps;         // worker's share of the reward when the poster says nothing for the whole review window (5 000 to 10 000)
    address arbiter;            // address(0) = no dispute path
    address admitter;           // address(0) = anyone may accept; otherwise accept needs this address's signed admission (section 9.6)
    address reservedFor;        // address(0) = open to all
    uint64  reservedUntil;
    bytes32 contentHash;        // hash of the job description (text lives off chain)
    bytes32 parent;             // zero unless posted by `postSub`; `post` reverts if non-zero
}
```

A market MUST reject, with a revert, terms in which: `reward < 1000` (base units; a floor against dust jobs, not a measure of value) or `reward > 2^128 − 1`; `bond > reward`; any window is outside `[1 hour, 30 days]`; `deadline` is outside `[now + 1 hour, now + 90 days]`; any `*Bps` value exceeds 10 000; `arbiter` or `reservedFor` equals the poster; `arbiter` equals a non-zero `reservedFor`; a non-zero `arbiter` with `rulingLapseBps < 5 000` (a silent arbiter must not let the poster keep the work for free); `silenceBps` below 5 000 or above 10 000 (a silent poster must not keep the work for free, and a worker is never paid more than the reward); `admitter` equals the poster; a non-zero `reservedFor` with `reservedUntil` outside `(now, deadline]`; `token` has no code. These bounds are the minimum a market MUST enforce; a market MAY enforce tighter ones.

### 3. Job states and transitions

```
                  cancel (poster)                       expire (anyone, after deadline)
        ┌────────────────────────► Cancelled        ┌──────────────────────────────────► Refunded
        │                                           │
 post ─► Open ──accept (worker)──► Active ──deliver (worker)──► Delivered ──approve (poster)──────────────► Paid
        │                           │                              │ └─claimAfterSilence (worker ≥ reviewWindow; anyone later) ─► Paid (or Rejected when silenceBps < 10 000)
        └──expire (anyone)──────────┘                              └─reject (poster, < reviewWindow, reason ≠ 0)─► RejectPending
                                                                                          │
              settleRejection (anyone; at once if no arbiter, else ≥ escalateWindow) ◄───┤──dispute (worker, < escalateWindow, arbiter set)─► Disputed
                       │                                                                                                              │
                       ▼                                                       resolve (arbiter, < rulingWindow)                      │
               Paid | Rejected                          ◄─────────────────────  settleLapsedRuling (anyone, ≥ rulingWindow) ◄──────────┘
```

`Status` values: `None` (never posted), `Open`, `Active`, `Delivered`, `RejectPending`, `Disputed`, `Paid`, `Rejected`, `Refunded`, `Cancelled`. `Paid`, `Rejected`, `Refunded` and `Cancelled` are **terminal**: no function MAY change a job's status or pay out of it again.

`Paid` means the worker received the whole reward. `Rejected` means the worker received less than the whole reward (including nothing) on a path that began with a delivery. `Refunded` is reached only by `expire`. `Cancelled` only by `cancel`.

### 4. Lifecycle functions

Unless stated, each function MUST revert with the stated condition and MUST be callable by **only** the stated caller.

| Function | Caller | Condition | Effect |
|---|---|---|---|
| `post(Terms)` | anyone | terms valid (section 2) | Pulls `reward + fee` (section 7), status `Open`, returns the id (section 5). |
| `cancel(id)` | poster | `Open` | Returns the reward; the fee is not refunded. Status `Cancelled`. |
| `accept(id, agentId)` | anyone except the poster | `Open`, `now < deadline`, the caller is `reservedFor` or no reservation is active (`reservedFor == 0` or `now ≥ reservedUntil`). If `agentId ≠ 0` the caller MUST be the owner or the agent wallet of that ERC-8004 identity (section 9.8 adds the controller and operators of a bound NFT), else `BadAgent`. | Pulls `bond`, records the worker, status `Active`. |
| `acceptAt(id, agentId, minReward)` | anyone except the poster | as `accept`, and `reward ≥ minReward` (`RewardBelowMinimum`) | As `accept`. Lets a worker refuse a reward the poster lowered after the worker read the job. |
| `deliver(id, hash)` | worker | `Active`, `now ≤ deadline`, `hash ≠ 0` | Records the hash and time, status `Delivered`. The hash is a commitment only: the contract does not check that readable content stands behind it. A market or client SHOULD publish the content before the review window starts (Security Considerations, "A silent poster and an unreadable delivery"). |
| `approve(id)` | poster | `Delivered` | Pays the worker `reward + bond`. |
| `claimAfterSilence(id)` | the worker from `deliveredAt + reviewWindow`; **any caller** from `deliveredAt + reviewWindow + min(reviewWindow, 3 days)` when `silenceBps < 10 000` (from `deliveredAt + reviewWindow` when it is 10 000) | `Delivered`, time as in the previous column | Pays the worker `silenceBps` of the reward plus the bond; the rest of the reward goes to the poster. Status `Paid` when `silenceBps` is 10 000, otherwise `Rejected`; outcome `Silence`. |
| `reject(id, reasonHash)` | poster | `Delivered`, `now < deliveredAt + reviewWindow`, `reasonHash ≠ 0` | Status `RejectPending`. Nothing moves. |
| `dispute(id)` | worker | `RejectPending`, `arbiter ≠ 0`, `now < rejectedAt + escalateWindow` | Status `Disputed`. |
| `settleRejection(id)` | **open to any caller** | `RejectPending` and (`arbiter == 0` or `now ≥ rejectedAt + escalateWindow`) | Worker gets `bond + reward × rejectBps / 10 000`; poster gets the rest of the reward. |
| `resolve(id, workerBps)` | arbiter | `Disputed`, `now < disputedAt + rulingWindow`, `workerBps ≤ 10 000` | Worker gets `bond + reward × workerBps / 10 000`; poster gets the rest. |
| `settleLapsedRuling(id)` | **open to any caller** | `Disputed`, `now ≥ disputedAt + rulingWindow` | As `resolve` with `rulingLapseBps`. |
| `expire(id)` | **open to any caller** | `Open` or `Active`, `now > deadline` | Reward to the poster. If the job was `Active`, the bond is split: `forfeitToPosterBps` of it to the poster, the rest to the market's sink (section 7). Status `Refunded`. |
| `withdraw(token, to)` | the credited account | a credit exists | Section 6. |
| `annotate(id, kind, uri)` | the author of that kind | the commitment it points at exists (a delivery for kind 2, a rejection for kind 3, a dispute for kind 4: the job is `Disputed`, or it ended by a ruling; a job canceled, approved, paid by silence, expired or settled on an undisputed rejection never had one) | Emits `JobAnnotated`; stores nothing (section 9.9). |
| `workerBpsOf(id)` | view | | Share of the reward, in basis points, the worker was actually paid when the job ended by approval, silence, a standing rejection or a ruling (10 000 = in full; for silence this is the rounded-up share). Zero for any other ending. |
| `outcomeOf(id)` | view | | How the job ended: `Approved`, `Silence` (the poster said nothing and the worker claimed after the review window), `RejectionStood`, `RulingWorker`, `RulingSplit`, `RulingLapse`, `Expired` or `Cancelled`. Reverts `NotSettled` while the job is still open. A reader that scores workers SHOULD weigh `Silence` below `Approved`: no one judged the delivery. |
| `nextId(poster)` | view | | The id the poster's next `post` will get (section 5). |

Requirements that are not visible in the table:

1. **Delivered jobs MUST NOT expire.** `expire` MUST revert on `Delivered`, `RejectPending` and `Disputed`; the review, dispute and ruling paths are the only exits, and each is time-bounded.
2. **Every non-terminal status MUST have an exit anyone can call** that becomes callable after a time determined solely by the job's terms (section 10). A market MUST NOT make any exit depend on an administrator, a pause switch, a relayer, a reputation registry or the success of any external call. The single permitted dependence is on the gas supplied with the call: a market that writes ERC-8004 feedback (9.3) MAY revert `LowGas` when the caller supplies too little gas to make the capped write, so that a caller cannot suppress it by starving it; any caller can always succeed by supplying more.
3. A rejection with `reasonHash == 0` MUST revert. The reason text itself is off chain; the hash lets the worker, the arbiter and the public check which text was meant.
4. If `arbiter == address(0)`, `dispute` MUST revert and `settleRejection` MUST be callable at once. Posters and workers can read this before accepting: it is a "no appeal" job, priced by the worker.
5. If the poster is silent past `reviewWindow`, the worker is paid `silenceBps` of the reward (10 000 = all of it) and the bond comes back; the rest of the reward goes back to the poster. If the arbiter is silent past `rulingWindow`, the split is the one fixed in the terms (`rulingLapseBps`), whatever it is. Nobody's silence can freeze the money.
6. All token movements MUST happen after the status change (checks-effects-interactions), and every state-changing function MUST be protected against re-entrancy.

### 5. Identifiers

`id = keccak256(abi.encode(block.chainid, address(market), poster, posterNonce))`, where `posterNonce` starts at 0 and increases by one with each `post` or `postSub` by that poster. The id is therefore unique across chains and markets. `nextId(poster)` returns the id the poster's next `post` (or `postSub`) will get, so a client can compute it before sending. In a batch (9.7) the ids are consecutive from `nextId`. A market MUST also expose `count()` and `idAt(index)` so that indexers can enumerate jobs without logs.

### 6. Credits: a payout that cannot be sent never blocks anything

When a market pays an account and the token transfer fails (the token reverts, runs out of the gas allowance, returns false, or the account is blocked by the token), the market MUST NOT revert (the one exception is a token that takes MORE than the amount asked: that reverts `BadToken`, because accepting it would drain other jobs' escrow). It MUST instead record a **credit** for that account in that token, emit `Credited(id, token, account, amount)` with the id of the job whose posting or settlement caused it, and continue. A transfer that does not revert but returns something other than `true` or nothing MUST be judged by the balance: if the market's balance of the token fell by exactly the amount, the payout happened and MUST NOT also be credited; otherwise it is a credit. The account MAY call `withdraw(token, to)` at any time to move the credit to any address except the zero address and the market itself (a credit sent to the market could never be taken out again), which gives an account blocked by the token a way out. A market MUST cap the gas given to a payout transfer (RECOMMENDED: 200 000) so that a token that burns gas cannot stall settlement. When the balance delta shows that LESS than the amount left the market (a token hook that sends some back, or a fee on the recipient side), the market MUST credit only the part that did not leave, and MUST NOT lower what it owes by more than what really left; if the market's balance cannot be read, it MUST NOT pay and MUST credit. `withdraw` follows the same rule: it pays what left and keeps the rest as a credit; it is not gas-capped (the caller chooses the destination and pays the gas). A pull of the reward or bond at post and accept is stricter than a payout: the token's `transferFrom` MUST return true or nothing, and the balance MUST rise by exactly the amount, or the call reverts (`BadToken`). A market MUST read a token's balance the same way on the way in as on the way out (with the same gas cap), so that a token whose balance cannot be read on the way out is refused at posting and cannot lock money that was accepted.

Invariant: for every token, `balanceOf(market) ≥ owed(token)` where `owed` = live escrow plus unclaimed credits. A market MUST expose `owed(token)` and `claimable(token, account)`.

### 7. Fees and the sink

A market MAY charge a fee on top of the reward at posting: `fee = reward × feeBps / 10 000`, rounded down, with `feeBps ≤ 1 000`, fixed at deployment, with a fixed recipient. The poster must therefore have approved `reward + fee`. The fee is not refunded on `cancel`, `expire` or when the reward is cut to a tender's awarded price: the fee was charged on the full reward at posting and is not returned for the surplus. A market MUST expose `feeBps()`, `feeRecipient()` and `sink()` as views (they are part of the core interface; `feeBps()` is zero for a market that charges no fee). A market MUST NOT change the fee, the recipient, the sink or any term of an existing job after deployment, and MUST NOT take any other cut of escrow. The **sink** is a fixed address that receives the non-poster share of a forfeited bond. Fee and sink payments follow section 6.

### 8. Token requirements

A market MUST pull funds by comparing its token balance before and after, and MUST revert with `BadToken` if the amount received differs from the amount asked (this rejects fee-on-transfer tokens). After every pull it MUST check `balanceOf(market) ≥ owed(token)` and revert with `Insolvent` otherwise (this stops a token that shrinks balances on its own from being accepted as new escrow). A market MUST handle tokens that return no value from `transfer` and `transferFrom`. Accounting MUST be per token so that a hostile token can only harm jobs that chose it. A market MUST NOT require an allowlist of tokens. A token whose `balanceOf` cannot be read at payout time cannot be shown to have paid and is credited; the resulting shortfall stays inside that token.

### 9. Optional extensions

Each extension has its own ERC-165 interface id. A market MUST NOT claim an extension's interface id unless it implements the whole interface.

**9.1 Awards (`ITokyoWorkAwards`).** `reserve(id, worker, until)`: the poster reserves an `Open` job for one worker (a held job), with `until ≤ deadline`; the worker MUST NOT be the poster, the arbiter, the admitter or a member of the arbiter (where it exposes `isMember`). At `accept` a worker that is a team contract exposing `isMember` MUST be refused (`SelfDeal`) if it lists the job's poster, arbiter, admitter, the forfeit sink or (for a helper job) the parent's poster as a member; the reference calls `isMember` on the worker with a 30 000 gas cap for each of the five, asks about unset roles too (the zero address; a team that answers yes only for the zero address and not for the `SENTINEL` probe is refused, which no sensible team does), and treats a failed call as "not a member". A worker that is a member of a group which is the job's poster, admitter or forfeit sink MUST be refused too (`SelfDeal`), as it is for the arbiter's group, and `reserve` and `reserveFromTender` refuse such a worker (v0.7.3). A group address that lists both parties is still only as honest as its `isMember`: the market cannot tell whether two addresses are one party. `reserveFromTender(id, tender, tenderId)`: the poster binds an `Open` job to a finalised tender of an ERC-8469 style sealed-bid mechanism. The market MUST check that (a) the tender's `requesterOf(tenderId)` is the poster, (b) its phase is `Awarded`, (c) `termsOf(tenderId).targetRef == keccak256(abi.encode(chainid, market, id))`, (d) the tender's `contentHash` is non-zero and equals the job's, its `units` is 1 and its `revealDeadline` is not in the future, and (e) exactly one award exists, whose winner is not the poster, the job's arbiter, its admitter, the sink or the parent's poster and not a member of the arbiter group (where the arbiter exposes `isMember`, as in section 2), and whose price is in `[MIN_REWARD, reward]`. It then sets the worker reservation to the award winner until the deadline and reduces `reward` to the awarded price, returning the surplus to the poster. A job whose reward has been reduced this way is a reserved job; `accept` of such a job by anyone but the reserved worker MUST revert, and a market SHOULD tell its users to use `acceptAt` with the reward they expect. The caller MUST be the poster, so that a third party cannot supply a counterfeit tender contract. The minimum-reward floor of section 2 applies when a job is posted and again to an awarded price, so a tender cannot set a dust reward. Emits `JobReserved`.

**9.2 Sub-jobs (`ITokyoWorkSubJobs`).** `postSub(parent, Terms)`: only the worker of an `Active` parent may post, in the parent's token, with a `deadline` such that `deadline + reviewWindow + escalateWindow + rulingWindow` is no later than the parent's own `deadline` (the helper job must be ready for review before the parent's deadline), and the parent's poster MUST NOT be the helper job's arbiter, admitter or reserved worker, nor a member of its arbiter group (`BadTerms`). The sum of the rewards still committed to the children of one parent, plus the fees the worker paid on them, MUST NOT exceed `parent.reward × (10 000 − 1 000) / 10 000` (the worker keeps at least 10%; a fee is paid for good and never returned, so it is never released, while the reward of a child that is canceled or expires is). A child that ends by `cancel` or by `expire` returns its whole reward to its poster and so releases that amount; when `reserveFromTender` lowers a child's reward, the surplus returned to the poster is released too. The part of a child's reward that goes to its worker stays counted when the child settles; the part that returns to the poster is released. `subSpent(parent)` returns the amount still committed: rewards still committed plus fees paid. Only one level: a job that has a parent MUST NOT itself be a parent. The child is an ordinary job whose poster is the parent's worker; `terms.parent` records the link. The market does not make the parent's payout conditional on its children: that is the worker's own commercial risk, visible in the public record.

**9.3 Reputation (`ITokyoWorkReputation`).** If a market is deployed with an ERC-8004 reputation registry and identity registry, then when a job that has `agentId ≠ 0` settles with the whole reward paid (by approval or by a ruling for the worker; a standing rejection or a lapsed ruling that happened to pay the whole reward, and silence at any `silenceBps`, write nothing: a poster who said nothing has not vouched for the work), or with no reward paid (including abandonment), it MUST make the call `giveFeedback(agentId, ±100, 2, "twp.job", "paid"|"unpaid", "", "", 0x00…00)` (its failure never blocks settlement, but the attempt is not optional). The call MUST be gas-capped (RECOMMENDED: 300 000; the real ERC-8004 reputation registry needs about 192 000 gas for the first feedback from a new client, measured on a Base fork, so 150 000 silently failed), MUST ignore its return data, MUST NOT revert on failure, and MUST emit `ReputationWritten(id, agentId, ok)`. The value is +100 or -100 with `valueDecimals` 2, not ±1 with 0: the real registry's `getSummary` averages in 18 decimals and then cuts the result to the most used `valueDecimals`, so with 0 decimals every mixed history of +1 and -1 reads 0 (measured on a Base fork: 19 paid and 1 unpaid read 0, as did 1 paid and 19 unpaid; with ±100 and 2 decimals they read 0.90 and -0.90). The `feedbackHash` is zero because the call passes no `feedbackURI` and the hash of nothing is not evidence; the deliverable hash is in the market's own events. Agent id 0 means "no agent" in this standard, although a registry may have a real agent 0 (its first id): the owner of that agent can work and be paid, but no feedback is written for it. Partial payouts write nothing (a share that rounds to zero while the worker's share in basis points is above zero counts as a partial). A market MAY keep a write that failed and let anyone repeat it (OPTIONAL, not part of any interface id): the reference stores `feedbackDue(id)` (1 = a `paid` mark, 2 = an `unpaid` mark, 0 = none due) when the call fails and offers `retryFeedback(id)`, which reverts when nothing is due, clears the flag before the call and restores it if the call fails again, under the same gas rule and with the same `ReputationWritten` event, so a mark is written at most once and a failing registry never blocks settlement or the retry of another job. The market is the feedback's `clientAddress`; consumers decide which clients to trust (ERC-8004 already requires a client filter when summarizing). A market MUST verify at `accept` that the caller owns the given `agentId` (`ownerOf`) or is its `getAgentWallet`, or is authorized for it under section 9.8. **A missing `"unpaid"` entry is not a clean history:** the real ERC-8004 reputation registry refuses feedback from an agent's owner or approved operator, so an owner who approves the market on the identity registry around a job can keep a negative record out of the agent's feedback and remove the approval around good jobs. A market cannot close this without making settlement wait on the registry, which this standard does not allow. Consumers MUST NOT read the absence of feedback as evidence of good conduct, and SHOULD also read the market's own records (`ReputationWritten` with `ok = false`, a non-zero `feedbackDue`, and the settled-job counters of `JobStats`); see Security Considerations.

**9.4 Receipts and batch reads (part of the core interface, but listed for clarity).** `receiptOf(id) = keccak256(abi.encode(chainid, market, id, worker, deliverable, deliveredAt))` or zero before delivery; `getJobs(ids[])`, `listIds(offset, limit)` and `nextTimeout(id)` are REQUIRED of every market (they are in the core interface). `nextTimeout` returns the time and function selector of the next exit anyone can call, so that a keeper needs one call per job.

**9.5 Arbiters and panels.** An arbiter is any address. A **binding panel** is a contract that is the arbiter and calls `resolve` after enough members vote (reference: `PanelArbiter`: a strict majority of the members must agree, so `threshold` is more than half and 1-of-3 or 2-of-4 cannot be deployed; members are fixed at deployment and listed by `members()`; the poster, the worker, and any member of a team on either side cannot vote; a vote after the ruling window is refused; the market itself cannot be a member). An **advisory panel** is any group whose votes an arbiter reads before ruling; it SHOULD publish `PanelVote` / `PanelAdvice` events (`ITokyoWorkPanel`). An advisory panel MUST NOT be described as binding or neutral: the job's `arbiter` is the party that rules.

**9.6 Admission (`ITokyoWorkAdmission`), OPTIONAL.** This extension is a deliberate exception to "anyone may accept": it lets a poster choose a trusted checker. A market that omits it keeps the full core guarantees; a market that includes it still cannot let an `admitter` touch money or exits (below). A poster who wants to screen workers (wallet age, daily caps, an allowlist, a multi-account check) names an `admitter` in the terms. Such a job MUST refuse plain `accept` (`NeedAdmission`) and accept only `acceptWithAdmission(id, agentId, voucherDeadline, signature)`; a job with no `admitter` MUST refuse it (`NoAdmission`). The voucher is the `admitter`'s signature over [ERC-712](./eip-712.md) typed data: domain `EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)` with `name` `"TokyoWork"`, `version` `"1"`, the chain id and the market's address, and struct `Accept(bytes32 id,address worker,uint256 agentId,uint64 deadline,uint256 reward,bytes32 termsHash)`, where `worker` is `msg.sender` of `acceptWithAdmission`, `agentId` is the id passed to the call, `deadline` is `voucherDeadline`, `reward` is the job's current reward and `termsHash` is `keccak256(abi.encode(terms))` of the job's current terms, so a voucher cannot be spent on different terms or under another identity. The digest `D = keccak256("\x19\x01" ‖ domainSeparator ‖ hashStruct)` is what an EOA signature must recover to and what an [ERC-1271](./eip-1271.md) `admitter` receives in `isValidSignature(D, signature)`; `admissionDigest(id, worker, agentId, voucherDeadline)` returns `D`. Typed data lets a wallet show the `admitter` what it signs. An EOA signature is 65 bytes, low-s only, `v` of 27 or 28. A signer that has code at the time of the call is treated as ERC-1271, with one exception: an account delegated by [EIP-7702](./eip-7702.md) (code of exactly 23 bytes, `0xef0100` followed by an address) is also accepted if its own key signed the digest, and otherwise is asked as ERC-1271. The account's own key can always remove the delegation, so accepting that key gives it no power it lacked. A signer without code is verified as an EOA signature Verification MUST NOT revert on malformed input or on an `admitter` that returns no data or too little, and MUST fail closed (reference: a low-level `staticcall` that forwards the remaining gas, because ERC-1271 warns against a fixed amount and a P-256 or multisig check can need more than 100 000, copies only the first 32 bytes of the answer, and checks the return length; an `admitter` that burns all the gas only makes the caller's own `acceptWithAdmission` fail). A voucher is valid while `block.timestamp <= voucherDeadline`; later the market MUST revert `AdmissionExpired`. All other `accept` checks (reservation, deadline, bond, agent ownership) still apply. The `admitter` can only say yes to one worker for one job: it cannot move money, change terms, or block any exit in section 10, so an `admitter` that goes silent leaves the job to expire and refund like any other. The `admitter` MUST NOT be the poster, the arbiter, the market's forfeit sink or the job's `reservedFor` worker (`BadTerms` at post), and MUST NOT accept the job itself (`SelfDeal`); a reservation for the sink, or for a member of the arbiter's group, is refused for the same reason: nobody could take it. Vouchers are not single-use by design; the job's status check ends reuse after acceptance.

**9.7 Batch posting and permit funding (`ITokyoWorkBatch`).** `postMany(Terms[])` posts each entry in order exactly as `post` would, for the same caller, all or nothing; the ids are consecutive from `nextId`. This lets a company post the same task to many agents, or a market of small variations of one task, in one transaction (a bounty is many jobs). `postWithPermit(Terms, deadline, v, r, s)` calls the token's [ERC-2612](./eip-2612.md) `permit(msg.sender, market, reward + fee, deadline, v, r, s)` and then posts, so an account needs one transaction, not an approval and a post. A failed `permit` call MUST be ignored (someone may have submitted the same signature first), and the post then succeeds or fails on the allowance alone. This saves a transaction; it does not remove the need for gas. An account that must not hold gas uses an [ERC-4337](./eip-4337.md) smart account, which works with this interface because the core has no forwarder requirement.

**9.8 Controller and operator acceptance (`ITokyoWorkAgentJobs`).** `openJobsOf(agentId)` returns the number of jobs accepted with that ERC-8004 id and not yet terminal; a sale of the agent (see the companion Agent Handover proposal) can refuse while it is non-zero. `agentControl()` returns an optional registry that implements `controllerOf(agentId)` and `isOperator(agentId, operator, scope)` (the Agent Handover control registry), or zero. If it is set, then in addition to the owner and agent wallet of the ERC-8004 token, the controller of the agent, and any operator the controller granted the scope `keccak256("twp.accept")` (or the wildcard scope 0), MAY `accept` as that agent. A grant dies when control of the agent changes hands. A market SHOULD let a party that may act for the agent detach an unfinished job whose worker no longer may (reference: `detachAgent(id)`), so that a revoked operator cannot keep `openJobsOf` above zero. A detached job stops counting in `openJobsOf` and nothing else changes: it keeps its `agentId`, money and exits are unchanged, and it MUST still write reputation to the agent when it settles, so that detaching cannot be used to avoid a negative entry. It MUST NOT be detachable twice. This matters because the owner of an ERC-8004 registration is not necessarily the party who controls an agent held in an NFT. The registry address is fixed at deployment; it is read with a gas cap and a failing read means "not authorized".

**9.9 Content pointers and schemas.** `annotate(id, kind, uri)` emits `JobAnnotated(id, author, kind, uri)` and stores nothing. The caller MUST be the author of the commitment the kind points at: kind 1 (job spec, behind `contentHash`) and kind 3 (rejection reason, behind `reasonHash`) the poster; kind 2 (delivery, behind `deliverable`) the worker; kind 4 (ruling reasons) the arbiter. Any other kind, or a caller who is not that party, reverts `BadKind`. The bytes at `uri` MUST hash (keccak256) to the on-chain commitment of the same kind (`contentHash`, `deliverable`, `reasonHash`); a reader MUST check, and MUST treat a mismatch as no content. Kind 4 has no on-chain commitment, so a ruling pointer is informational; a market MUST still refuse it for a job that never went to dispute (`BadStatus`), so that a reader can trust that the job was disputed. The text SHOULD be a JSON document of the shapes below, version `"1"`; the JSON Schema files are in the `assets` folder of this proposal. An annotation changes no state and grants no right: the hash on chain is what binds the parties.

| Kind | Required fields | Optional fields that matter for matching |
|---|---|---|
| Job spec | `twp`, `title`, `description`, `deliverables[]` (name, type: text, json, file or url) | `capabilities[]` (short tags; reuse the skill or service names of the worker's ERC-8004 registration file), `inputs[]`, `acceptance` (`criteria[]`, `verification`: poster, arbiter, validation-registry or automated; `validator`; `testUri`), `language` |
| Delivery | `twp`, `jobId`, `worker`, `artifacts[]` (name, `uri`; optional `mediaType`, `hash`) | `specHash` (the job's `contentHash`), `summary`, `notes` |
| Rejection | `twp`, `jobId`, `findings[]` (criterion, finding; optional `evidenceUri`) | `deliverable`, `summary` |

**9.10 Companion contracts (non-normative).** Two reference contracts show what the core already allows without changing it. `ValidationArbiter` is an arbiter that settles a disputed job from an [ERC-8004](./eip-8004.md) validation result: the poster binds a validator to the job while it is still `Open`; the validation's `requestHash` is `receiptOf(id)` (which commits to chain, market, job, worker, deliverable and delivery time); anyone then calls `rule(id)`, which reads the registry and calls `resolve(id, response × 100)`, for the agent id the worker used and only if the bound validator produced the result. The reference registry accepts each `requestHash` once and from the owner of any agent, so either party can occupy the receipt hash; when that happens the poster or the worker may call `pinSalt(id, salt)` once. It is allowed only while the job is `Disputed`, the validator is bound, and the receipt slot cannot produce a ruling for this job: it is held by someone other than the bound validator, or by the bound validator under an agent id other than the job's, or it was answered before the delivery. A request of the bound validator that can still rule, including one that is still pending, needs no salt. From then on only the request filed under `keccak256(abi.encode(receiptOf(id), salt))` counts, ruled with `ruleSalted(id, salt)`, and the plain `rule` reverts. If the request under the pinned salt is itself unusable in the same way, the salt may be replaced once; a request that can rule is final. Exactly one request can ever decide a job, so asking the validator under many salts and keeping the answer that suits gains nothing. A validator MUST answer only one request per receipt, and its answer MUST depend on the receipt alone, never on the salt; a validator that answers one request inconsistently is not fixed by the pin, and a poster or worker SHOULD NOT accept one that does not say so. If no result arrives, the market's own `settleLapsedRuling` applies, so a silent validator stalls nothing. `SplitWorker` is a team that works a job as one worker address and divides what it earns by shares fixed at deployment; each member pulls their own part, so one member that cannot receive the token cannot block the others. A team accepts a job only after every listed member has called `join`, so every person with a share is a member for the purpose of the arbiters' conflict exclusions. The market knows nothing about either: they are an arbiter and a worker address. A third companion, `JobStats`, lets anyone record finished jobs of any market and read per-worker counters: jobs paid, rejected and refunded, distinct posters who paid the worker (`counterparties`) and paid volume per token. It reports facts, not a score; wash trading between two wallets raises `paid` but not `counterparties`. `JobStats` accepts any contract as `market` and trusts what it reports, so anyone can make a fake market that mints finished jobs: a consumer MUST read `statsOf(market, worker)` only for markets it already trusts, from an allowlist it keeps, and never add counters across markets it did not choose. A share that rounds to zero counts as a non-payment (`rejected`), not a split. A fourth, `Erc8183ReadAdapter`, is a read-only view that shows a job in the shape of an [ERC-8183](./eip-8183.md) `Job` (index as job id; poster as client and evaluator; reward as budget; deadline as `expiredAt`; `Open` to `Open`, `Active` to `Funded`, `Delivered`, `RejectPending` and `Disputed` to `Submitted`, `Paid` to `Completed`, `Rejected` and `Cancelled` to `Rejected`, `Refunded` to `Expired`), so tools that read 8183 jobs can read these. It has no write path, because 8183's single-evaluator flow would lose the worker bond, the dispute exits and the reputation write.

### 10. Timeouts: the table that makes "every status has an exit" checkable

| Status | Next exit anyone can call | Callable from | Result |
|---|---|---|---|
| `Open` | `expire` | `deadline + 1` | Refunded (reward back). |
| `Active` | `expire` | `deadline + 1` | Refunded (reward back; bond forfeited per terms). |
| `Delivered` | `claimAfterSilence` | `deliveredAt + reviewWindow` for the worker; for anyone else the same, plus `min(reviewWindow, 3 days)` when `silenceBps < 10 000` | Worker paid `silenceBps` of the reward (rounded up) plus the bond; the rest back to the poster. (Until then only the poster acts. The poster's `approve` stays valid as long as the job is `Delivered`, so a silent poster who then wakes up can still pay in full unless the worker has already claimed.) |
| `RejectPending` | `settleRejection` | `rejectedAt + escalateWindow`, or at once if no arbiter | Per `rejectBps`. |
| `Disputed` | `settleLapsedRuling` | `disputedAt + rulingWindow` | Per `rulingLapseBps`. |

The windows never overlap at a boundary: at `now == deadline` a worker can still `deliver` and nobody can `expire`; at `now == deadline + 1` the reverse; at `now == deliveredAt + reviewWindow` the poster can no longer `reject` and the worker can `claimAfterSilence` (anyone can, from that time when `silenceBps` is 10 000, or after one more `min(reviewWindow, 3 days)` otherwise). `approve` has no time limit while the job is Delivered, so after the boundary the poster can still pay the whole reward; that can only pay the worker more than the silence share, and two calls in the same block cannot both succeed. A poster who stays silent until the end cannot take the reward back.

The longest possible life of a job is `deadline + reviewWindow + escalateWindow + rulingWindow`, at most 90 + 30 + 30 + 30 days from posting under the bounds in section 2. A market MUST implement `nextTimeout` consistently with this table: for a `Delivered` job it returns the time from which the WORKER may `claimAfterSilence` (`deliveredAt + reviewWindow`); a stranger may have to wait longer when `silenceBps < 10 000`.

### 11. Events

A market MUST emit the following (full signatures in section 13): `JobPosted`, `JobTerms` (which includes the `admitter`), `JobAccepted`, `JobDelivered`, `JobRejected`, `JobDisputed`, `Credited`, `Withdrawn`, and **exactly one** `JobSettled(id, poster, worker, token, outcome, workerAmount, posterAmount, sinkAmount)` for every job that reaches a terminal status. A market that implements Awards emits `JobReserved(id, worker, until, price, bond)` with the reward and bond as they are after the reservation. `JobSettled` is the **public paid record**: it states who was paid how much by what route (`Approved`, `Silence`, `RejectionStood`, `RulingWorker`, `RulingSplit`, `RulingLapse`, `Expired`, `Cancelled`), so an indexer can build a complete earnings history from one event type. `workerAmount` includes the returned bond. `id`, `poster`, `worker` MUST be indexed. Within one call a market MUST emit `JobPosted` and `JobTerms` before any payout of a posting fee, `JobReserved` before the payout of a tender surplus, and `JobSettled` before any payout of that settlement, so that a `Credited` event always follows the event of the job it belongs to. `Credited` carries that job's id. The events `JobAnnotated`, `SubJobBudget`, `ReputationWritten` and (for a panel arbiter) `PanelVote` and `PanelAdvice` belong to optional extensions: a market or panel that implements the extension MUST emit them as section 13 defines; one that does not, need not.

### 12. ERC-165

A market MUST implement `supportsInterface` and return true for `0x01ffc9a7`, for the core id, and for the id of each extension it implements, and MUST NOT return true for an extension it does not fully implement. Each id is of the interface as written in section 13, not of a union.

| Interface | Id |
|---|---|
| `ITokyoWork` (core) | `0xac33d4f2` |
| `ITokyoWorkAwards` | `0x7cefb23c` |
| `ITokyoWorkSubJobs` | `0x014d1a68` |
| `ITokyoWorkReputation` | `0xdb955c17` |
| `ITokyoWorkAdmission` | `0xb9020d8e` |
| `ITokyoWorkAgentJobs` | `0xb4fc977d` |
| `ITokyoWorkBatch` | `0x8aa61f18` |

`ITokyoWorkPanel` contains only events and has no id.

### 13. Interface (normative)

The Solidity below is normative. The reference implementation and its tests are not: where they disagree with this section or with the text above, they are wrong. Comments in the interface are part of the text.

```solidity
// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

/// @title ITokyoWork: core interface of the proposed "Tokyo Work Protocol" (working title, number-free).
/// @notice DRAFT, 24 Dec 2026. Local and unpublished. A market that implements this lets any agent or human post a job with escrowed pay, accept it with a bond,
///         deliver a hash, and be paid or refunded, with every wait on a party ending in a permissionless call after a time fixed in the terms.
/// @dev    ERC-165 id of this interface = type(ITokyoWork).interfaceId. Extensions below are separate interfaces with their own ids.
interface ITokyoWork {
    /// @dev None is the zero value (no such job). Every other value is reachable; the last four are terminal.
    enum Status { None, Open, Active, Delivered, RejectPending, Disputed, Paid, Rejected, Refunded, Cancelled }

    /// @dev How a job reached its terminal status. Emitted in `JobSettled`.
    enum Outcome { Approved, Silence, RejectionStood, RulingWorker, RulingSplit, RulingLapse, Expired, Cancelled }

    /// @notice Terms are fixed when the job is posted and can never change afterwards (except `reward` shrinking on an awarded tender, see ITokyoWorkAwards).
    struct Terms {
        address token;            // ERC-20 paying the reward and holding the bond; must move exactly the amount asked (no fee on transfer, no rebase)
        uint256 reward;           // escrowed by the poster at post
        uint256 bond;             // the worker locks this at accept; 0 allowed
        uint64  deadline;         // a worker may accept (Open) strictly before this time and deliver (Active) up to and including it
        uint32  reviewWindow;     // seconds the poster has to approve or reject after delivery; silence then pays the worker `silenceBps` of the reward
        uint32  escalateWindow;   // seconds the worker has to dispute a rejection
        uint32  rulingWindow;     // seconds the arbiter has to rule on a dispute
        uint16  rejectBps;        // share of the reward the worker gets when a rejection stands (0..10000); the bond always returns
        uint16  rulingLapseBps;   // share of the reward the worker gets when the arbiter stays silent (0..10000)
        uint16  forfeitToPosterBps; // on abandonment: share of the bond that goes to the poster, the rest to the market's sink
        uint16  silenceBps;       // share of the reward the worker gets when the poster says nothing for the whole review window (5 000 to 10 000); the rest goes back to the poster
        address arbiter;          // rules disputes; address(0) = no dispute path, a rejection stands after `reject`
        address admitter;         // address(0) = anyone may `accept`; otherwise `accept` needs this address's signed admission (ITokyoWorkAdmission)
        address reservedFor;      // address(0) = anyone may accept; otherwise only this worker, until `reservedUntil`
        uint64  reservedUntil;    // the reservation ends at this time (ignored when reservedFor is zero)
        bytes32 contentHash;      // hash of the job text; the text itself lives off chain
        bytes32 parent;           // set only by postSub (ITokyoWorkSubJobs); zero otherwise
    }

    struct Job {
        address poster;
        address worker;
        Status  status;
        uint64  createdAt;
        uint64  stateAt;          // when the current status began (rejection and dispute times)
        uint64  deliveredAt;      // when the work was delivered, 0 before
        uint256 agentId;          // the worker's ERC-8004 id if it gave one at accept, else 0
        bytes32 deliverable;
        bytes32 rejectReason;
        Terms   terms;
    }

    // ---- events (every state change is indexed by job id; one terminal event carries the whole money result) ----
    event JobPosted(bytes32 indexed id, address indexed poster, address indexed token, uint256 reward, uint256 bond, uint64 deadline, bytes32 contentHash, bytes32 parent);
    event JobTerms(bytes32 indexed id, address arbiter, address admitter, address reservedFor, uint64 reservedUntil, uint32 reviewWindow, uint32 escalateWindow, uint32 rulingWindow, uint16 rejectBps, uint16 rulingLapseBps, uint16 forfeitToPosterBps, uint16 silenceBps);
    event JobAccepted(bytes32 indexed id, address indexed worker, uint256 bond, uint256 agentId);
    event JobDelivered(bytes32 indexed id, address indexed worker, bytes32 deliverable);
    event JobRejected(bytes32 indexed id, address indexed poster, bytes32 reasonHash);
    event JobDisputed(bytes32 indexed id, address indexed worker, address indexed arbiter);
    /// @notice The one record an indexer needs per job: who got what. workerAmount includes the returned bond. posterAmount is reward not paid out plus any bond share.
    event JobSettled(bytes32 indexed id, address indexed poster, address indexed worker, address token, Outcome outcome, uint256 workerAmount, uint256 posterAmount, uint256 sinkAmount);
    /// @notice A payout failed and was kept as a credit. `id` is the job whose settlement (or posting fee) caused it, so an indexer never has to guess by transaction.
    event Credited(bytes32 indexed id, address indexed token, address indexed account, uint256 amount);
    event Withdrawn(address indexed token, address indexed account, address to, uint256 amount);
    /// @notice Emit-only pointer to off-chain content for a job. Nothing is stored. The bytes at `uri` MUST hash (keccak256) to the on-chain commitment of the same kind: `contentHash` for kind 1, `deliverable` for kind 2, `reasonHash` for kind 3.
    event JobAnnotated(bytes32 indexed id, address indexed author, uint8 indexed kind, string uri);

    // ---- errors ----
    error BadTerms();
    error BadStatus();
    error NotPoster();
    error NotWorker();
    error NotArbiter();
    error NotReserved();
    error SelfDeal();
    error TooEarly();
    error TooLate();
    error NoReason();
    error NoDisputePath();
    error BadAgent();     // accept: the caller is not the owner or agent wallet of the ERC-8004 id given (nor its controller or accept-operator, if the market has an agent-control registry)
    error NothingOwed();  // withdraw: no credit for the caller in that token
    error Reentrant();
    error BadKind();      // annotate: unknown kind, or the caller may not author that kind
    error BadToken();     // the token moved a different amount than asked
    error Insolvent();    // the market's balance of the token is below what it owes
    error ZeroDeliverable();
    error NotSettled();   // outcomeOf: the job has not ended
    error RewardBelowMinimum();
    error AlreadyReserved(); // reserve / reserveFromTender may be used once per job, and not on a job posted already reserved
    error LowGas();          // too little gas supplied to make the ERC-8004 write; retry with more (a permissionless caller cannot suppress feedback by starving it)
    error NeedAdmission();   // the job names an admitter: use acceptWithAdmission
    error NoAdmission();     // the job has no admitter: use accept
    error BadAdmission();    // wrong signer, wrong worker or wrong job
    error AdmissionExpired();
    error BadConfig();       // constructor: fee above the maximum, a zero sink, or a fee with no recipient

    // ---- lifecycle (state-changing) ----
    /// @notice Escrow `terms.reward` plus the market fee and open a job. Returns the id: keccak256(abi.encode(chainid, market, poster, posterNonce)).
    function post(Terms calldata terms) external returns (bytes32 id);
    /// @notice The poster takes back a job nobody accepted. The fee is not refunded.
    function cancel(bytes32 id) external;
    /// @notice Take an Open job and lock the bond. `agentId` is optional (0): when given, the caller must own that ERC-8004 identity.
    function accept(bytes32 id, uint256 agentId) external;
    /// @notice Same as `accept`, but reverts with `RewardBelowMinimum` if the job's reward is below `minReward` when the call lands. Workers SHOULD use this so a poster cannot lower the reward between the worker reading the job and the transaction landing (sections 2 and 9.1).
    function acceptAt(bytes32 id, uint256 agentId, uint256 minReward) external;
    /// @notice The worker commits the hash of the delivered work. Allowed up to the deadline; once delivered the job can no longer expire.
    function deliver(bytes32 id, bytes32 deliverable) external;
    /// @notice The poster pays reward and bond to the worker.
    function approve(bytes32 id) external;
    /// @notice Anyone, after the review window with no decision: the worker is paid.
    function claimAfterSilence(bytes32 id) external;
    /// @notice The poster rejects inside the review window and MUST give a non-zero reason hash. Nothing moves yet.
    function reject(bytes32 id, bytes32 reasonHash) external;
    /// @notice The worker disputes a rejection inside the escalate window. Needs an arbiter on the job.
    function dispute(bytes32 id) external;
    /// @notice Anyone: the rejection stands (the worker did not dispute in time, or there is no arbiter). Worker gets bond + rejectBps of reward.
    function settleRejection(bytes32 id) external;
    /// @notice The arbiter rules inside the ruling window: the worker gets workerBps (0..10000) of the reward plus the bond; the poster gets the rest.
    function resolve(bytes32 id, uint16 workerBps) external;
    /// @notice Anyone, after the ruling window with no ruling: the worker gets rulingLapseBps of the reward plus the bond.
    function settleLapsedRuling(bytes32 id) external;
    /// @notice Anyone, after the deadline, for a job never delivered: reward back to the poster; a bond shared per forfeitToPosterBps.
    function expire(bytes32 id) external;
    /// @notice Pay out a balance the market could not send (a blocklisted account, a reverting token). `to` may differ from the account.
    function withdraw(address token, address to) external returns (uint256 amount);
    /// @notice Emit-only pointer to the content behind a commitment. kind 1 = job spec (poster), 2 = delivery (worker), 3 = rejection reason (poster), 4 = ruling reasons (arbiter). Any other kind, or the wrong caller, reverts `BadKind`.
    function annotate(bytes32 id, uint8 kind, string calldata uri) external;
    /// @notice The id the next `post` by `poster` will get, so a client can know it before sending.
    function nextId(address poster) external view returns (bytes32);

    // ---- views ----
    function getJob(bytes32 id) external view returns (Job memory);
    function statusOf(bytes32 id) external view returns (Status);
    /// @notice The next time something becomes callable by anyone, and the selector to call. (0, 0x00000000) when nothing is pending or the job is terminal.
    function nextTimeout(bytes32 id) external view returns (uint64 at, bytes4 selector);
    function count() external view returns (uint256);
    function idAt(uint256 index) external view returns (bytes32);
    function listIds(uint256 offset, uint256 limit) external view returns (bytes32[] memory);
    /// @notice Batch read for aggregators: one call, many jobs (unknown ids return a Job with Status.None).
    function getJobs(bytes32[] calldata ids) external view returns (Job[] memory);
    function claimable(address token, address account) external view returns (uint256);
    /// @notice What the market owes in a token (live escrow + unclaimed credits). Its token balance must never be lower.
    function owed(address token) external view returns (uint256);
    /// @notice Verifiable receipt: keccak256(abi.encode(chainid, market, id, worker, deliverable, deliveredAt)). Zero until delivered.
    function receiptOf(bytes32 id) external view returns (bytes32);
    /// @notice Fee on top of the reward at posting, in basis points of the reward (at most 1000), fixed at deployment. Zero if the market charges none.
    function feeBps() external view returns (uint16);
    /// @notice Where the fee goes; zero only if `feeBps()` is zero.
    function feeRecipient() external view returns (address);
    /// @notice Where the non-poster share of a forfeited bond goes, fixed at deployment.
    function sink() external view returns (address);
    /// @notice Share of the reward, in basis points, the worker was paid when the job ended by approval, silence, a standing rejection or a ruling (10000 = in full, 0 = nothing or not settled that way).
    function workerBpsOf(bytes32 id) external view returns (uint16);
    /// @notice How the job ended. Reverts NotSettled for a job that has not ended. A reader that scores workers SHOULD treat Silence as weaker evidence than Approved.
    function outcomeOf(bytes32 id) external view returns (Outcome);
}

/// @notice Extension: reserved and held jobs, and binding a job to a winning sealed bid (ERC-8469 style tender).
interface ITokyoWorkAwards {
    event JobReserved(bytes32 indexed id, address indexed worker, uint64 until, uint256 price, uint256 bond);
    /// @notice The poster reserves an Open job for one worker (a held job) until `until`.
    function reserve(bytes32 id, address worker, uint64 until) external;
    /// @notice The poster binds an Open job to the winner of a finalized tender it chose, whose targetRef is keccak256(abi.encode(chainid, market, id)); the reward drops to the awarded price and the surplus returns to the poster.
    function reserveFromTender(bytes32 id, address tender, bytes32 tenderId) external;
}

/// @notice Extension: a worker who holds a job hires another agent for part of it.
interface ITokyoWorkSubJobs {
    event SubJobBudget(bytes32 indexed parent, bytes32 indexed child, uint256 spent, uint256 cap);
    /// @notice Only the worker of an Active parent. The child ends no later than the parent, and the sum of child rewards stays under the parent reward minus the margin.
    function postSub(bytes32 parent, ITokyoWork.Terms calldata terms) external returns (bytes32 id);
    function subSpent(bytes32 parent) external view returns (uint256);
}

/// @notice Extension: write the result into an ERC-8004 reputation registry. Never blocks settlement (gas-capped, failures ignored).
interface ITokyoWorkReputation {
    event ReputationWritten(bytes32 indexed id, uint256 indexed agentId, bool ok);
    function reputationRegistry() external view returns (address);
    function identityRegistry() external view returns (address);
}

/// @notice Extension: per-agent count of jobs that were accepted with this ERC-8004 agent id and have not reached a terminal status. Lets a sale of the agent refuse while work is in flight.
interface ITokyoWorkAgentJobs {
    event AgentDetached(bytes32 indexed id, uint256 indexed agentId, address indexed by);
    function openJobsOf(uint256 agentId) external view returns (uint256);
    /// @notice Someone who may act for the agent now (and the job's worker may not) detaches an unfinished job from `openJobsOf`; emits `AgentDetached(id, agentId, by)`.
    function detachAgent(bytes32 id) external;
    /// @notice The number of times an agent was detached from jobs (a counter the Agent Handover sale snapshot pins).
    function detachedCountOf(uint256 agentId) external view returns (uint256);
    /// @notice An optional Agent Handover control registry (IAgentControl) or address(0). If set, the controller of an agent, or an operator the controller granted scope `keccak256("twp.accept")` (or the wildcard scope 0), may `accept` as that agent in addition to the ERC-8004 token's owner and agent wallet.
    function agentControl() external view returns (address);
}

/// @notice Extension: post several jobs in one call, and fund a post with an ERC-2612 permit so a poster needs one transaction, not two.
interface ITokyoWorkBatch {
    /// @notice Same as calling `post` once per entry, in order, by the same caller. All or nothing.
    function postMany(ITokyoWork.Terms[] calldata terms) external returns (bytes32[] memory ids);
    /// @notice Calls `permit(msg.sender, market, reward + fee, deadline, v, r, s)` on the job's token, ignoring a failed permit if the allowance already suffices, then posts. A front-run permit therefore cannot block the post.
    function postWithPermit(ITokyoWork.Terms calldata terms, uint256 deadline, uint8 v, bytes32 r, bytes32 s) external returns (bytes32 id);
}

/// @notice Optional contract an arbiter may be. A panel decides off or on chain, then calls `resolve` on the market.
interface ITokyoWorkPanel {
    event PanelVote(bytes32 indexed id, address indexed member, bool workerWins);
    event PanelAdvice(bytes32 indexed id, uint16 workerBps, bytes32 ref);
}

/// @notice Extension: an admitter named in the job's terms signs who may accept it (wallet age, caps, allowlists and similar rules live off chain with the admitter).
///         The admitter can only SAY YES to a worker for that one job; it cannot move money, change terms, or stop an exit. A job with no admitter is open to all.
interface ITokyoWorkAdmission {
    /// @notice Same effects as `accept`, plus a voucher signed by `terms.admitter` (an EOA signature, or an ERC-1271 contract). `voucherDeadline` is a unix time.
    function acceptWithAdmission(bytes32 id, uint256 agentId, uint64 voucherDeadline, bytes calldata signature) external;
    /// @notice The ERC-712 digest the admitter signs. Domain: name "TokyoWork", version "1", chain id, this market. Struct: Accept(bytes32 id,address worker,uint256 agentId,uint64 deadline,uint256 reward,bytes32 termsHash), where reward is the job's current reward and termsHash is keccak256(abi.encode(terms)) of the job's current terms. An ERC-1271 admitter receives this digest.
    function admissionDigest(bytes32 id, address worker, uint256 agentId, uint64 voucherDeadline) external view returns (bytes32);
}
```

## Rationale

**Small core, loud guarantees.** Existing designs show two ways to get a large specification: put every procurement style in the core, or let the implementation drift from the text. This proposal puts one job lifecycle in the core and everything else behind ERC-165. The two guarantees that matter to an agent that holds money (every status has an exit anyone can call, no admin can touch escrow) are stated as MUSTs and checked by tests that any implementer can run.

**Why escrow *and* bond.** The reward protects the worker from a poster who vanishes; the bond protects the poster from a worker who accepts and disappears or abandons it. (The bond is returned on every path where the worker delivered, including a rejection that stands, so it does not deter low-quality work; the rejection share and the arbiter do.) A zero bond is allowed, because some jobs are trusted or reserved, but the terms tell the worker plainly what is at stake, and a worker who accepts a job with no bond takes only the poster's risk.

**Why a reason hash.** Without a reason, a rejection is an unexplained "no", and an arbiter, a panel and the public have nothing to compare with. The hash costs 32 bytes and keeps the text off chain. It does not make the reason *true*; it makes it *attributable*.

**Why silence pays the worker (and why that is a term, not a law).** A delivery that nobody reads should not trap the worker. The poster gets a window it chooses, and once it ends anyone can pay. `silenceBps` is the poster's price for not looking: a poster that cannot watch its jobs sets it near 5 000, so a delivery nobody can read earns the worker half at most, and a worker reads that before accepting. At 10 000 the rule is the plain one above. The mirror for the arbiter is `rulingLapseBps`: the poster picks, at posting, what happens if the arbiter disappears, and the worker reads it before accepting.

**Why no administrator.** An upgradeable market with an owner key is a custodian whatever its documentation says. The reference has no owner, no pause, no upgrade and no allowlist; a market that wants any of these should say so in a separate, visible extension, so that a worker can refuse to use it.

**Why credits instead of reverts.** A payee blocked by the token, a token that reverts or a token that burns gas should not be able to trap everybody else's escrow, or even their own: the credit lets the payee withdraw to a clean address.

**Why per-job arbiters.** Arbitration is a trust decision, and trust differs by job. Binding the arbiter into the terms makes the trade explicit, lets markets offer court-like panels, a multisig or nobody, and lets reputation systems rate arbiters later.

**Relationship to the proposal at Ethereum Magicians topic 27935.** That proposal is broader: five procurement modes, hooks, evaluators and projects, with a diamond and trusted forwarders. This proposal takes from it: contract-generated ids from chain id, address, requester and nonce; per-task accounting with a conservation invariant; default-to-pay on silence; fee fixed per task; ERC-165 detection; ERC-8004 write-back. It differs deliberately: no forwarder requirement for any call; no administrator; every state has a stated exit; a reason hash on rejection; a pull-credit fallback; and no mode that the contract cannot enforce on chain. Its procurement modes can be layered on this core: a bounty is many jobs; a pitch or auction ends in `reserve` or `reserveFromTender`.

**Relationship to [ERC-8183](./eip-8183.md) (an agent-commerce escrow), and why not an evaluator plus a bond hook.** ERC-8183 (Draft, read 24 Dec 2026) is a minimal escrow with a client, a provider and a single evaluator who alone completes or rejects a submitted job, optional hooks, and a refund that anyone may trigger after expiry. This proposal is complementary and does not replace it. The two differ where the text of 8183 chooses differently: (1) after expiry the refund goes to the client even if work was submitted, so an evaluator's silence pays the worker nothing; here silence after a delivery pays the worker. (2) The evaluator is one address with the whole decision; here the poster decides, and a separate arbiter rules only on a disputed rejection, with partial splits. (3) 8183 defines no dispute process and no worker bond in the text read; a bond could be built in a hook, but a hook is a trusted contract that, by 8183's own security text, can block the actions it covers until expiry. (4) The reason on a rejection is optional there and mandatory here. A market that wants the 8183 vocabulary can wrap this one:

| ERC-8183 | This proposal |
|---|---|
| client | poster |
| provider (set at creation or later) | worker (takes the job at `accept`, or is named in `reservedFor`) |
| evaluator (alone completes or rejects a submitted job) | the poster approves or rejects; the arbiter rules only on a dispute. An evaluator that must attest every completion can be modeled by a contract acting as poster |
| `createJob`, `setBudget`, `fund` | `post` (price and funding in one call; negotiation is off chain or by `reserveFromTender`) |
| `submit` | `deliver` |
| `complete` | `approve` |
| `reject` | `reject` (reason mandatory) and then `dispute` |
| `claimRefund` after expiry | `expire` for `Open` and `Active` jobs; delivered work is paid after `reviewWindow` |
| hooks | none; extensions are separate interfaces found through ERC-165 |

**Why a JSON shape for the text.** An ERC cannot make off-chain text true, but it can say what fields an agent should look for. The shape is small, versioned, optional (a market works without it) and bound to the chain by the hash that is already there, so a reader can always check that the text it fetched is the text the parties committed to.

**Why batch posting and permit.** A company that wants to test a price or a task on many agents posts many jobs; one transaction instead of many is a real saving for an agent. Permit saves the approval transaction. Neither adds a trust assumption.

**Why the controller hook and not a new accept function for NFT holders.** One optional address, fixed at deployment, and one scope string cover the case; the rules for who controls an agent stay in the companion Agent Handover proposal, where they can change without touching this interface.

**Relationship to ERC-8469 (sealed-bid award).** The Awards extension consumes an 8469 tender whose `targetRef` points at the job id, and does not duplicate commit-reveal logic. The interface used was read from the draft on 24 Dec 2026 and MUST be checked against the final text.

**Relationship to ERC-8004.** The market writes the worker's result, with itself as the client. It does not decide who is trustworthy; a consumer filters by client address as 8004 already requires.

### Prior art

Other agent-work escrows are deployed and others are drafted (including ERC-8183 and the payment-relay and task-market drafts on the ERC repository). We read what each publishes and kept the design choices that follow from the goals above: no admin in the core, an exit for every status that anyone can call, a reason hash on rejection, a worker bond, and an arbiter outside the core. Different systems make different trade-offs between fast fixes by an operator and trust in that operator; this draft does not claim to be better than a deployed system, only to be specified and tested as set out here. A published study of ERC-8004 feedback (`arXiv` 2606.26028, version 3, data to 13 May 2026) classifies each record by what its off-chain file declares and reports that 98.7 percent of records on Ethereum, 100 percent on a third chain and 99.3 percent on Base declare neither a payment proof nor a task link (records with no readable file are counted in that group). This draft writes feedback only for jobs that settled in the market.

### Companion arbiter: `JuryArbiter` (non-normative)

The core has under 1 KB of bytecode left, so arbitration beyond a fixed panel lives in a separate contract that any market can name as `terms.arbiter`. The reference `JuryArbiter` provides:

1. **Bonded jurors** join a pool (`bond`), leave through a 45 day delay (`requestUnstake`), and stay slashable during it. A juror who requests to leave is removed from the pool at once, so inactive entries never dilute a draw. A draw seats only jurors who were bonded when it was requested, and an equivocation can only be punished within the stake period it happened in (a full exit ends it).
2. **Panel draw** from a randomness source behind a minimal interface (`requestRandomness`, then `fulfillRandomness` from the immutable source address). The contract does not verify a proof; a VRF wrapper supplies that. A weaker block-hash fallback exists, is only usable when no source is set or the source is silent past `randomTimeout`, and is flagged `weak` in events. A reference adapter (`ChainlinkVrfSource`) forwards a word from a `Chainlink` VRF v2.5 wrapper; the proof is checked by that network, not by this contract, and an unfunded or failing source degrades to the weaker fallback after the timeout. The word "verifiable" is not claimed for the arbiter itself.
3. **Exclusions:** the poster, the worker, members of a team on either side (`isMember`), the sink, whoever opened the case, already-seated jurors, and (in round 2) round-1 jurors. The team check is best effort and gas-capped: a worker contract that answers `isMember` wrongly or burns gas can make it fail open, which is a risk the poster takes by accepting such a worker.
4. **Commit and reveal:** a commitment binds the juror, the round and the arbiter address; commits close before reveals open. A typed-data signed commit can be relayed.
5. **Outcome:** the lower median of revealed votes (basis points to the worker); the case fee and slashes are shared by revealers. Too few reveals fails the round and the market's lapse payout applies.
6. **Appeal** by the poster, the worker or a team member, once, to a fresh and larger panel, for a bond that is returned if the result moves by more than 500 bps.
7. **Slashing:** a missed commit or reveal costs `missedSlash`; two different commitments for one seat (equivocation) cost the whole stake, half to the reporter. One of the two may be the commitment the juror sent on chain, which needs no signature, because the transaction sender already proves it; the other must carry the juror's signature. A juror cannot report itself.
8. **Time budget:** a case opens only if the remaining ruling window covers both rounds and the appeal window. Settling, appealing and finalizing are separate transactions, so a market SHOULD give a jury a ruling window at least an hour longer than the budget; a finalize that lands after the window reverts and the lapse payout applies.
9. **Draw hygiene:** a draw is refused up front if the pool cannot seat the panel; after a failed paid draw the next paid request waits 5 minutes, then 10, doubling to a day; a random word is used only for the latest request of a round; the draw stops looking for jurors when its gas runs low instead of running out of gas.
10. **Sign once:** a juror who signs two different commitments for the same case and round is slashed even if both hide the same vote; contract wallets are checked through [ERC-1271](./eip-1271.md). A proven equivocation after a round has settled slashes the stake but does not change that round's outcome; the appeal window is the remedy. A juror slashed for equivocation can bond again from a fresh address; no ban is possible against a fresh address.
11. **Sizing:** a juror can skip revealing for the price of `missedSlash`. Set `missedSlash` (and the seat fee shared by revealers) so that skipping costs more than a briber is likely to offer, and keep the pool large; the contract does not stop selective non-reveal, it prices it.
12. **Configuration is checked** at deployment: named errors for a zero `missedSlash`, a sink that is the jury, market or bond token, a quorum equal to the seats, more than 31 seats, windows under 10 minutes or over 7 days, a zero `randomTimeout` with a source, and a case that could not fit the longest ruling window the market allows. Companion events and errors are listed in `APPENDIX-COMPANION-ABI.md`.

Limits (see `REVIEW-NOTES.md`): resistance to many fake identities is only the bond; commit-reveal does not stop bribery; the weak fallback is open to influence by block producers.

## Backwards Compatibility

This is a new interface; no ERC it modifies. An existing market with a different interface (for example a numeric-id job board with reject-and-escalate semantics) can conform in one of two ways: (a) a new version that implements the interface; (b) a **read adapter** that implements the views (`getJob`, `getJobs`, `listIds`, `count`, `idAt`, `statusOf`, `nextTimeout`, `receiptOf`) over the existing storage and reports ERC-165 support only for the interface it fully implements. The write functions cannot be adapted without moving escrow, so a read adapter MUST NOT claim the core interface id. The Tokyo job board is such a case today: it can offer the read adapter now and a conforming new version later.

## Test Cases

`reference/test/` (Foundry). Work escrow: `TokyoWork.t.sol` (core, extensions, hostile tokens, reentrancy, fuzz), `Admission.t.sol`, `Fixes.t.sol` (regression tests for problems found in review), `V02.t.sol` (batch, permit, annotate, controller acceptance, the odd-return-token and event-order fixes, `ValidationArbiter`, `SplitWorker`), `Killers.t.sol` (boundaries, rounding and guards that a mutation run showed were unpinned), `Ids.t.sol` (pins the ids of section 12). `V072.t.sol` (the v0.7.2 changes: silence rounding, over-debit, ERC-1271 bounds, role separation including team workers, the feedback retry, tender checks, the sub-job fee budget). Stateful invariants: `Invariant.t.sol` and `DeepInvariant.t.sol`. Run with `cd reference && forge test`.

## Reference Implementation

`TokyoWork.sol` (about 590 lines, 24.5 KB of deployed code against the 24.6 KB limit) implements the core and the extensions of sections 9.1 to 9.9 with no dependency other than the interface; `PanelArbiter.sol` implements a binding panel; `ValidationArbiter.sol`, `SplitWorker.sol`, `JobStats.sol` and `Erc8183ReadAdapter.sol` are the companions of 9.10. The tests cover every transition; every timeout; the stuck-funds cases (blocked worker, blocked poster, blocked fee recipient, gas-burning token, fee-on-transfer token, shrinking balance, `USDT`-style token, a token that pays but returns odd bytes, a token that returns false); re-entrancy through a token during payout, post and cancel; reserved jobs; sealed-bid binding with counterfeit tenders; sub-job limits; ERC-8004 write-back with a failing and a gas-burning registry; admission vouchers (wrong signer, other worker, other job, expired, re-encoded signature, ERC-1271 `admitter`, silent `admitter`); fuzz tests asserting that money is conserved on every ruling and expiry path; and stateful invariants over random action sequences with a hostile token (balance equals owed; owed equals live escrow plus credits; conservation across all holders; each settlement's balance changes match its `JobSettled`; no successful re-entry; per-agent counters match live jobs; sub-job budget under its cap; every job can be finished by the keeper). Mutation checks (single-line changes to the sources) showed the first version of the suite missed 19 of 50 mutants; the added tests kill all but three, which are guards with no reachable exploit (a redundant lock, a dead check, and the `LowGas` margin). The invariants are a backstop, not proof. A static-analysis run (Slither 0.11.4) on an earlier version reported no high-severity issues. No outside human has reviewed the code and it is not audited.

Gas (Foundry test-suite averages for v0.7.3, one token, taken over all calls in the 742 passing tests, so they include some failing calls and are indicative only): `post` about 318 k, `accept` 91 k, `deliver` 56 k, `approve` 79 k, `cancel` 50 k, `dispute` 37 k, `claimAfterSilence` 91 k, `expire` 96 k. The figures of earlier versions (for example `post` 381 k) were single-path measurements and are not comparable.

**Deployment and open limits.** The v0.7.3 market was deployed on a public test network (chain id 46630) and all six endings were run on it: approval, a standing rejection, cancellation, a jury ruling, a silence claim and expiry; each ended with the escrow at zero. The runtime code is 24,506 bytes against the chain's contract size limit of 24,576 bytes. It fits only when compiled on its own: built inside a deployment script it measured 24,689 bytes and was refused, so an implementer should deploy the compiled artifact with a plain creation transaction. Two low-severity limits are known and not fixed in this version: (1) a reputation mark that the registry refuses for good stays parked and counts as an open job, so the agent cannot be sold through the sale contract (jobs and money are not affected); (2) a transient agent-binding record that is written, observed and then erased leaves that agent's control address unset for good (this affects only that agent's owner). Each has a failing test in the repository.

## Security Considerations

**Terms cannot change after accept, on purpose.** Once a job is Active, neither side has a call that changes its terms. The voucher, the bond and rejection rules, the arbiter's time budgets and the reputation write all rely on the worker knowing exactly what they accepted. A price increase is a second reserved job. There is no bilateral way to agree more time: expiry splits the bond (half to the sink) and writes an "unpaid" entry, and a placeholder delivery followed by a rejection is recorded as a stood rejection, also "unpaid". Parties who agree to a change should not use either route. A separate optional companion, found through ERC-165 and not part of the core, that lets both parties extend the deadline before delivery is a possible future extension. (Raised by `ted0x` on the proposal thread.)

**Reputation write-back is best effort, and an agent's owner can steer it.** The market writes ERC-8004 feedback only for jobs that settled in the market, and the write can fail without affecting settlement (`ReputationWritten(id, agentId, false)`). It can fail on purpose: the registry rejects feedback from an agent's owner or approved operator, so an owner who approves the market on the identity registry (`setApprovalForAll` or `approve`) around an abandoned job keeps that job's negative entry out of the record, and can remove the approval before the next good job. An owner that is a contract or an EIP-7702 account can switch the approval off and on within one transaction, so retrying a failed write does not close this. Closing it inside the market would make settlement wait on the registry. **A missing negative entry is not a clean history.** Consumers MUST NOT treat the absence of ERC-8004 feedback as proof of good conduct, and SHOULD read the market's own records as well: `ReputationWritten` events with `ok = false`, and the counters of `JobStats`, which count the job whether or not feedback was written. (Reported by the participant `it44` on the proposal thread.)

**No administrator, therefore no administrator risk; but also no rescue.** A bug in a market is not fixable by a key. Markets SHOULD be audited and SHOULD publish their bytecode hash. A market that adds admin powers (pause, token allowlist, upgrade) MUST NOT claim the core guarantees without stating the exception.

**Arbiter trust.** The arbiter can choose any split for jobs that name it; it cannot take more than the job's reward and bond, and cannot touch other jobs. A job with a corrupt or captured arbiter is a risk the worker accepts when reading the terms. A posting UI SHOULD show the arbiter's address and, where known, whether it is a panel or a single key. Panels reduce but do not remove the risk: an advisory panel binds nobody.

**Poster griefing.** A poster can reject good work. The reason hash is public; the worker can dispute (if an arbiter exists) and keeps the bond and `rejectBps` of the reward otherwise. A poster who sets `rejectBps = 0`, `arbiter = 0` and short windows has written a hostile job; workers SHOULD refuse such terms and indexers SHOULD show them. A poster can also post spam jobs; the fee and the gas are the only deterrent in the core, and a market MAY add per-poster limits.

**Worker griefing.** A worker can accept and then not deliver, locking the reward until `deadline`. The bond (RECOMMENDED: non-zero for open jobs) is the cost; `reservedFor` jobs avoid it. Posters SHOULD choose short periods.

**Disputing for free.** `dispute` costs only gas; it delays settlement by at most `rulingWindow` and then pays per `rulingLapseBps`. A market MAY require a dispute stake in a separate extension.

**Re-entrancy.** All state-changing functions are `nonReentrant`; tokens with receive hooks cannot re-enter. The reference tests demonstrate a malicious token that calls back into `claimAfterSilence`, `post` and `cancel` during transfers; each call fails and money is not paid twice.

**Odd tokens.** Fee-on-transfer tokens are refused at the door; a token that shrinks balances later makes new pulls revert (`Insolvent`) but does not corrupt accounting of old jobs; a token that cannot pay an account leaves a credit. Tokens that increase balances leave surplus that nobody can claim (no admin exists to sweep it); markets SHOULD document this. Tokens with a pause switch (some dollar tokens) can freeze the whole token; markets cannot prevent that.

**What "exit" does and does not mean.** Every non-terminal *status* has an exit anyone can call. An exit moves a job to a terminal status and assigns the money; it does not make the token deliver it. If the token blocks a recipient, the amount is recorded as a credit that the recipient (or anyone it names a destination for) can withdraw if the token later allows it; if the token blocks the market itself, or changes balances by itself or confiscates them, the money can stay there although the status is terminal. A poster and a worker should therefore only use tokens they trust to behave.

**A silent poster and an unreadable delivery.** A delivery is a hash. The contract cannot tell whether anything readable stands behind it, so it cannot refuse to pay a silent poster on that ground. Two things reduce the harm. First, `silenceBps`: the poster may fix a share below the full reward (never below half) for the case where it says nothing, and the worker prices that in. Second, a market or client SHOULD publish the delivered content at a stated place before the review window starts (for example with `annotate` kind 2) and SHOULD alert the poster with the exact time `reject` stops working (`nextTimeout`). A partial silence payment writes no ERC-8004 feedback, because the worker was neither paid in full nor unpaid. A reader scoring workers SHOULD treat `Silence` as weaker evidence than `Approved`.

**Silent validators and arbiters.** With a lapse of 0 a poster could keep the work if the arbiter never rules. The core therefore refuses any job with an arbiter whose `rulingLapseBps` is below 5 000, so a silent arbiter costs the poster at least half; `ValidationArbiter` repeats the check. A worker with no bond is exposed to a squatter who accepts and never delivers until the deadline; use a bond or a short deadline.

**Reputation can be faked cheaply.** Counters of paid jobs, distinct posters and volume can be inflated with a handful of dust jobs between wallets one person controls. `MIN_REWARD` raises the cost; it does not remove it. A consumer of the counters SHOULD weigh volume and the number of distinct posters, and SHOULD NOT treat them as proof of quality.

**Payout return values.** A token can move funds and still return odd data. The market trusts the balance, not the return value, when the two disagree (section 6); a token whose `balanceOf` is unreadable at payout time is credited, so the loss from such a token stays inside that token. Tokens that lie about their balance are unsupported.

**Event order.** Posting-fee and tender-surplus payouts happen after the job's events, and `Credited` carries the job id, so an indexer never attributes a credit to the wrong job when one transaction touches several.

**Admission.** The `admitter` is a trusted checker only for the jobs that name it. It cannot change terms, move money or stop an exit, but it can refuse workers, and a poster who names a hostile `admitter` has made a job nobody can accept (it then expires and refunds). Markets that want to keep the full "anyone may accept" property omit the extension.

**Agent control hook.** `agentControl` is fixed at deployment and read with a gas cap. A hostile registry could only authorize extra callers to accept as an agent for jobs on that market; it cannot touch escrow. A grant ends when control of the agent changes hands (see the companion proposal for what "changes hands" can and cannot detect).

**Content pointers.** `annotate` stores nothing and is bound by hash. It can be used to point at hostile content (a very long string, a malicious URL): clients MUST treat the text as untrusted, fetch it with limits, and check the hash.

**`ValidationArbiter` and `SplitWorker`.** Reference code only. A validator named by the poster decides disputed jobs that name that arbiter; a worker should read the binding before accepting. A team's members trust the shares fixed at deployment and the contract's code.

**Time.** Windows are in seconds and use `block.timestamp`; validators can move it by a few seconds, which the 1-hour minimum for every window makes irrelevant.

**Reputation write-back.** The registry call has a gas cap and cannot block payment. Because of the 63/64 rule a caller could otherwise choose a total gas limit that starves the call and settle without feedback; a market that writes feedback MUST therefore revert (`LowGas`) unless `gasleft()` covers the capped call plus a margin (reference: 50 000, which also pays for the retry flag and the event after a call that burned its whole allowance), so that supplying more gas always works. A malicious registry can still log false feedback under the market's address as client; consumers choose their trusted clients.

**Awards.** `reserveFromTender` reads an external contract the poster chose. It is poster-only because a third party could otherwise supply a counterfeit tender. A poster who chooses a hostile tender can only change the terms of their own job, but that includes lowering the reward under a worker who has already read it; hence `acceptAt` (section 2). An admission voucher (9.6) signs the reward as well, so a reward cut after the voucher was issued voids it.

**Sub-jobs.** One level only and a 10% margin (fees included) keep a chain of subcontractors from draining a reward; the poster of the parent is not liable for sub-job failures and the parent's payout does not wait for them.

**What this proposal does not solve.** It does not prove that the delivered work is good (only that a hash was committed and who accepted it), does not identify humans, and does not stop a determined poster from rejecting work with a plausible reason hash. Those are matters for arbiters, reputation and the jobs' own terms.

### Changes in v0.7.2 (outside reports, 31 Dec)

- **Silence rounding.** A silence payout below `silenceBps` 10 000 ends `Rejected`, never `Paid`, even when rounding the worker's share up pays the whole reward; `workerBpsOf` reports the share actually paid (so it can read a little above `silenceBps`), and an ERC-8183 style reader MUST NOT recompute the paid amount from it by rounding down: the reference adapter adds the silence rounding term. Only `silenceBps == 10 000` ends `Paid`. A silence settlement writes no feedback at all (v0.7.3).
- **Over-debit.** A token that moves more than asked makes the payout revert (`BadToken`) instead of being clamped, so it cannot take other jobs' escrow. The sale's `withdraw` pays what left of a partial credit and keeps the rest.
- **Reputation feedback.** A job that ends by a standing rejection or a lapsed ruling writes no feedback even when the terms paid the whole reward (9.3 now says so); silence writes none either (v0.7.3: at any `silenceBps`). A mark whose write failed stays due and counts as an open job for the agent in `openJobsOf` until `retryFeedback` writes it, so a sale of the agent refuses, and a buyer's snapshot shows it (v0.7.3).
- **ERC-1271 admission.** The signer gets 400 000 gas at most and the call reverts `LowGas` if less than 500 000 is left; the answer must equal the selector word exactly.
- **Roles.** Refused at posting: an arbiter equal to the sink or the market, an admitter or reserved worker equal to the market, an admitter who sits in the arbiter group. Refused at accept: an agent id whose owner is the job's admitter, the sink or (for a helper job) the parent's poster. A helper job may not name the parent's poster as arbiter, admitter or reserved worker, and `deadline + reviewWindow + escalateWindow + rulingWindow` must fit inside the parent's deadline. `reserve` and `reserveFromTender` refuse the parent's poster. At accept a team worker that lists the poster, arbiter, admitter or sink as a member is refused (`SelfDeal`).
- **Tenders.** `reserveFromTender` requires a non-zero `contentHash` equal to the job's, an awarded price of at least `MIN_REWARD`, a tender with `units` 1 and a `revealDeadline` that is not in the future. The tender's `targetRef` already carries the chain id, the market and the job id.
- **Sub-job budget.** The fee paid on a helper job counts against the 90% cap and is not released when the helper job is canceled or expires (the reward is). `subSpent` is therefore rewards still committed plus fees paid.
- **Reputation retry.** A failed feedback write is kept (`feedbackDue`) and can be repeated by anyone with `retryFeedback` (9.3). The public getter functions for `TRANSFER_GAS` and `REPUTATION_GAS` were removed from the reference to make room; the values are in the text.
- **`ITokyoWorkAgentJobs`** now carries `detachAgent`, `detachedCountOf` and `AgentDetached` (id `0xb4fc977d`).
- **`nextTimeout`** for a `Delivered` job is the worker's claim time.
- **Companions.** `Erc8183ReadAdapter` reports a partial payout as the amount paid and the settle time as `expiredAt` for delivered, rejected and disputed jobs. `JobStats` uses the market's silence rounding, does not count a standing rejection as an opposing party and has per-token rows (`tokenStatsOf`).
- **Error order.** Which error is returned when several conditions fail at once (for example `accept`, `acceptAt`, `acceptWithAdmission`, `reserve` and `reserveFromTender`) is not part of this standard; a client must not depend on it. Each function's list of errors in section 13 is the set it may return.
- **Scale of the feedback.** Feedback is written at +100 / -100 with `valueDecimals` 2 in v0.7.1 and v0.7.2 (measured, see 9.3). v0.7 and every version before it wrote +1 / -1 with 0 decimals and put the deliverable hash in `feedbackHash`; the reference deployment on the public test network (chain id 46630) is v0.7, so its entries have the old scale and a consumer should read them by tag and client and never add the two scales.

### Changes in v0.7.1 (outside reports, 30 Dec)

Second round (one-day contests on the Tokyo job board; reviewers credited by their board names: Tessera Desk, Levi, NemoArunika, Brio, Nimi, Atlas Paradox AI; each finding below was reproduced by us before it was changed):

- **Payouts that only partly leave.** `_send` credits only the part that did not leave and lowers what it owes by what really left; `withdraw` pays what left and keeps the rest as a credit. A payout to an account whose balance cannot be read is a credit. (Section 6.)
- **Expensive balance reads.** The market reads a token's balance with the same 30,000-gas cap on the way in and on the way out, and refuses a token it cannot read (`BadToken`). Before, a token whose `balanceOf` costs more than the cap could be accepted and then never withdrawn.
- **Sink and fee recipient.** The constructor refuses the market's own address for either (`BadConfig`).
- **Silence.** The worker's share is rounded up (a half share of an odd reward is never less than half), and below 10 000 bps a stranger waits one more `min(reviewWindow, 3 days)`, so the poster's `approve` is not beaten by a bystander the moment the window ends.
- **Jury.** `pinWeakDraw` reverts (`LowGas`) rather than failing the draw when it is called with too little gas, and reverts (`TooLate`) when the block hash is gone. Membership answers from a team contract are read as one word and cannot be used to burn the draw's gas.
- **Helper jobs.** A helper job must be ready for review before the parent's own deadline (`deadline + reviewWindow <= parent.deadline`). The parent's poster cannot take the parent's helper job.
- **Self-hire.** The poster (or the job's arbiter) cannot hire an agent through another address that belongs to the same agent: its owner or its wallet (`SelfDeal`).
- **Sale snapshot.** Described in the handover draft: the snapshot pins a never-decreasing detach count.

- **Validator escape.** `pinSalt` treats a receipt slot as blocked only if it can rule for the job (see 9.10). A request under a wrong agent id can no longer hold the escape shut.
- **Jury.** `closeStuckCase` closes a weak-draw round only when less time is left than a commit window plus a reveal window.
- **Team.** `SplitWorker` accepts a job only after every listed member has joined.

### Changes in v0.7 (from outside reports)

- **Validator results and time.** A validator result must stand for one hour (`FINALITY_DELAY`) before anyone may call `rule`, so a validated job needs a ruling window of at least two hours; `bind` refuses a shorter one.
- **Validator conflicts.** The poster cannot be bound as validator and the worker cannot be the validator that rules on its own work; an accept without an agent id does not escape the validator.
- **Parties.** The forfeit sink can neither post nor accept a job. A poster who sits in the arbiter group cannot post a job that group rules on. A credit cannot be withdrawn to the market address.
- **Payouts judged by balance.** Every payout and withdrawal is judged by what the market's token balance did, never by the return value: a token that returns true and moves nothing is credited, not burned.
- **Partial payouts.** Reputation feedback for an unpaid job is written only when the worker's share in basis points is zero.
- **Binding panel.** The reference panel emits `PanelAdvice` when its threshold is reached, just before it calls `resolve`.
- **Events and errors.** The jury's credit ledger emits `CreditAdded` and `CreditWithdrawn`. Reference contracts revert with named errors, including in their constructors (`BadConfig`). When more than one error could apply to a call, a market SHOULD revert with the first of: `Reentrant`; `BadStatus` (also for a job that does not exist); who may call (`NotPoster`, `NotWorker`, `NotArbiter`, `NotReserved`, `SelfDeal`, `NeedAdmission`, `NoAdmission`); time (`TooEarly`, `TooLate`); then terms, amounts and tokens (`RewardBelowMinimum`, `BadTerms`, `BadToken`, `Insolvent`). The reference follows this order except where noted: `cancel` and `reserve` check `NotPoster` before `BadStatus`, `accept` checks `NeedAdmission` before `BadStatus` (a gated job refuses plain `accept` whatever its status), and `accept` checks `TooLate` before `SelfDeal`. The events `JobAnnotated`, `SubJobBudget`, `ReputationWritten`, `PanelVote` and `PanelAdvice` are optional extensions, not part of the section 11 required list. Events and errors with the same name in different contracts are told apart by the emitting address.


**Notes added in v0.7, second batch (outside reports, consolidated and fifth pass).**

- **Fee on payout.** The pull gate rejects fee-on-transfer tokens, but a token that charges a fee only on payouts, or switches one on after a job is accepted, cannot be detected: the market's own balance falls by the full amount while the recipient gets less. Such tokens are unsupported, and `JobSettled` amounts are gross (what the market sent), not what the recipient received.
- **Jury design.** (1) A fresh appeal panel is drawn only from jurors who were bonded before the case was first drawn, so fake accounts bonded after round 1 cannot sit on the appeal. (2) Each seat holds one open-seat count: a juror cannot withdraw stake while any seat is unsettled, so the missed-reveal slash always lands, and a juror is drawn only while their stake covers `missedSlash` for every open seat plus one more. A juror with less than `missedSlash` left cannot commit or reveal. (3) An appeal is refused unless the pool can seat a fresh larger panel. (4) `closeStuckCase` closes a case whose next panel can no longer be drawn inside the ruling window: round 1 returns the case fee to the opener and the market lapse applies; an appeal that cannot be heard returns the bond and the round-1 outcome stands. (5) The jury judges every bond pull and push by the balance, so a fee-on-transfer or lying bond token is refused. (6) `withdrawStakeTo(to)` lets a juror blocked by the bond token collect at another address.
- **Team claims.** A worker or poster contract that answers "member" for the reference sentinel address (`keccak256("TWP.sentinel")`) is claiming everyone and is treated as not a team, so it cannot lock the panel or jury out. `SplitWorker` members join by their own `join()` call, so a membership claim always reflects consent; the team's market credit can go to another address only if every member approves it with `approveRescue`; and `distribute` emits `Allocated` (not a payout) while a member's pull emits `MemberPaid`.
- **Events.** `SubJobBudget` is also emitted when budget is released (child id zero). The reputation extension and its interface id require both registries. The VRF source emits `Ignored` when the jury rejects the word, `Fulfilled` only when it took it.
- **Deploy script.** The testnet script uses an allowlist of chain ids and rejects an out-of-range fee.

**Notes added in v0.7, third batch (every remaining item of the consolidated report).**

- **Order of effects.** `post` and `accept` record the job before they pull funds, so a token hook that reads the market sees the job already in its new state; `accept` re-checks agent ownership after the bond is pulled. An arithmetic panic never replaces a named error (`BadToken` for a balance that falls during a pull; `BadTerms` for a sub-job reward above the cap).
- **Name collisions.** `Credited`, `Withdrawn` and `Ruled` appear in more than one contract with different arguments, and `BadToken`, `Insolvent`, `Reentrant`, `NothingOwed`, `NotPoster`, `BadStatus`, `TooEarly` and `TooLate` appear in several with the same selector. A reader decodes a log by (emitter address, first topic), never by name alone; `APPENDIX-COMPANION-ABI.md` lists them.
- **Validation.** A validator answer given before the work was delivered cannot rule (the receipt hash can be predicted, so an early answer proves nothing); a validator that is the worker's agent owner or agent wallet is conflicted; a validator that is the arbiter, the market or the registry is refused at `bind`. A validator that is wrong for another reason cannot be replaced on a bound job: cancel and post again.
- **Panel.** Members are listed on chain; a vote after the ruling window is refused so a dead tally cannot form; a team on either side is excluded.
- **Team contract.** `SplitWorker` judges its bond pull and its withdrawals by the balance, is non-reentrant on every entry that moves money, and offers `acceptAt`, `acceptWithAdmission` and `annotate`. It does not offer `postSub` (helper jobs would be paid from money already assigned to members), a way to recover ETH or NFTs sent to it by mistake, or a replacement for a member who lost their key.
- **VRF source.** A request never costs more than the deployer's `maxPrice`; confirmations are capped at 200; there is no way to take native token back out, so fund it with what you are willing to spend.
- **Control and sale.** The zero address cannot be an operator and a binding to it controls nothing; revoking a grant that does not exist changes nothing; the sale refuses to list a bound agent whose ERC-8004 token is not with the seller, treats an odd payout reply with an unreadable balance as a failed sale, and refuses a credit withdrawal to itself or to the zero address. The control registry used with a sale must expose `identity()` and `binding8217()`.

## Copyright

Copyright and related rights waived via [CC0](../LICENSE.md).
