// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {ITokyoWork, ITokyoWorkReputation} from "./ITokyoWork.sol";

/// @dev The part of the ERC-8004 validation registry this arbiter reads (draft read 24 Dec 2026; verify against the final text).
interface IValidationRegistry {
    function getValidationStatus(bytes32 requestHash) external view returns (address validatorAddress, uint256 agentId, uint8 response, bytes32 responseHash, string memory tag, uint256 lastUpdate);
}

/// @title ValidationArbiter: an arbiter for TokyoWork jobs that rules by an ERC-8004 validation result, so a disputed job can be settled by a machine validator with no human in the loop.
/// @notice DRAFT, local, unaudited. No owner, no admin. How it works:
///         1. The poster posts the job with `arbiter = address(this)` and, while the job is still Open, calls `bind(id, validator)` once. A worker should refuse a job that names this arbiter but is not bound.
///         2. After a rejection and a dispute, the worker (or the poster) asks the validator for a validation whose requestHash is `market.receiptOf(id)`. That value already commits to chain, market, job, worker, deliverable and delivery time, so a result for another job or another delivery cannot be replayed.
///         3. Anyone calls `rule(id)`. If the registry holds a response for that requestHash from the bound validator, for the agent id the worker used, this contract calls `resolve(id, response * 100)`: a response of 100 pays the worker in full, 0 pays the poster in full, anything between splits.
///         If no response arrives inside the ruling window the market's own lapse rule applies (`settleLapsedRuling`), so a silent validator cannot stall funds.
contract ValidationArbiter {
    ITokyoWork public immutable market;
    IValidationRegistry public immutable registry;
    mapping(bytes32 => address) public validatorOf;
    mapping(bytes32 => bool) public pinned;       // a salt has been pinned for this job
    mapping(bytes32 => bytes32) public saltOf;    // the one salt that counts, once pinned

    event Bound(bytes32 indexed id, address indexed validator);
    event SaltPinned(bytes32 indexed id, bytes32 salt);
    event Ruled(bytes32 indexed id, address indexed validator, uint8 response);

    error NotPoster();
    error NotMine();       // the job does not name this contract as arbiter
    error BadStatus();
    error AlreadyBound();
    error NotBound();
    error ConflictedValidator();
    error BadValidator();
    error WindowTooShort();
    error NotParty();      // only the poster or the worker may pin a salt
    error AlreadyPinned();
    error NotPinned();
    error WrongSalt();
    error SaltAlreadyPinned();    // a salt is pinned, so the plain request no longer counts
    error NotBlocked();    // the plain slot is free or already the validator's own: no salt needed
    error NoResult();      // the registry has no (matching) response yet
    error BadResponse();
    error LapseTooLow();   // the job pays the worker too little if the validator stays silent

    /// @dev A validator may update its response (soft result first, final later). A result is final only after it has stood this long; anyone may call `rule` after that.
    uint256 public constant FINALITY_DELAY = 1 hours;
    uint16 public constant MIN_LAPSE_BPS = 5000;

    constructor(ITokyoWork market_, IValidationRegistry registry_) { market = market_; registry = registry_; }

    function bind(bytes32 id, address validator) external {
        ITokyoWork.Job memory j = market.getJob(id);
        if (msg.sender != j.poster) revert NotPoster();
        if (j.terms.arbiter != address(this)) revert NotMine();
        if (j.status != ITokyoWork.Status.Open) revert BadStatus();   // terms must be visible before a worker commits a bond
        if (validatorOf[id] != address(0)) revert AlreadyBound();
        if (j.terms.rulingLapseBps < MIN_LAPSE_BPS) revert LapseTooLow();   // a poster must not bind a validator and keep the work if it goes silent
        if (validator == address(0)) revert BadValidator();
        if (j.terms.rulingWindow < FINALITY_DELAY + 1 hours) revert WindowTooShort();   // the result must stand for the finality delay and still leave time to rule
        if (validator == j.poster) revert ConflictedValidator();                // the poster must not be the one who judges
        if (validator == address(this) || validator == address(market) || validator == address(registry)) revert BadValidator();   // a validator that can never answer (this arbiter, the market, the registry) would only force the lapse rule
        // A validator that is wrong for another reason (an address with no key and no code, a dead agent) cannot be corrected on a bound job: the poster cancels and posts again.
        validatorOf[id] = validator;
        emit Bound(id, validator);
    }

    /// @notice Rules by the plain request, whose hash is `market.receiptOf(id)`. Reverts `SaltAlreadyPinned` once the job has a pinned salt: from then on only that one request counts.
    function rule(bytes32 id) external {
        if (pinned[id]) revert SaltAlreadyPinned();
        _rule(id, market.receiptOf(id));
    }

    /// @notice The reference registry accepts each request hash once, from the owner of ANY agent, and the receipt hash is public, so someone else can take the plain slot first.
    ///         Then the poster or the worker may pin ONE salt for the job, once, and the request filed under `keccak256(abi.encode(receiptOf(id), salt))` is the only one that counts.
    ///         Only one request can ever count, so asking the validator again under other salts, and keeping the answer that suits, gains nothing. Allowed only while the job is Disputed,
    ///         the validator is bound, and the plain slot cannot rule for this job: it is held by someone other than the bound validator, or by the bound validator under another agentId,
    ///         or it was answered before delivery (a free slot, or a request of the validator that can still rule, needs no salt). If the pinned salt's own slot is unusable in the same way, the salt may be replaced once.
    function pinSalt(bytes32 id, bytes32 salt) external {
        address validator = validatorOf[id];
        if (validator == address(0)) revert NotBound();
        ITokyoWork.Job memory j = market.getJob(id);
        if (j.status != ITokyoWork.Status.Disputed) revert BadStatus();
        if (msg.sender != j.poster && msg.sender != j.worker) revert NotParty();
        // v0.7.1 (V7-H1): a slot only blocks the escape if it can NOT produce a ruling for this job. A request that names the bound validator but a wrong agentId, or an answer
        // that predates the delivery, can never rule, so it must not close the escape. Once a salt is pinned it may be replaced only if its own slot has been squatted the same way.
        if (pinned[id]) {
            if (!_unusable(id, keccak256(abi.encode(market.receiptOf(id), saltOf[id])), validator, j)) revert AlreadyPinned();
        } else if (!_unusable(id, market.receiptOf(id), validator, j)) revert NotBlocked();
        pinned[id] = true; saltOf[id] = salt;
        emit SaltPinned(id, salt);
    }

    /// @dev True if the slot is held by someone who is not the bound validator, or by the bound validator under a request that `_rule` would always reject (wrong agentId, or answered before delivery).
    ///      A free slot, or a request of the validator that can still rule (including one still pending), is usable.
    function _unusable(bytes32, bytes32 requestHash, address validator, ITokyoWork.Job memory j) private view returns (bool) {
        (address holder, uint256 agentId,, bytes32 responseHash,, uint256 last) = registry.getValidationStatus(requestHash);
        if (holder == address(0)) return false;
        if (holder != validator) return true;
        if (j.agentId != 0 && agentId != j.agentId) return true;
        if (responseHash != bytes32(0) && last < j.deliveredAt) return true;
        return false;
    }

    /// @notice As `rule`, for the pinned salt. A validator MUST answer one request per receipt, and its answer MUST depend on the receipt alone, never on the salt.
    function ruleSalted(bytes32 id, bytes32 salt) external {
        if (!pinned[id]) revert NotPinned();
        if (salt != saltOf[id]) revert WrongSalt();
        _rule(id, keccak256(abi.encode(market.receiptOf(id), salt)));
    }

    function _rule(bytes32 id, bytes32 requestHash) private {
        address validator = validatorOf[id];
        if (validator == address(0)) revert NotBound();
        ITokyoWork.Job memory j = market.getJob(id);
        if (j.status != ITokyoWork.Status.Disputed) revert BadStatus();
        (address v, uint256 agentId, uint8 response, bytes32 responseHash, , uint256 last) = registry.getValidationStatus(requestHash);
        // In the ERC-8004 reference registry a request that is still pending reads as response 0 with a non-zero lastUpdate and an empty responseHash.
        // So a result counts only if the validator also supplied a response hash.
        if (responseHash == bytes32(0) || last == 0 || v != validator || (j.agentId != 0 && agentId != j.agentId) || block.timestamp < last + FINALITY_DELAY) revert NoResult();
        if (last < j.deliveredAt) revert NoResult();                              // an answer given before the work existed (to a receipt hash someone predicted) is not a judgement of it
        if (validator == j.worker || (j.agentId != 0 && _isAgentAccount(j.agentId, validator))) revert ConflictedValidator();   // nor may the validator judge its own work, or the work of the agent it controls
        if (response > 100) revert BadResponse();
        market.resolve(id, uint16(response) * 100);
        emit Ruled(id, validator, response);
    }

    /// @dev True if `who` is the owner or the agent wallet of ERC-8004 id `agentId` in the market's identity registry. Gas-capped, never reverts. A validator that is the worker's own agent wallet is the worker.
    function _isAgentAccount(uint256 agentId, address who) internal view returns (bool) {
        address reg;
        try ITokyoWorkReputation(address(market)).identityRegistry() returns (address r) { reg = r; } catch { return false; }
        if (reg == address(0) || reg.code.length == 0) return false;
        (bool ok1, bytes memory r1) = reg.staticcall{gas: 150_000}(abi.encodeWithSelector(0x6352211e, agentId));
        if (ok1 && r1.length == 32 && abi.decode(r1, (uint256)) == uint256(uint160(who))) return true;
        (bool ok2, bytes memory r2) = reg.staticcall{gas: 50_000}(abi.encodeWithSignature("getAgentWallet(uint256)", agentId));
        return ok2 && r2.length == 32 && abi.decode(r2, (uint256)) == uint256(uint160(who));
    }
}
