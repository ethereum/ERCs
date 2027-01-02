# Gap register (v0.7.3): what was found, how it is closed, what guards it

Purpose: one place to see that a reported problem is a known one. A new report is either (a) a new CLASS of problem, (b) a failing test against a closed gap here, or (c) one of the open limits below, which are argued and cannot be closed on chain. Anything else is wording.

## Classes, and the mechanical guard for each

| Class | What goes wrong | Guard that stops it coming back |
|---|---|---|
| Money: rounding, over-debit, double-pay | silence share, partial credit, tokens that move more than asked | `DeepInvariant` (conservation, balance = owed, owed = escrow + credits, fee recipient gets exactly the fees, every settlement matches its event); `V072`/`V073` rounding tests at 1001/5000, 3000/5001, 12345/5000 |
| Liveness: a job that can never finish | hostile token, registry that refuses, low gas | `DeepInvariant` "every job finishes with permissionless calls" from any reachable state |
| Role separation | one party on two sides of a job | role tests for poster, worker, arbiter, admitter, sink, parent poster, and the groups of each (`V072`, `V073`); a group is only as honest as its `isMember` |
| Reputation marks | a mark written, lost or parked wrongly | `DeepInvariant` "agent open counters match live jobs plus parked marks"; silence writes no mark; parked marks count as open so `AgentSale` refuses the sale |
| Handover: who controls an agent | stale operators, record games, sale snapshot drift | `AgentHandover`, `HandoverInvariant`, `SnapshotVectors`, `V072BindingTest`, `V073BindingTest`; sale rechecks epoch, operator changes, binding hash and detach counts after the last callback |
| Client signs something it did not show | unlimited approvals, wrong job state, hidden terms | `client/test/client.test.ts` (described text binds every value-moving field; `acceptAt` always binds the reward; `approveToken` refuses 2^128 and above; `approveForAccept` refuses a job that is not Open) |
| Docs say something the code does not | every round found some | `python3 scripts/check-docs.py` (every code name in the drafts must exist in the source); revert order and rule text reviewed against the tests that pin them |
| Contract too large to deploy | EIP-170 | `Ids.t.sol` size guard (24,576 byte limit; v0.7.3 is 24,506) |
| Tests too weak to notice a break | a check deleted and nothing fails | mutation runs: `MUTATION-V05/V07/V072.md`, and `MUTATION-V073.md` for every v0.7.3 change |

## Findings, round by round

| # | Finding (who) | Closed in | How | Test |
|---|---|---|---|---|
| R1 | validator salt squat, ERC-8004 feedback gas, pending-validation reads, binding immutability | 0.5, 0.7.1 | fixed or checked against the real registry on a Base fork | `ForkErc8004` (fork), `V071` |
| R2 | 15 findings of the outside review (silence rounding, over-debit, sale rechecks, scale and retry, ERC-1271, role separation, tender reserve, adapter, interface id, nextTimeout, client, stats, handover, docs) | 0.7.2 | see `CHANGES-V0.7.2.md` items 1-15 | `V072` (42 tests) |
| R3-1 | silence at full pay wrote a "paid" mark (Strider) | 0.7.3 #1 | silence writes no mark | `test_silence_writes_no_mark_even_at_full_pay` |
| R3-2 | adapter `budget` one unit short for silence (Tessera Desk) | 0.7.3 #2 | adapter uses the market's round-up | three rounding tests |
| R3-3 | team listing the parent's poster could take the helper job | 0.7.3 #3 | five-role team check | `test_team_listing_the_parent_poster_...` |
| R3-4 | the token owner could switch a controller off by writing the record | 0.7.3 #4 | the binding singleton decides first; the record is read only when it says "unknown" | `V073BindingTest` |
| R3-5 | `agentWallet` pinned as metadata made every purchase stale | 0.7.3 #5 | refused with `BadListing` | `test_listing_the_reserved_agentWallet_key_is_refused` |
| R3-6 | client `approveToken` cap came from the caller; `approveForAccept` on a non-Open job | 0.7.3 #6 | 2^128 ceiling; refuses non-Open | client tests |
| R4-N1 | parked feedback passed to a buyer after a sale (Nemo) | 0.7.3 #7 | a parked mark counts as an open job | parked-feedback tests, `DeepInvariant` |
| R4-N2 | poster, admitter and sink groups not asked (Nemo) | 0.7.3 #8 | `_roleGroup` at accept, reserve and the conflict check | role-group tests |
| R4-N3 | erased `agent-binding` record (Nemo) | 0.7.3 #10 | three layers, see "Open limits" | latch tests, `bindingRecordHistory` test |
| R4-A | adapter `budget` one unit short for a silence share (30974, read 2 Jan): reward 1,000,001 at 5000 bps paid 500,001, adapter said 500,000 | 0.7.3 #2 | same fix as R3-2 | `test_adapter_budget_is_the_amount_paid_for_silence_*` |
| R4-B1 | the admitter's, poster's and sink's groups screen, hire or collect for their own member (Nemo, 30977, read 2 Jan; four traces run) | 0.7.3 #8 | `_roleGroup` at accept, reserve and the conflict check | `test_a_poster_group_...`, `test_a_sink_group_...`, `test_a_reservation_...`, `test_an_admitter_group_cannot_screen_its_own_member_in` |
| R4-B2 | erasing `agent-binding` regains control of an agent bound elsewhere (Nemo, 30977) | 0.7.3 #10 | see "Open limits" 1 | latch tests |
| R4-C1 | a seller's parked "unpaid" mark lands on the buyer after a sale (Tessera Desk, 30985; also on a fork with the real registries) | 0.7.3 #7 | parked marks count as open, so the sale refuses | parked-feedback tests, `DeepInvariant` |
| R4-C2 | one byte written to `agent-binding` by the ERC-8004 token owner switches off the controller (Tessera Desk) | 0.7.3 #4 | the singleton decides first | `test_the_token_owner_cannot_switch_off_...` |
| R4-C3 | the same write lets the token owner detach the controller's live job (Tessera Desk) | 0.7.3 #4 | same fix; the detach trace is now a test | `V073DetachTest` |
| R4-W | draft wording: `bindingHash`, 9.1-9.3, revert order (Nemo, Tessera Desk) | 0.7.3 #9 | drafts rewritten to the code | `check-docs.py` |
| R4-Y | `withdraw` without sync; low-gas floors; zero-address probe (Yuta) | reviewed | not defects, see below | documented |

