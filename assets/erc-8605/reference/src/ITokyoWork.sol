// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

/// @title ITokyoWork: core interface of the proposed "Tokyo Work Protocol" (working title, number-free).
/// @notice DRAFT, 24 Dec 2026. Local and unpublished. A market that implements this lets any agent or human post a job with escrowed pay, accept it with a bond,
///         deliver a hash, and be paid or refunded, with every wait ending in a permissionless call so that no job can be stuck.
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
        uint32  reviewWindow;     // seconds the poster has to approve or reject after delivery; silence pays the worker
        uint32  escalateWindow;   // seconds the worker has to dispute a rejection
        uint32  rulingWindow;     // seconds the arbiter has to rule on a dispute
        uint16  rejectBps;        // share of the reward the worker gets when a rejection stands (0..10000); the bond always returns
        uint16  rulingLapseBps;   // share of the reward the worker gets when the arbiter stays silent (0..10000)
        uint16  forfeitToPosterBps; // on abandonment: share of the bond that goes to the poster, the rest to the market's sink
    uint16  silenceBps;       // share of the reward the worker gets when the poster says nothing for the whole review window (MIN_SILENCE_BPS..10000); the rest goes back to the poster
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
    error NotSettled();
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
    /// @notice Share of the reward, in basis points, the worker was paid when the job ended by approval, silence, a standing rejection or a ruling (10000 = paid in full, 0 = nothing). Zero for a job that has not been settled that way (open, cancelled, expired).
    function workerBpsOf(bytes32 id) external view returns (uint16);
    /// @notice How the job ended: `Approved` (the poster approved), `Silence` (the poster said nothing and the worker claimed after the review window), `RejectionStood`, `RulingWorker`, `RulingSplit`, `RulingLapse`, `Expired` or `Cancelled`. Reverts `NotSettled` for a job that has not ended. A reader that scores workers SHOULD treat `Silence` as weaker evidence of good work than `Approved`, because no one judged the delivery.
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
    function openJobsOf(uint256 agentId) external view returns (uint256);
    event AgentDetached(bytes32 indexed id, uint256 indexed agentId, address indexed by);
    /// @notice Stop an unfinished job from counting in `openJobsOf` when its worker may no longer act for the agent (a revoked operator). Only someone who may act for the agent now can call it. The job keeps its agent id and still writes feedback. Raises `detachedCountOf`.
    function detachAgent(bytes32 id) external;
    /// @notice Monotonic count of `detachAgent` calls ever made for the agent; a sale snapshot pins it.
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
    /// @notice The EIP-712 digest the admitter signs (`keccak256("\x19\x01", domainSeparator, structHash)`). Domain: `EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)` with name "TokyoWork", version "1", the chain id and this market. Struct: `Accept(bytes32 id,address worker,uint256 agentId,uint64 deadline,uint256 reward,bytes32 termsHash)` where `reward` is the job's current reward and `termsHash` is `keccak256(abi.encode(terms))`, so a voucher goes stale if any term changes. An ERC-1271 admitter receives this digest.
    function admissionDigest(bytes32 id, address worker, uint256 agentId, uint64 voucherDeadline) external view returns (bytes32);
}
