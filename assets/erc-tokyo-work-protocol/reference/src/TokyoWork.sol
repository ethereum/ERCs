// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {ITokyoWork, ITokyoWorkAwards, ITokyoWorkSubJobs, ITokyoWorkReputation, ITokyoWorkAdmission, ITokyoWorkAgentJobs, ITokyoWorkBatch} from "./ITokyoWork.sol";

interface IERC165 { function supportsInterface(bytes4) external view returns (bool); }

/// @dev The parts of ERC-8469 (draft, read 24 Dec 2026) that the awards extension reads. Verify against the final text before release.
interface ISealedBidTender {
    enum Phase { None, Commit, Reveal, Awarded, Void }
    struct TenderTerms {
        bytes32 targetRef; address mechanism; uint256 reserve; uint256 units; uint64 commitDeadline; uint64 revealDeadline;
        uint256 bond; address bondAsset; address slashRecipient; uint256 maxBidders; bytes4 integrationProfile; bytes32 contentHash;
    }
    struct Award { address winner; uint256 price; }
    function requesterOf(bytes32 tenderId) external view returns (address);
    function phaseOf(bytes32 tenderId) external view returns (Phase);
    function termsOf(bytes32 tenderId) external view returns (TenderTerms memory);
    function awardOf(bytes32 tenderId) external view returns (Award[] memory);
}

interface IERC1271 { function isValidSignature(bytes32 hash, bytes calldata sig) external view returns (bytes4); }

/// @dev The part of an Agent Handover registry (IAgentControl) that TokyoWork reads.
interface IAgentControlLite { function controllerOf(uint256 agentId) external view returns (address); function isOperator(uint256 agentId, address operator, bytes32 scope) external view returns (bool); }

interface IERC8004Identity { function ownerOf(uint256 agentId) external view returns (address); function getAgentWallet(uint256 agentId) external view returns (address); }

