// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {ITokyoWork} from "./ITokyoWork.sol";

/// @title JobStats
/// @notice Reference companion: per-worker counters read from finished jobs of any ITokyoWork market. It is not part of the core, has no owner and no state that anyone cannot reproduce from events.
/// @dev WARNING FOR READERS: `record` accepts ANY contract as `market` and trusts what it says, so anyone can create a fake market that mints finished jobs. Counters are keyed by market address: a consumer MUST read `statsOf(market, worker)` only for markets it already trusts (an allowlist it keeps), and never sum across markets it did not choose. `record` is permissionless and counts each (market, job) once. Counts are facts about the market, not a score. The number a consumer should care about is `counterparties`: wash trading between two wallets raises `paid` but not `counterparties`.
contract JobStats {
    struct Stats {
        uint32 paid;            // jobs that ended Paid in full after the poster approved or a ruling decided for the worker (a standing rejection or a lapsed ruling that paid in full counts as `split`)
        uint32 silence;         // jobs paid (in full, or the `silenceBps` share) only because the poster said nothing and the worker claimed after the review window; `paid` and `split` do not include these
        uint32 split;           // jobs where the worker was paid part of the reward, or paid after a rejection that stood or a ruling that lapsed (a split ruling, a standing rejection)
        uint32 rejected;        // jobs where the worker was paid nothing after a rejection or ruling
        uint32 refunded;        // jobs that ended Refunded (the worker abandoned or ran out of time)
        uint32 counterparties;  // distinct posters who paid this worker and did not reject first, summed over every token: see `tokenStatsOf` for a per-token count
    }

    mapping(address market => mapping(address worker => Stats)) private _stats;
    struct TokenStats { uint32 paid; uint32 counterparties; }   // paid = jobs counted as paid or partly paid in this token (not RejectionStood)
    mapping(address market => mapping(address worker => mapping(address token => TokenStats))) private _tokenStats;
    mapping(address market => mapping(address worker => mapping(address token => mapping(address poster => bool)))) private _seenToken;
    mapping(address market => mapping(address worker => mapping(address token => uint256))) private _paidVolume;
    mapping(address market => mapping(address worker => mapping(address poster => bool))) private _seen;
    mapping(address market => mapping(bytes32 id => bool)) public recorded;

    event Recorded(address indexed market, bytes32 indexed id, address indexed worker, ITokyoWork.Status status);

    error NotFinished();
    error AlreadyRecorded();
    error NoWorker();

    function record(ITokyoWork market, bytes32 id) external {
        if (recorded[address(market)][id]) revert AlreadyRecorded();
        ITokyoWork.Job memory j = market.getJob(id);
        ITokyoWork.Status s = j.status;
        if (s != ITokyoWork.Status.Paid && s != ITokyoWork.Status.Rejected && s != ITokyoWork.Status.Refunded) revert NotFinished();
        if (j.worker == address(0)) revert NoWorker();
        recorded[address(market)][id] = true;
        Stats storage st = _stats[address(market)][j.worker];
        if (s == ITokyoWork.Status.Paid) {
            ITokyoWork.Outcome o = market.outcomeOf(id);
            _countPoster(address(market), j.worker, j.poster, j.terms.token, o, st);
            if (o == ITokyoWork.Outcome.Silence) st.silence++;
            else if (o == ITokyoWork.Outcome.RejectionStood || o == ITokyoWork.Outcome.RulingLapse) st.split++;   // the poster rejected and the terms still paid: not an approval, so not `paid`
            else st.paid++;
            _paidVolume[address(market)][j.worker][j.terms.token] += j.terms.reward;
        } else if (s == ITokyoWork.Status.Rejected) {
            ITokyoWork.Outcome o = market.outcomeOf(id);
            uint256 share = (j.terms.reward * market.workerBpsOf(id) + (o == ITokyoWork.Outcome.Silence ? 9_999 : 0)) / 10_000;   // the market's own rounding: a silence share rounds up
            if (share > 0) {   // judged on what was actually paid: a share that rounds to zero is a non-payment
                _countPoster(address(market), j.worker, j.poster, j.terms.token, o, st);
                if (o == ITokyoWork.Outcome.Silence) st.silence++; else st.split++;   // a partial payment because the poster said nothing is silence, not a ruling
                _paidVolume[address(market)][j.worker][j.terms.token] += share;
            }
            else st.rejected++;
        } else {
            st.refunded++;
        }
        emit Recorded(address(market), id, j.worker, s);
    }

    /// @dev A poster counts once per worker (and once per token) when it actually paid and did not first reject the work: a rejection that stood is not a counterparty.
    function _countPoster(address market, address worker, address poster, address token, ITokyoWork.Outcome o, Stats storage st) private {
        if (o == ITokyoWork.Outcome.RejectionStood) return;
        if (!_seen[market][worker][poster]) { _seen[market][worker][poster] = true; st.counterparties++; }
        TokenStats storage ts = _tokenStats[market][worker][token];
        ts.paid++;
        if (!_seenToken[market][worker][token][poster]) { _seenToken[market][worker][token][poster] = true; ts.counterparties++; }
    }

    /// @notice Paid jobs and distinct paying posters for one token. Read this, not the totals, when the token is not one the consumer trusts: a worthless self-minted token can inflate `statsOf` but only its own row here.
    function tokenStatsOf(address market, address worker, address token) external view returns (TokenStats memory) { return _tokenStats[market][worker][token]; }

    function statsOf(address market, address worker) external view returns (Stats memory) { return _stats[market][worker]; }

    /// @notice Sum of what the worker was paid from the reward, in `token`: the full reward for a Paid job, the share for a partial one (bond excluded).
    function paidVolume(address market, address worker, address token) external view returns (uint256) { return _paidVolume[market][worker][token]; }
}
