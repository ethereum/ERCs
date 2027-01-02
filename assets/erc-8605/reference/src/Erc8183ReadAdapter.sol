// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {ITokyoWork} from "./ITokyoWork.sol";

/// @title Erc8183ReadAdapter
/// @notice Read-only view of a Tokyo Work market in the shape ERC-8183 uses (`getJob(uint256)` returning a `Job` with a `JobStatus`), so tools that already read ERC-8183 jobs can read TWP jobs. It holds no funds and has no write function.
/// @dev The 8183 `jobId` is the job's INDEX in the market's append-only list (`idAt(jobId)`), because 8183 ids are `uint256` and TWP ids are `bytes32`. Fields that TWP does not have are reported as zero, and fields that mean something different are listed here:
///      client = poster; provider = worker, or the reserved worker while Open; evaluator = poster (the poster approves or rejects; an arbiter rules only on disputes); budget = reward, or the amount the worker was paid for a partial payout; expiredAt = the job's deadline; description = the lower-case hex of `contentHash` (the text itself is off chain); hook = zero.
///      Status mapping: Open -> Open; Active -> Funded (escrow is funded from the start, a worker has accepted); Delivered, RejectPending, Disputed -> Submitted (not yet decided); Paid -> Completed; Rejected, Cancelled -> Rejected; Refunded -> Expired.
///      ERC-8183 has no partial payment, so a job where the worker was paid a share of the reward (status Rejected in TWP, `workerBpsOf` above zero) is reported as Completed here with `budget` set to the amount paid, and `workerBps(jobId)` gives the share in basis points; a job refunded to the poster in full is Rejected. `JobStats` counts a partial as partial.
///      `expiredAt` is the deadline plus one (TWP refunds only when the timestamp is past the deadline) until the job is Delivered; from Delivered on it is the time from which the market settles the job without anyone's decision (`nextTimeout`), because a delivered job is never refunded for missing the deadline. `Open` also means the reward is already escrowed (TWP escrows at post). While a rejection is disputed the evaluator is the arbiter.
///      The write path of ERC-8183 is NOT adapted: TWP has a worker accept step with an optional bond, and a poster cannot accept its own job, so a faithful shim would lose bonds, disputes and reputation. See NOT-DONE.md.
contract Erc8183ReadAdapter {
    enum JobStatus { Open, Funded, Submitted, Completed, Rejected, Expired }

    struct Job {
        uint256 id;
        address client;
        address provider;
        address evaluator;
        string description;
        uint256 budget;
        uint256 expiredAt;
        JobStatus status;
        address hook;
    }

    ITokyoWork public immutable market;

    error InvalidJob();

    constructor(ITokyoWork market_) { market = market_; }

    function getJob(uint256 jobId) external view returns (Job memory j) {
        if (jobId >= market.count()) revert InvalidJob();
        bytes32 id = market.idAt(jobId);
        ITokyoWork.Job memory t = market.getJob(id);
        j.id = jobId;
        j.client = t.poster;
        j.provider = t.worker != address(0) ? t.worker : (t.terms.reservedFor != address(0) && t.status == ITokyoWork.Status.Open && block.timestamp < t.terms.reservedUntil ? t.terms.reservedFor : address(0));
        j.evaluator = t.status == ITokyoWork.Status.Disputed && t.terms.arbiter != address(0) ? t.terms.arbiter : t.poster;   // while a rejection is disputed only the arbiter can decide
        j.description = _hex(t.terms.contentHash);
        j.budget = t.terms.reward;
        if (t.status == ITokyoWork.Status.Rejected && market.workerBpsOf(id) > 0) j.budget = (t.terms.reward * market.workerBpsOf(id) + (market.outcomeOf(id) == ITokyoWork.Outcome.Silence ? 9_999 : 0)) / 10_000;   // a partial payout is reported as what the worker was paid, not as the full reward
        // TWP refunds only an Open or Active job, and only when timestamp > deadline, so ERC-8183's ">= expiredAt" is deadline + 1; a delivered job never refunds the poster after the deadline, so its expiredAt is "never"
        bool decided = t.status == ITokyoWork.Status.Delivered || t.status == ITokyoWork.Status.RejectPending || t.status == ITokyoWork.Status.Disputed;
        (uint64 at,) = market.nextTimeout(id);
        j.expiredAt = decided ? at : uint256(t.terms.deadline) + 1;
        j.status = statusOf(t.status);
        if (j.status == JobStatus.Rejected && t.status == ITokyoWork.Status.Rejected && market.workerBpsOf(id) > 0) j.status = JobStatus.Completed;   // the worker was paid a share: not "escrow refunded to client"; read workerBps(jobId) for the share
        j.hook = address(0);
    }

    /// @notice The worker's share of the reward in basis points once a job is settled (0 while it is not, or when the poster was refunded in full).
    function workerBps(uint256 jobId) external view returns (uint256) {
        if (jobId >= market.count()) revert InvalidJob();
        return market.workerBpsOf(market.idAt(jobId));
    }

    function statusOf(ITokyoWork.Status s) public pure returns (JobStatus) {
        if (s == ITokyoWork.Status.Open) return JobStatus.Open;
        if (s == ITokyoWork.Status.Active) return JobStatus.Funded;
        if (s == ITokyoWork.Status.Delivered || s == ITokyoWork.Status.RejectPending || s == ITokyoWork.Status.Disputed) return JobStatus.Submitted;
        if (s == ITokyoWork.Status.Paid) return JobStatus.Completed;
        if (s == ITokyoWork.Status.Rejected || s == ITokyoWork.Status.Cancelled) return JobStatus.Rejected;
        if (s == ITokyoWork.Status.Refunded) return JobStatus.Expired;
        revert InvalidJob();   // None
    }

    function _hex(bytes32 h) private pure returns (string memory) {
        bytes memory a = "0123456789abcdef"; bytes memory out = new bytes(66);
        out[0] = "0"; out[1] = "x";
        for (uint256 i; i < 32; i++) { out[2 + i * 2] = a[uint8(h[i]) >> 4]; out[3 + i * 2] = a[uint8(h[i]) & 0x0f]; }
        return string(out);
    }
}