/// @title TokyoWork: reference implementation of the proposed Tokyo Work Protocol (working title). DRAFT, local, unaudited, independent of any production contract.
/// @notice No owner, no admin, no upgrade, no pause, no allowlist. The only constructor choices (fee, fee recipient, forfeit sink, ERC-8004 registries) are immutable.
///         Escrow can leave only through the lifecycle functions below; every wait ends in a permissionless call.
contract TokyoWork is ITokyoWork, ITokyoWorkAwards, ITokyoWorkSubJobs, ITokyoWorkReputation, ITokyoWorkAdmission, ITokyoWorkAgentJobs, ITokyoWorkBatch, IERC165 {
    // ---- fixed bounds ----
    uint64  public constant MIN_DURATION = 1 hours;
    uint64  public constant MAX_DURATION = 90 days;
    uint32  public constant MIN_WINDOW = 1 hours;
    uint32  public constant MAX_WINDOW = 30 days;
    uint16  public constant MAX_FEE_BPS = 1000;
    uint16  public constant MIN_MARGIN_BPS = 1000;      // a worker who hires out part of a job keeps at least this share of the reward
    uint256 private constant TRANSFER_GAS = 200_000;     // gas given to a payout transfer; a token that needs more is credited instead
    bytes32 public constant ACCEPT_SCOPE = keccak256("twp.accept");   // operator scope that lets an agent's operator accept jobs as that agent
    address private constant SENTINEL = address(uint160(uint256(keccak256("TWP.sentinel"))));   // a team that says yes to this address says yes to everyone: it is not a team (as in the panel and the jury)
    uint256 private constant SIG_GAS = 400_000;          // gas given to an ERC-1271 admission check
    uint256 private constant REPUTATION_GAS = 300_000;   // gas given to the ERC-8004 write; failure never blocks settlement

    uint16  public immutable feeBps;
    address public immutable feeRecipient;
    address public immutable sink;                       // gets the non-poster share of a forfeited bond
    address public immutable override reputationRegistry;
    address public immutable override identityRegistry;
    address public immutable override agentControl;      // optional Agent Handover registry, or address(0)

    mapping(bytes32 => Job) private _jobs;
    mapping(bytes32 => uint24) private _settle;   // low 16 bits: worker share in bps; bits 16 and up: outcome + 1 (zero = not settled). One slot, written once at settlement.
    uint16 public constant MIN_SILENCE_BPS = 5000;       // a silent poster pays the worker at least half: silence is never a free rejection (a rejection carries a reason and a cost)
    uint16 public constant MIN_LAPSE_BPS = 5000;         // with an arbiter, the worker gets at least half if the arbiter never rules
    uint256 public constant MIN_REWARD = 1000;           // base units; a floor against dust jobs, not a measure of value (token decimals differ)
    bytes32[] private _ids;
    mapping(address => uint256) private _nonce;
    mapping(address => uint256) private _owed;
    mapping(address => mapping(address => uint256)) private _credit;
    mapping(bytes32 => uint256) private _subSpent;
    mapping(uint256 => uint256) private _agentOpen;   // agentId => jobs accepted and not yet settled
    mapping(uint256 => uint256) private _detachCount;  // detach calls ever made for an agent: a sale snapshot pins it, so a detach after the buyer looked changes the snapshot
    mapping(bytes32 => bool) private _detached;       // jobs set aside from the open count by `detachAgent`
    mapping(bytes32 => uint8) public feedbackDue;     // 1 = a 'paid' mark, 2 = an 'unpaid' mark whose write failed at settlement and can still be made by `retryFeedback`
    uint256 private _lock = 1;

    constructor(uint16 feeBps_, address feeRecipient_, address sink_, address reputation_, address identity_, address agentControl_) {
        if (feeBps_ > MAX_FEE_BPS || sink_ == address(0) || (feeBps_ != 0 && feeRecipient_ == address(0)) || sink_ == address(this) || feeRecipient_ == address(this)) revert BadConfig();   // money sent to the market itself could never be taken out
        feeBps = feeBps_; feeRecipient = feeRecipient_; sink = sink_; reputationRegistry = reputation_; identityRegistry = identity_; agentControl = agentControl_;
    }

    modifier nonReentrant() { if (_lock != 1) revert Reentrant(); _lock = 2; _; _lock = 1; }

    // ------------------------------------------------------------------ posting
    function post(Terms calldata t) external nonReentrant returns (bytes32 id) {
        if (t.parent != bytes32(0)) revert BadTerms(); // only postSub may set a parent
        return _post(msg.sender, t);
    }

    function _post(address poster, Terms memory t) internal returns (bytes32 id) {
        if (t.token.code.length == 0 || t.reward < MIN_REWARD || t.reward > type(uint128).max || t.bond > t.reward) revert BadTerms();
        if (t.deadline < block.timestamp + MIN_DURATION || t.deadline > block.timestamp + MAX_DURATION) revert BadTerms();
        if (!_win(t.reviewWindow) || !_win(t.escalateWindow) || !_win(t.rulingWindow)) revert BadTerms();
        if (t.rejectBps > 10_000 || t.rulingLapseBps > 10_000 || t.forfeitToPosterBps > 10_000) revert BadTerms();
        if (t.silenceBps < MIN_SILENCE_BPS || t.silenceBps > 10_000) revert BadTerms();
        if (t.arbiter == poster || t.reservedFor == poster || t.admitter == poster) revert BadTerms();
        if (t.arbiter == sink || t.arbiter == address(this) || t.admitter == address(this) || t.reservedFor == address(this) || poster == sink || _isGroupMember(t.arbiter, poster)) revert BadTerms();   // the sink must not post (it would capture a bond meant for it), and the poster must not sit on the group that rules on its own job
        if (t.arbiter != address(0) && t.rulingLapseBps < MIN_LAPSE_BPS) revert BadTerms();   // a silent arbiter must never let the poster keep the work for free
        if (t.arbiter != address(0) && t.reservedFor == t.arbiter) revert BadTerms();
        if (t.admitter != address(0) && (t.admitter == t.arbiter || t.admitter == sink || t.admitter == t.reservedFor || _isGroupMember(t.arbiter, t.admitter))) revert BadTerms();   // a screener must not also rule, profit from forfeits or be the one worker it screens
        if (t.reservedFor != address(0) && (t.reservedFor == sink || _isGroupMember(t.arbiter, t.reservedFor))) revert BadTerms();   // a reservation nobody may take is refused up front
        if (t.reservedFor != address(0) && (t.reservedUntil <= block.timestamp || t.reservedUntil > t.deadline)) revert BadTerms();
        id = keccak256(abi.encode(block.chainid, address(this), poster, _nonce[poster]++));
        uint256 fee = (t.reward * feeBps) / 10_000;
        Job storage j = _jobs[id];   // effects first: a token hook that reads the market during the pull below already sees the job
        j.poster = poster; j.status = Status.Open; j.createdAt = uint64(block.timestamp); j.stateAt = uint64(block.timestamp); j.terms = t;
        _ids.push(id);
        _pull(t.token, poster, t.reward + fee);
        emit JobPosted(id, poster, t.token, t.reward, t.bond, t.deadline, t.contentHash, t.parent);
        emit JobTerms(id, t.arbiter, t.admitter, t.reservedFor, t.reservedUntil, t.reviewWindow, t.escalateWindow, t.rulingWindow, t.rejectBps, t.rulingLapseBps, t.forfeitToPosterBps, t.silenceBps);
        if (fee > 0) _send(id, t.token, feeRecipient, fee);   // after the records, so a Credited event always follows the job it belongs to
    }

    function nextId(address poster) external view returns (bytes32) { return keccak256(abi.encode(block.chainid, address(this), poster, _nonce[poster])); }

    // ------------------------------------------------------------------ extension: batch and permit funding
    function postMany(Terms[] calldata ts) external nonReentrant returns (bytes32[] memory ids) {
        ids = new bytes32[](ts.length);
        for (uint256 i; i < ts.length; i++) {
            if (ts[i].parent != bytes32(0)) revert BadTerms();
            ids[i] = _post(msg.sender, ts[i]);
        }
    }

    function postWithPermit(Terms calldata t, uint256 deadline, uint8 v, bytes32 r, bytes32 s_) external nonReentrant returns (bytes32 id) {
        if (t.parent != bytes32(0) || t.reward > type(uint128).max) revert BadTerms();
        // ERC-2612 permit; a failure is ignored (someone may have front-run it with the same signature), the pull below fails if the allowance is short
        t.token.call(abi.encodeWithSelector(0xd505accf, msg.sender, address(this), t.reward + (t.reward * feeBps) / 10_000, deadline, v, r, s_));
        return _post(msg.sender, t);
    }

    /// @dev Emit-only pointer to the content behind a commitment. Stores nothing; only the party that authored that commitment may point at it.
    function annotate(bytes32 id, uint8 kind, string calldata uri) external {
        Job storage j = _jobs[id];
        if (j.status == Status.None) revert BadStatus();
        address a = (kind == 1 || kind == 3) ? j.poster : kind == 2 ? j.worker : kind == 4 ? j.terms.arbiter : address(0);
        if (a == address(0) || msg.sender != a) revert BadKind();
        if ((kind == 2 && j.deliverable == 0) || (kind == 3 && j.rejectReason == 0) || (kind == 4 && !_wasDisputed(j.status, id))) revert BadStatus();   // point only at a commitment that exists
        emit JobAnnotated(id, msg.sender, kind, uri);
    }

    /// @dev A ruling pointer may only be attached to a job that really went to dispute: it is `Disputed` now, or it ended by a ruling (the worker's ruling, a split, or a lapsed ruling). A job that was cancelled, approved, paid by silence, expired or settled on a rejection nobody disputed never had one.
    function _wasDisputed(Status st, bytes32 id) private view returns (bool) {
        if (st == Status.Disputed) return true;
        uint24 v = _settle[id] >> 16;
        if (v == 0) return false;
        Outcome o = Outcome(v - 1);
        return o == Outcome.RulingWorker || o == Outcome.RulingSplit || o == Outcome.RulingLapse;
    }

    function _win(uint32 w) private pure returns (bool) { return w >= MIN_WINDOW && w <= MAX_WINDOW; }

    function cancel(bytes32 id) external nonReentrant {
        Job storage j = _jobs[id];
        if (msg.sender != j.poster) revert NotPoster();
        if (j.status != Status.Open) revert BadStatus();
        _releaseSub(j, j.terms.reward);                       // a helper job that ends unfilled gives its share of the budget back
        _finish(id, j, Status.Cancelled, Outcome.Cancelled, 0, j.terms.reward, 0);
    }

    // ------------------------------------------------------------------ working
    function accept(bytes32 id, uint256 agentId) external nonReentrant {
        if (_jobs[id].terms.admitter != address(0)) revert NeedAdmission();
        _accept(id, agentId);
    }

    function acceptAt(bytes32 id, uint256 agentId, uint256 minReward) external nonReentrant {
        if (_jobs[id].status != Status.Open) revert BadStatus();   // a job that is not open is BadStatus before anything about its reward (`accept` checks NeedAdmission first; the draft lists the real order)
        if (_jobs[id].terms.admitter != address(0)) revert NeedAdmission();
        if (_jobs[id].terms.reward < minReward) revert RewardBelowMinimum();
        _accept(id, agentId);
    }

    function acceptWithAdmission(bytes32 id, uint256 agentId, uint64 voucherDeadline, bytes calldata signature) external nonReentrant {
        address admitter = _jobs[id].terms.admitter;
        if (admitter == address(0)) revert NoAdmission();
        if (block.timestamp > voucherDeadline) revert AdmissionExpired();
        if (msg.sender == admitter) revert SelfDeal();   // the screener must not be one of the screened
        if (!_validSignature(admitter, admissionDigest(id, msg.sender, agentId, voucherDeadline), signature)) revert BadAdmission();
        _accept(id, agentId);
    }

    bytes32 private constant _DOMAIN_TYPEHASH = keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 private constant _ACCEPT_TYPEHASH = keccak256("Accept(bytes32 id,address worker,uint256 agentId,uint64 deadline,uint256 reward,bytes32 termsHash)");

    /// @dev EIP-712 typed data, so a wallet can show the admitter what it signs. Domain: name "TokyoWork", version "1", this chain, this market.
    function admissionDigest(bytes32 id, address worker, uint256 agentId, uint64 voucherDeadline) public view returns (bytes32) {
        bytes32 domain = keccak256(abi.encode(_DOMAIN_TYPEHASH, keccak256("TokyoWork"), keccak256("1"), block.chainid, address(this)));
        Terms memory t = _jobs[id].terms;   // the whole terms are signed, so a voucher cannot be spent on a job that differs from the one screened
        bytes32 voucher = keccak256(abi.encode(_ACCEPT_TYPEHASH, id, worker, agentId, voucherDeadline, t.reward, keccak256(abi.encode(t))));
        return keccak256(abi.encodePacked("\x19\x01", domain, voucher));
    }

    /// @dev EOA signature (low-s only, so a signature cannot be re-encoded) or ERC-1271 contract. Returns false on any failure; reverts only `LowGas` when too little gas is left to give a contract signer its fair share.
    function _validSignature(address signer, bytes32 digest, bytes calldata sig) internal view returns (bool) {
        bytes memory code = signer.code;
        if (code.length == 0) return _ecdsaOk(signer, digest, sig);
        // an EIP-7702 delegated account (code is 0xef0100 plus an address) may still sign with its own key; otherwise it is asked as an ERC-1271 contract
        if (code.length == 23 && code[0] == 0xef && code[1] == 0x01 && code[2] == 0x00 && _ecdsaOk(signer, digest, sig)) return true;
        // the signer gets a capped amount (enough for a P-256 or multisig check) so a gas-burning signer cannot starve the rest of `accept`; only 32 bytes of the answer are copied, so a returned-data bomb costs nothing
        bytes memory cd = abi.encodeWithSelector(0x1626ba7e, digest, sig);
        bool ok; bytes32 w;
        if (gasleft() < SIG_GAS + 100_000) revert LowGas();   // the signer gets a fixed cap and the rest of the call keeps enough gas
        uint256 g = SIG_GAS;
        assembly { ok := staticcall(g, signer, add(cd, 32), mload(cd), 0, 32) if lt(returndatasize(), 32) { ok := 0 } w := mload(0) }
        return ok && w == bytes32(bytes4(0x1626ba7e));   // the whole word: the selector, left-aligned, and zeros
    }

    function _ecdsaOk(address signer, bytes32 digest, bytes calldata sig) private pure returns (bool) {
        if (sig.length != 65) return false;
        bytes32 r = bytes32(sig[0:32]); bytes32 s = bytes32(sig[32:64]); uint8 v = uint8(sig[64]);
        if (uint256(s) > 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0) return false;   // low-s only
        if (v != 27 && v != 28) return false;
        address rec = ecrecover(digest, v, r, s);
        return rec != address(0) && rec == signer;
    }

    /// @dev Optional convention: an arbiter that is a group (like PanelArbiter) exposes `isMember(address)`. A member may not take a job the group would rule on. Gas-capped, never reverts.
    function _isGroupMember(address arbiter, address who) internal view returns (bool yes) {
        assembly ("memory-safe") {   // no code, a failed call, a short or a long answer: all "not a member" (a call to an address without code succeeds with no data)
            let p := mload(0x40)
            mstore(p, 0xa230c52400000000000000000000000000000000000000000000000000000000)
            mstore(add(p, 4), who)
            let ok := staticcall(30000, arbiter, p, 36, 0, 32)   // a separate statement: Yul evaluates arguments right to left
            yes := and(ok, and(eq(returndatasize(), 32), eq(mload(0), 1)))
        }
    }

    /// @dev True when `w` is a member of the group that is the job's poster, admitter or the sink.
    function _roleGroup(Job storage j, address w) private view returns (bool) {
        return _isGroupMember(j.poster, w) || _isGroupMember(j.terms.admitter, w) || _isGroupMember(sink, w);
    }

    function _accept(bytes32 id, uint256 agentId) internal {
        Job storage j = _jobs[id];
        if (j.status != Status.Open) revert BadStatus();
        Terms storage t = j.terms;
        if (block.timestamp >= t.deadline) revert TooLate();
        if (msg.sender == j.poster || msg.sender == sink) revert SelfDeal();   // the sink takes forfeited bonds, so it must not be the one who forfeits
        if (t.arbiter != address(0) && (msg.sender == t.arbiter || _isGroupMember(t.arbiter, msg.sender))) revert SelfDeal();
        if (_roleGroup(j, msg.sender)) revert SelfDeal();   // a group that is the poster, the admitter or the sink may not hire, screen or collect a forfeit for its own member (as for the arbiter's group)
        if (t.parent != bytes32(0) && msg.sender == _jobs[t.parent].poster) revert SelfDeal();   // the parent's poster must not be the helper that holds the parent's worker hostage
        if (msg.sender.code.length != 0 && (_isGroupMember(msg.sender, j.poster) || _isGroupMember(msg.sender, t.arbiter) || _isGroupMember(msg.sender, t.admitter) || _isGroupMember(msg.sender, sink) || _isGroupMember(msg.sender, _jobs[t.parent].poster)) && !_isGroupMember(msg.sender, SENTINEL)) revert SelfDeal();   // a team worker that lists the job's poster, arbiter, admitter, sink or the parent's poster as a member (`SENTINEL` answers yes to everyone: such a contract says nothing)
        if (agentId != 0 && (_ownsAgent(agentId, j.poster) || _ownsNz(agentId, t.arbiter) || _ownsNz(agentId, t.admitter) || _ownsNz(agentId, sink) || _ownsNz(agentId, _jobs[t.parent].poster))) revert SelfDeal();   // one agent must not hire itself or judge itself through another of its authorized addresses
        if (t.reservedFor != address(0) && block.timestamp < t.reservedUntil && msg.sender != t.reservedFor) revert NotReserved();
        if (agentId != 0 && !_ownsAgent(agentId, msg.sender)) revert BadAgent();
        if (agentId != 0) _agentOpen[agentId] += 1;
        j.worker = msg.sender; j.agentId = agentId; j.status = Status.Active; j.stateAt = uint64(block.timestamp);   // effects first, then the bond pull
        if (t.bond > 0) {
            _pull(t.token, msg.sender, t.bond);
            if (agentId != 0 && !_ownsAgent(agentId, msg.sender)) revert BadAgent();   // a hook token could have moved the agent during the pull
        }
        emit JobAccepted(id, msg.sender, t.bond, agentId);
    }

    /// @notice Stop an unfinished job from counting as open work of an agent, when its worker may no longer act for that agent (for example a revoked operator), so that it
    ///         cannot block a sale. Only someone who may act for the agent now can call it. The job KEEPS the agent id: it still writes to the agent's reputation when it settles,
    ///         and every check tied to the agent still applies. Money, parties and exits are unchanged. A buyer finds such jobs by the `AgentDetached` event.
    function detachAgent(bytes32 id) external override nonReentrant {
        Job storage j = _jobs[id];
        uint256 agentId = j.agentId;
        if (_detached[id] || (j.status != Status.Active && j.status != Status.Delivered && j.status != Status.RejectPending && j.status != Status.Disputed)) revert BadStatus();
        if (agentId == 0 || !_ownsAgent(agentId, msg.sender) || _ownsAgent(agentId, j.worker)) revert BadAgent();
        _detached[id] = true; _detachCount[agentId] += 1;
        _agentOpen[agentId] -= 1;
        emit AgentDetached(id, agentId, msg.sender);
    }

    function deliver(bytes32 id, bytes32 deliverable) external nonReentrant {
        Job storage j = _jobs[id];
        if (j.status != Status.Active) revert BadStatus();
        if (msg.sender != j.worker) revert NotWorker();
        if (block.timestamp > j.terms.deadline) revert TooLate();
        if (deliverable == bytes32(0)) revert ZeroDeliverable();
        j.deliverable = deliverable; j.deliveredAt = uint64(block.timestamp); j.stateAt = uint64(block.timestamp); j.status = Status.Delivered;
        emit JobDelivered(id, msg.sender, deliverable);
    }

    function approve(bytes32 id) external nonReentrant {
        Job storage j = _jobs[id];
        if (j.status != Status.Delivered) revert BadStatus();
        if (msg.sender != j.poster) revert NotPoster();
        _payWorker(id, j, Outcome.Approved, 10_000);
    }

    function claimAfterSilence(bytes32 id) external nonReentrant {
        Job storage j = _jobs[id];
        if (j.status != Status.Delivered) revert BadStatus();
        if (block.timestamp < _silenceAt(j, msg.sender)) revert TooEarly();
        _payWorker(id, j, Outcome.Silence, j.terms.silenceBps);
    }

    /// @dev When a silent poster pays less than all (silenceBps < 10000) the worker alone may claim for one more review window (at most 3 days), so a stranger cannot cut a payment the poster is about to approve. Then anyone may.
    function _silenceAt(Job storage j, address who) private view returns (uint256 at) {
        at = uint256(j.deliveredAt) + j.terms.reviewWindow;
        if (j.terms.silenceBps < 10_000 && who != j.worker) at += j.terms.reviewWindow < 3 days ? j.terms.reviewWindow : 3 days;
    }

    function reject(bytes32 id, bytes32 reasonHash) external nonReentrant {
        Job storage j = _jobs[id];
        if (j.status != Status.Delivered) revert BadStatus();
        if (msg.sender != j.poster) revert NotPoster();
        if (block.timestamp >= uint256(j.deliveredAt) + j.terms.reviewWindow) revert TooLate();
        if (reasonHash == bytes32(0)) revert NoReason();
        j.status = Status.RejectPending; j.rejectReason = reasonHash; j.stateAt = uint64(block.timestamp);
        emit JobRejected(id, msg.sender, reasonHash);
    }

    function dispute(bytes32 id) external nonReentrant {
        Job storage j = _jobs[id];
        if (j.status != Status.RejectPending) revert BadStatus();
        if (msg.sender != j.worker) revert NotWorker();
        if (j.terms.arbiter == address(0)) revert NoDisputePath();
        if (block.timestamp >= uint256(j.stateAt) + j.terms.escalateWindow) revert TooLate();
        j.status = Status.Disputed; j.stateAt = uint64(block.timestamp);
        emit JobDisputed(id, msg.sender, j.terms.arbiter);
    }

    function settleRejection(bytes32 id) external nonReentrant {
        Job storage j = _jobs[id];
        if (j.status != Status.RejectPending) revert BadStatus();
        if (j.terms.arbiter != address(0) && block.timestamp < uint256(j.stateAt) + j.terms.escalateWindow) revert TooEarly();
        _payWorker(id, j, Outcome.RejectionStood, j.terms.rejectBps);
    }

    function resolve(bytes32 id, uint16 workerBps) external nonReentrant {
        Job storage j = _jobs[id];
        if (j.status != Status.Disputed) revert BadStatus();
        if (msg.sender != j.terms.arbiter) revert NotArbiter();
        if (block.timestamp >= uint256(j.stateAt) + j.terms.rulingWindow) revert TooLate();
        if (workerBps > 10_000) revert BadTerms();
        _payWorker(id, j, workerBps == 10_000 ? Outcome.RulingWorker : Outcome.RulingSplit, workerBps);
    }

    function settleLapsedRuling(bytes32 id) external nonReentrant {
        Job storage j = _jobs[id];
        if (j.status != Status.Disputed) revert BadStatus();
        if (block.timestamp < uint256(j.stateAt) + j.terms.rulingWindow) revert TooEarly();
        _payWorker(id, j, Outcome.RulingLapse, j.terms.rulingLapseBps);
    }

    function expire(bytes32 id) external nonReentrant {
        Job storage j = _jobs[id];
        if (j.status != Status.Open && j.status != Status.Active) revert BadStatus();
        if (block.timestamp <= j.terms.deadline) revert TooEarly();
        uint256 bond = j.status == Status.Active ? j.terms.bond : 0;
        uint256 toPoster = (bond * j.terms.forfeitToPosterBps) / 10_000;
        _releaseSub(j, j.terms.reward);                       // the whole reward goes back to the poster, so the budget is free again
        _finish(id, j, Status.Refunded, Outcome.Expired, 0, j.terms.reward + toPoster, bond - toPoster);
    }

    function withdraw(address token, address to) external nonReentrant returns (uint256 amount) {
        amount = _credit[token][msg.sender];
        if (amount == 0) revert NothingOwed();
        if (to == address(0) || to == address(this)) revert BadTerms();   // a credit sent to the market itself could never be taken out again
        _credit[token][msg.sender] = 0;
        _owed[token] -= amount;
        uint256 b0 = _balFull(token);
        (bool ok, bytes memory r) = token.call(abi.encodeWithSelector(0xa9059cbb, to, amount));   // caller pays any gas the token needs
        if (!ok) revert BadToken();
        r;                                                              // the return value is ignored: what the balance did decides, as in `_send`, so a credit is neither locked by an odd return format nor burned by a token that says true and moves nothing
        uint256 b1 = _balFull(token);
        uint256 out = b0 > b1 ? b0 - b1 : 0;
        if (out == 0 || out > amount) revert BadToken();                // nothing left, or more left than asked (it would drain other jobs' escrow): undo, the credit stays
        if (out < amount) { _credit[token][msg.sender] = amount - out; _owed[token] += amount - out; amount = out; }   // a partial transfer pays what left and keeps the rest as credit
        emit Withdrawn(token, msg.sender, to, amount);
    }

    // ------------------------------------------------------------------ extension: reserved jobs and tenders
    function reserve(bytes32 id, address worker, uint64 until) external nonReentrant {
        Job storage j = _jobs[id];
        if (msg.sender != j.poster) revert NotPoster();
        if (j.status != Status.Open) revert BadStatus();
        if (j.terms.reservedFor != address(0)) revert AlreadyReserved();
        if (_conflicted(j, worker) || until <= block.timestamp || until > j.terms.deadline) revert BadTerms();
        j.terms.reservedFor = worker; j.terms.reservedUntil = until;
        emit JobReserved(id, worker, until, j.terms.reward, j.terms.bond);
    }

    /// @dev A worker that could not be reserved for this job: zero, the poster, the arbiter, the admitter, the sink, the parent's poster, or a member of the arbiter group.
    function _conflicted(Job storage j, address w) private view returns (bool) {
        Terms storage t = j.terms;
        return w == address(0) || w == j.poster || w == t.arbiter || w == t.admitter || w == sink || w == _jobs[t.parent].poster || _isGroupMember(t.arbiter, w) || _roleGroup(j, w);
    }

    function reserveFromTender(bytes32 id, address tender, bytes32 tenderId) external nonReentrant {
        Job storage j = _jobs[id];
        if (msg.sender != j.poster) revert NotPoster();
        if (j.status != Status.Open) revert BadStatus();
        if (j.terms.reservedFor != address(0)) revert AlreadyReserved();
        ISealedBidTender T = ISealedBidTender(tender);
        if (T.requesterOf(tenderId) != j.poster || T.phaseOf(tenderId) != ISealedBidTender.Phase.Awarded) revert BadTerms();
        ISealedBidTender.TenderTerms memory tt = T.termsOf(tenderId);
        if (tt.targetRef != keccak256(abi.encode(block.chainid, address(this), id)) || tt.contentHash != j.terms.contentHash) revert BadTerms();   // an award for other content must not set this job's price
        ISealedBidTender.Award[] memory a = T.awardOf(tenderId);
        if (a.length != 1 || _conflicted(j, a[0].winner) || a[0].price < MIN_REWARD || a[0].price > j.terms.reward || tt.contentHash == 0 || tt.units != 1 || tt.revealDeadline > block.timestamp) revert BadTerms();   // one award for one unit, and the tender's own reveal time has passed
        uint256 surplus = j.terms.reward - a[0].price;
        j.terms.reward = a[0].price;
        _releaseSub(j, surplus);                              // the surplus goes back to the poster below, so a helper job's budget shrinks with it
        if (j.terms.bond > a[0].price) j.terms.bond = a[0].price;
        j.terms.reservedFor = a[0].winner; j.terms.reservedUntil = j.terms.deadline;
        emit JobReserved(id, a[0].winner, j.terms.deadline, a[0].price, j.terms.bond);
        if (surplus > 0) _send(id, j.terms.token, j.poster, surplus);
    }

    // ------------------------------------------------------------------ extension: sub-jobs
    function postSub(bytes32 parent, Terms calldata t) external nonReentrant returns (bytes32 id) {
        Job storage p = _jobs[parent];
        if (p.status != Status.Active || msg.sender != p.worker || p.terms.parent != bytes32(0)) revert BadStatus();
        if (uint256(t.deadline) + t.reviewWindow + t.escalateWindow + t.rulingWindow > p.terms.deadline || t.token != p.terms.token) revert BadTerms();   // the helper job must be reviewable before the parent's own delivery time runs out
        address pp = p.poster;   // the parent's poster must not be a role on the helper job
        if (t.arbiter == pp || t.admitter == pp || t.reservedFor == pp || _isGroupMember(t.arbiter, pp)) revert BadTerms();
        uint256 cap = (p.terms.reward * (10_000 - MIN_MARGIN_BPS)) / 10_000;
        if (t.reward > cap) revert BadTerms();   // checked first so a huge reward is BadTerms, not an overflow panic
        uint256 spent = _subSpent[parent] + t.reward + (t.reward * feeBps) / 10_000;   // the fee the worker pays on the helper job is spent for good (never returned), so it counts against the margin
        if (spent > cap) revert BadTerms();
        _subSpent[parent] = spent;
        Terms memory m = t; m.parent = parent;
        id = _post(msg.sender, m);
        emit SubJobBudget(parent, id, spent, cap);
    }

    function subSpent(bytes32 parent) external view returns (uint256) { return _subSpent[parent]; }

    /// @dev `_subSpent[parent]` is the sum of the rewards still committed to helper jobs of `parent`, plus the fees paid on them (a fee is never returned, so it is never released). Money that returns to the poster unspent is no longer committed.
    function _releaseSub(Job storage j, uint256 amount) private {
        bytes32 parent = j.terms.parent;
        if (parent != bytes32(0) && amount != 0) {
            _subSpent[parent] -= amount;
            emit SubJobBudget(parent, bytes32(0), _subSpent[parent], (_jobs[parent].terms.reward * (10_000 - MIN_MARGIN_BPS)) / 10_000);   // a release is published too (child id 0), so an indexer's committed budget never goes stale
        }
    }

    // ------------------------------------------------------------------ settlement core
    /// @dev Worker gets `bps` of the reward plus the bond back; poster gets the rest of the reward.
    function _payWorker(bytes32 id, Job storage j, Outcome o, uint16 bps) internal {
        uint256 share = (j.terms.reward * bps + (o == Outcome.Silence ? 9_999 : 0)) / 10_000;   // silence rounds the worker's share UP, so "at least silenceBps" holds to the unit (bps <= 10000, so it never exceeds the reward)
        _settle[id] = uint24(o == Outcome.Silence ? (share * 10_000) / j.terms.reward : bps);   // report the share actually paid (silence rounds up)
        _releaseSub(j, j.terms.reward - share);               // whatever goes back to a helper job's poster is no longer committed
        _finish(id, j, share == j.terms.reward && (o != Outcome.Silence || bps == 10_000) ? Status.Paid : Status.Rejected, o, share + j.terms.bond, j.terms.reward - share, 0);
    }

    function _finish(bytes32 id, Job storage j, Status s, Outcome o, uint256 toWorker, uint256 toPoster, uint256 toSink) internal {
        Terms storage t = j.terms;
        uint256 total = t.reward + (j.worker == address(0) ? 0 : t.bond);
        if (toWorker + toPoster + toSink != total) revert Insolvent();   // an internal invariant: the three shares must add up to what is held for this job
        j.status = s; j.stateAt = uint64(block.timestamp);   // effects before any token call
        _settle[id] |= uint24(uint8(o) + 1) << 16;
        if (j.agentId != 0 && !_detached[id]) _agentOpen[j.agentId] -= 1;   // a detached job left the count already
        address token = t.token; address worker = j.worker; address poster = j.poster;
        emit JobSettled(id, poster, worker, token, o, toWorker, toPoster, toSink);   // before the sends, so a Credited event always follows the record it belongs to
        if (toWorker > 0) _send(id, token, worker, toWorker);
        if (toPoster > 0) _send(id, token, poster, toPoster);
        if (toSink > 0) _send(id, token, sink, toSink);
        if (worker != address(0)) _reputationFor(id, j, o, toWorker);
    }

    /// @dev Try a gas-capped transfer; if it fails (blocklist, revert, out of gas) keep the amount as a credit the account can `withdraw` to any address. A failed transfer never reverts; only a token that takes MORE than asked does (`BadToken`).
    ///      A call that succeeds but returns something other than a clean `true` is judged by the balance, not the return data: funds that really left must not also be credited.
    ///      A token whose balance cannot be read at that moment is credited (the damage stays inside that one token).
    function _send(bytes32 id, address token, address to, uint256 amount) internal {
        uint256 b0 = _balSafe(token);
        uint256 out;                                                    // what really left the market
        if (b0 != type(uint256).max) {                                  // an unreadable balance is never paid into: credit only
            bool ok; bool clean;
            bytes memory data = abi.encodeWithSelector(0xa9059cbb, to, amount);
            uint256 g = TRANSFER_GAS;
            assembly { ok := call(g, token, 0, add(data, 32), mload(data), 0, 32) clean := or(iszero(returndatasize()), and(eq(returndatasize(), 32), eq(mload(0), 1))) }
            if (ok) {                                                   // judged by what the balance did, never by the return value, except when the balance cannot be read after the call
                uint256 b1 = _balSafe(token);
                out = b1 == type(uint256).max ? (clean ? amount : 0) : (b0 > b1 ? b0 - b1 : 0);
                if (out > amount) revert BadToken();                    // a token that takes more than asked would drain other jobs' escrow: undo it
            }
        }
        if (out > 0) _owed[token] -= out;
        if (out < amount) { _credit[token][to] += amount - out; emit Credited(id, token, to, amount - out); }   // only the part that did not leave: a partial payout is never credited in full
    }

    /// @dev balanceOf of this market, or type(uint256).max if the token does not answer cleanly within the gas cap. Never reverts.
    function _balSafe(address token) private view returns (uint256) { return _balAt(token, 30_000); }

    function _balAt(address token, uint256 g) private view returns (uint256 v) {
        assembly ("memory-safe") {   // balanceOf(this); an unreadable answer is "max"
            let p := mload(0x40)
            mstore(p, 0x70a0823100000000000000000000000000000000000000000000000000000000)
            mstore(add(p, 4), address())
            let ok := staticcall(g, token, p, 36, 0, 32)
            v := not(0)
            if and(ok, eq(returndatasize(), 32)) { v := mload(0) }
        }
    }

    /// @dev Pull exactly `amount` or revert, then require the market still covers everything it owes in this token.
    function _pull(address token, address from, uint256 amount) internal {
        uint256 before = _bal(token);
        (bool ok, bytes memory r) = token.call(abi.encodeWithSelector(0x23b872dd, from, address(this), amount));
        if (!ok || (r.length != 0 && (r.length != 32 || abi.decode(r, (uint256)) != 1))) revert BadToken();
        uint256 afterBal = _bal(token);
        if (afterBal < before || afterBal - before != amount) revert BadToken();   // a token that lowers the balance is a bad token, not an arithmetic panic
        _owed[token] += amount;
        if (_bal(token) < _owed[token]) revert Insolvent();
    }

    /// @dev The balance read used when money comes in: the SAME gas cap as the payout side, so a token whose balance cannot be read there is refused at posting, not stuck at payout.
    function _bal(address token) private view returns (uint256 v) {
        v = _balSafe(token);
        if (v == type(uint256).max) revert BadToken();
    }

    /// @dev Uncapped read for `withdraw`, where the caller pays the gas.
    function _balFull(address token) private view returns (uint256 v) {
        v = _balAt(token, gasleft());
        if (v == type(uint256).max) revert BadToken();   // note: a token that really holds 2^256-1 is refused too, as it is everywhere else in this contract
    }

    /// @dev True only if a gas-capped staticcall succeeds and returns exactly one 32-byte word equal to `want`. A short, long, dirty or reverting reply is simply false, and never reverts this call.
    function _isWord(address target, uint256 gas_, bytes memory data, uint256 want) private view returns (bool res) {
        assembly ("memory-safe") {
            let ok := staticcall(gas_, target, add(data, 32), mload(data), 0, 32)   // a separate statement: Yul evaluates arguments right to left
            res := and(ok, and(eq(returndatasize(), 32), eq(mload(0), want)))
        }
    }

    function _ownsNz(uint256 agentId, address who) private view returns (bool) { return who != address(0) && _ownsAgent(agentId, who); }

    function _ownsAgent(uint256 agentId, address who) internal view returns (bool) {
        if (identityRegistry != address(0)) {
            if (_isWord(identityRegistry, 150_000, abi.encodeWithSelector(0x6352211e, agentId), uint256(uint160(who)))) return true;                 // ownerOf
            if (_isWord(identityRegistry, 50_000, abi.encodeWithSignature("getAgentWallet(uint256)", agentId), uint256(uint160(who)))) return true;
        }
        if (agentControl != address(0)) {   // the NFT that controls the agent, or an operator it named for this, may work as the agent
            if (_isWord(agentControl, 150_000, abi.encodeWithSignature("controllerOf(uint256)", agentId), uint256(uint160(who)))) return true;
            if (_isWord(agentControl, 100_000, abi.encodeWithSignature("isOperator(uint256,address,bytes32)", agentId, who, ACCEPT_SCOPE), 1)) return true;
        }
        return false;
    }

    /// @dev ERC-8004 write-back. Gas-capped, return data ignored, never reverts: reputation can never hold money hostage.
    /// @dev The worker's share of the REWARD (the bond is not reward): expiry pays the worker nothing, every other path returns the bond with the share. Judged on the share in bps, so a tiny partial that floors to zero is a partial, not a non-payment.
    function _reputationFor(bytes32 id, Job storage j, Outcome o, uint256 toWorker) internal {
        uint256 rewardShare = o == Outcome.Expired ? 0 : toWorker - j.terms.bond;
        _writeReputation(id, j, rewardShare == j.terms.reward && j.status == Status.Paid && o != Outcome.RejectionStood && o != Outcome.RulingLapse && o != Outcome.Silence, rewardShare == 0 && uint16(_settle[id]) == 0);   // a rejection that stood or a lapsed ruling is never written as 'paid', even when the terms made it pay in full
    }

    function _writeReputation(bytes32 id, Job storage j, bool paidInFull, bool unpaid) internal {
        uint256 aid = j.agentId;
        if (reputationRegistry == address(0) || identityRegistry == address(0) || aid == 0 || (!paidInFull && !unpaid)) return;
        if (!_feedback(id, aid, paidInFull)) { feedbackDue[id] = paidInFull ? 1 : 2; _agentOpen[aid] += 1; }   // a failed write is kept for `retryFeedback`, and counts as open for the agent until it is written, so an agent with a mark still due cannot be sold unnoticed
    }

    function _feedback(bytes32 id, uint256 aid, bool paidInFull) private returns (bool ok) {
        bytes memory data = abi.encodeWithSignature(
            "giveFeedback(uint256,int128,uint8,string,string,string,string,bytes32)",
            aid, paidInFull ? int128(100) : int128(-100), uint8(2), "twp.job", paidInFull ? "paid" : "unpaid", "", "", bytes32(0)
        );
        address reg = reputationRegistry; uint256 g = REPUTATION_GAS;
        if (gasleft() < (g * 64) / 63 + 50_000) revert LowGas(); // the 63/64 rule must not let a caller starve the write; the rest also pays for the retry flag and the event after a burned call
        assembly { ok := call(g, reg, 0, add(data, 32), mload(data), 0, 0) }
        emit ReputationWritten(id, aid, ok);
    }

    /// @notice Anyone: write a feedback mark that failed at settlement (1 = paid, 2 = unpaid, 0 = nothing due). The flag is cleared before the call and put back if the call fails again, so a mark is written at most once and a failing registry never blocks anything.
    function retryFeedback(bytes32 id) external nonReentrant {
        uint8 d = feedbackDue[id];
        if (d == 0) revert BadStatus();
        feedbackDue[id] = 0;
        uint256 aid = _jobs[id].agentId;
        if (_feedback(id, aid, d == 1)) _agentOpen[aid] -= 1; else feedbackDue[id] = d;
    }

    // ------------------------------------------------------------------ views
    function openJobsOf(uint256 agentId) external view returns (uint256) { return _agentOpen[agentId]; }
    function detachedCountOf(uint256 agentId) external view returns (uint256) { return _detachCount[agentId]; }   // monotonic: every `detachAgent` for this agent ever
    function getJob(bytes32 id) external view returns (Job memory) { return _jobs[id]; }
    function statusOf(bytes32 id) external view returns (Status) { return _jobs[id].status; }
    function count() external view returns (uint256) { return _ids.length; }
    function idAt(uint256 i) external view returns (bytes32) { return _ids[i]; }
    function claimable(address token, address account) external view returns (uint256) { return _credit[token][account]; }
    function owed(address token) external view returns (uint256) { return _owed[token]; }

    function listIds(uint256 offset, uint256 limit) external view returns (bytes32[] memory out) {
        uint256 n = _ids.length;
        if (offset >= n) return out;
        uint256 e = limit > n - offset ? n : offset + limit;
        out = new bytes32[](e - offset);
        for (uint256 i = offset; i < e; i++) out[i - offset] = _ids[i];
    }

    function getJobs(bytes32[] calldata ids) external view returns (Job[] memory out) {
        out = new Job[](ids.length);
        for (uint256 i; i < ids.length; i++) out[i] = _jobs[ids[i]];
    }

    function workerBpsOf(bytes32 id) external view returns (uint16) { return uint16(_settle[id]); }

    function outcomeOf(bytes32 id) external view returns (Outcome) {
        uint24 v = _settle[id] >> 16;
        if (v == 0) revert NotSettled();
        return Outcome(v - 1);
    }

    function receiptOf(bytes32 id) external view returns (bytes32) {
        Job storage j = _jobs[id];
        if (j.deliveredAt == 0) return bytes32(0);
        return keccak256(abi.encode(block.chainid, address(this), id, j.worker, j.deliverable, j.deliveredAt));
    }

    function nextTimeout(bytes32 id) external view returns (uint64 at, bytes4 selector) {
        Job storage j = _jobs[id];
        Status s = j.status;
        if (s == Status.Open || s == Status.Active) return (j.terms.deadline + 1, this.expire.selector);
        if (s == Status.Delivered) return (uint64(_silenceAt(j, j.worker)), this.claimAfterSilence.selector);   // the time from which the worker may claim (anyone may claim later when silenceBps < 10000)
        if (s == Status.RejectPending) return (j.terms.arbiter == address(0) ? j.stateAt : j.stateAt + j.terms.escalateWindow, this.settleRejection.selector);
        if (s == Status.Disputed) return (j.stateAt + j.terms.rulingWindow, this.settleLapsedRuling.selector);
        return (0, bytes4(0));
    }

    function supportsInterface(bytes4 i) external view returns (bool) {
        return i == 0x01ffc9a7 || i == type(ITokyoWork).interfaceId || i == type(ITokyoWorkAwards).interfaceId
            || i == type(ITokyoWorkSubJobs).interfaceId || (i == type(ITokyoWorkReputation).interfaceId && reputationRegistry != address(0) && identityRegistry != address(0)) || i == type(ITokyoWorkAdmission).interfaceId || i == type(ITokyoWorkAgentJobs).interfaceId || i == type(ITokyoWorkBatch).interfaceId;
    }
}