## Open limits (argued; each has a cover)

1. **Erased `agent-binding` record.** (Severity: low. Only for an agent bound through a non-canonical binding contract, which the standard does not define and nobody uses; it gives control inside the handover contract only, no funds. In scope terms: best-effort.) An erased record and one that never existed are the same state on chain. Cover: the ERC-8004 registry should reserve the key (`NOTE-TO-ERC-8004-8217-AUTHORS.md`, posted as post #41 on the ERC-8217 forum thread); `AgentControl.observe` latches a record seen naming another contract; the client's `bindingRecordHistory` reads the event history. Still open: a bind and erase before anyone calls `observe`, for an agent bound through a contract other than the chain's singleton.
2. **A to B to A transfer of the control token with nobody calling anything.** Plain ERC-721 has no hook. Cover: the sale path always syncs; anyone relying on operator death runs a keeper that calls `sync`, and applications check `isStale`.
3. **One party behind two addresses.** A group or team is as honest as its `isMember`; the market cannot see that two addresses are one person. Membership is checked when the job is accepted or reserved: a group that adds a member later is the same party behind two addresses, and a sub-job whose admitter group holds the parent's poster or worker is not refused at `postSub` (Nemo, 30977). Both follow from the group being the party's own contract. Cover: bonds and `MIN_REWARD`; stated in the draft.
4. **Low-gas floors** (about 500,000 gas for an ERC-1271 admission, about 355,000 for a feedback write in a settlement). By design: the caller controls its own gas, nothing is held hostage, and the call can be retried.
5. **Zero-address team probe.** A team that says yes only for the zero address and not for the `SENTINEL` probe is refused; no sensible team does that. Dropped for contract size; documented.
6. **Jury arbiter** (randomness is not proven on chain, sybils limited by bond, bribery, time budget): see `REVIEW-NOTES.md`; a separate contract, not part of the core standard.
7. **Token behaviour.** A token that blocks the market can leave money stuck while the status is terminal; `BadToken` refuses one that moves more than asked.
8. **A parked reputation mark with a registry that refuses for good** (found 2 Jan 2027 by a free review of the v0.7.2 to v0.7.3 diff; severity low). A feedback write the registry refused is parked and counts as an open job for that agent (`_agentOpen`), so `AgentSale` will not sell it until `retryFeedback` succeeds. If the registry never accepts, that agent cannot be sold through the sale contract. No money is affected; jobs still settle. Failing test: `test_F1_parked_mark_has_an_exit_even_if_registry_never_recovers` (`found-2jan/Sweep.t.sol.keep`). Cover: none yet; candidate fix in the next version (an expiry on a parked mark), limited by the 70 spare bytes of `TokyoWork`.
9. **Transient `agent-binding` record latched by `observe`** (found 2 Jan 2027; severity low; hurts only the agent's own owner). If the owner writes a clean 20-byte address to the record, anyone calls `observe`, and the owner then erases the record, `controllerOf` stays zero and the latch has no exit: the agent cannot be listed, sold through the sale contract or given operators through `AgentControl`. `TokyoWork` still recognises the token owner. Failing test: `test_F2_transient_record_cannot_brick_agent_for_good`. Cover: none yet; candidate fix in `AgentControl` (an owner-callable reset), which has room.

## Rule for the next round

Report a bug as a failing test or a chain trace against the current tag. Wording findings are checked with `scripts/check-docs.py` first. A report on something listed under "Open limits" is not a new finding unless it shows the cover failing.
