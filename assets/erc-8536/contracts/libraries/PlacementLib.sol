// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {STRTypes as T} from "../STRTypes.sol";
import "../STRErrors.sol";
import {STRStore as S} from "./STRStore.sol";
import {IPlacementSink} from "../interfaces/IPlacementSink.sol";
import {ISelectionModule, IBondModule} from "../interfaces/IModules.sol";

/// @title  PlacementLib — selection and delivery of the Swarm Task Recruitment kernel (linked library).
/// @notice Deployed once and linked into RecruitmentRegistry; executes in the registry's context.
///         The events below mirror IRecruitmentRegistry's and are emitted by the registry address.
library PlacementLib {
    using S for S.Store;

    event IntakeClosed(bytes32 indexed roundId, bytes32 poolRoot, uint32 poolSize, bytes32 inputsRoot);
    event Ranked(bytes32 indexed roundId, bytes32 rankRoot);
    event TermsOffered(bytes32 indexed placementId, uint32 baseVersion, bytes32 termsHash, bytes32 actionRoot);
    event Reaffirmed(bytes32 indexed placementId, uint32 baseVersion, bytes32 previousTermsHash, bytes32 termsHash,
                     bytes32 actionRoot, uint32 termsVersion);
    event Selected(bytes32 indexed placementId, bytes32 indexed roundId, T.Selection selection, bytes32 ruleRef, address by);
    event SelectionClosed(bytes32 indexed roundId);
    event PlacementDelivered(bytes32 indexed placementId, bytes32 indexed callId, address indexed account, bytes32 roleId,
                             T.DeliveryKind kind, T.DeliveryMethod method, bytes32 swarmId, uint256 seatEpoch, uint32 phase,
                             bytes32 previous);

    // ------------------------------------------------------------------ selection

    function closeIntake(S.Store storage st, bytes32 roundId) external {
        T.Round storage r = st.round(roundId);
        if (r.state != T.RoundState.OPEN || r.intake != T.Intake.BATCH) revert STR_WrongRoundState();
        if (msg.sender != st.calls[r.callId].recruiter && block.timestamp <= r.assentUntil) revert STR_BeforeDeadline();
        bytes32[] memory pool = st.pool(roundId);
        st.frozenPools[roundId] = pool;
        r.poolRoot = keccak256(abi.encodePacked(pool));
        r.state = T.RoundState.SELECTING;
        // the module copies whatever mutable inputs it ranks on, once, at the freeze; nothing it reads later counts
        if (r.selectorKind == T.SelectorKind.MODULE) r.inputsRoot = ISelectionModule(r.selector).snapshot(roundId, pool);
        emit IntakeClosed(roundId, r.poolRoot, uint32(pool.length), r.inputsRoot);
    }

    function select(S.Store storage st, bytes32 roundId, bytes32[] calldata ids, T.Selection[] calldata sel, bytes32 ruleRef) external {
        T.Round storage r = st.round(roundId);
        if (r.selectorKind != T.SelectorKind.ADDRESS || msg.sender != r.selector) revert STR_NotSelector();
        if (ids.length != sel.length || ids.length == 0) revert STR_SelectionShape();
        if (r.intake == T.Intake.BATCH) { if (r.state != T.RoundState.SELECTING) revert STR_WrongRoundState(); }
        else if (r.state != T.RoundState.OPEN) revert STR_WrongRoundState();
        for (uint256 i = 0; i < ids.length; i++) {
            T.Placement storage p = st.placements[ids[i]];
            if (p.roundId != roundId) revert STR_UnknownPlacement();
            if (p.state != T.PlacementState.ASSENTED && p.state != T.PlacementState.SELECTED) revert STR_WrongPlacementState();
            if (p.screen != T.Screen.PASS) revert STR_NotScreened();
            if (sel[i] == T.Selection.NONE) revert STR_SelectionShape();
            if (p.groupId != bytes32(0) && sel[i] == T.Selection.DELIVERABLE) revert STR_ConditionalOnly();
            if (p.groupId == bytes32(0) && sel[i] == T.Selection.CONDITIONAL) revert STR_ConditionalOnly();
            p.state = T.PlacementState.SELECTED; p.selection = sel[i]; p.ruleRef = ruleRef; p.selectedAt = uint64(block.timestamp);
            emit Selected(ids[i], roundId, sel[i], ruleRef, msg.sender);
        }
    }

    function selectByModule(S.Store storage st, bytes32 roundId) external {
        T.Round storage r = st.round(roundId);
        if (r.selectorKind != T.SelectorKind.MODULE) revert STR_NotSelector();
        if (r.state != T.RoundState.SELECTING) revert STR_PoolNotFrozen();
        // the module ranks exactly the pool frozen at closeIntake, so the order is recomputable from poolOf
        bytes32[] memory pool = st.frozenPools[roundId];
        bytes32[] memory ordered = ISelectionModule(r.selector).rank(roundId, pool);
        if (ordered.length != pool.length) revert STR_ModuleOrder();
        bool[] memory seen = new bool[](pool.length);
        for (uint256 i = 0; i < ordered.length; i++) {
            uint256 j = 0;
            while (j < pool.length && (pool[j] != ordered[i] || seen[j])) j++;
            if (j == pool.length) revert STR_ModuleOrder();
            seen[j] = true;
        }
        r.rankRoot = keccak256(abi.encodePacked(ordered));
        bytes32 ruleRef = keccak256(abi.encode(r.selector, r.poolRoot, r.inputsRoot));
        T.RoleQuota[] storage q = st.quotas[roundId];
        uint32[] memory taken = new uint32[](q.length);
        for (uint256 i = 0; i < ordered.length; i++) {
            T.Placement storage p = st.placements[ordered[i]];
            if (!S.inPool(p)) continue;   // expired or withdrawn since the freeze: passed over, takes no quota
            uint256 qi = st.quotaIndex[roundId][p.roleId] - 1;
            T.Selection s;
            if (p.groupId != bytes32(0)) s = T.Selection.CONDITIONAL;
            else if (q[qi].max == 0 || taken[qi] < q[qi].max) { s = T.Selection.DELIVERABLE; taken[qi] += 1; }
            else s = T.Selection.WAITLISTED;
            p.state = T.PlacementState.SELECTED; p.selection = s; p.ruleRef = ruleRef; p.selectedAt = uint64(block.timestamp);
            emit Selected(ordered[i], roundId, s, ruleRef, r.selector);
        }
        r.state = T.RoundState.DELIVERING;
        emit Ranked(roundId, r.rankRoot);
        emit SelectionClosed(roundId);
    }

    // ------------------------------------------------------------------ delivery

    function deliver(S.Store storage st, bytes32 placementId) external {
        T.Placement storage p = st.placement(placementId);
        if (p.selection == T.Selection.CONDITIONAL) revert STR_ConditionalOnly();
        (T.Call storage c, T.Round storage r) = preDeliver(st, p);
        (T.DeliveryKind kind, uint256 epoch) = IPlacementSink(c.sink).place(placing(st, c, r, placementId, p, address(0)));
        record(st, placementId, p, c, r, kind, kind == T.DeliveryKind.INCUMBENT ? T.DeliveryMethod.INCUMBENT : T.DeliveryMethod.ADMIT,
               epoch, bytes32(0));
    }

    function deliverGroup(S.Store storage st, bytes32[] calldata ids) external {
        if (ids.length < 2) revert STR_GroupUnmet();
        for (uint256 i = 0; i < ids.length; i++) {
            T.Placement storage p = st.placement(ids[i]);
            if (p.groupId == bytes32(0) || p.selection != T.Selection.CONDITIONAL) revert STR_GroupUnmet();
            uint256 same;
            for (uint256 j = 0; j < ids.length; j++) {
                if (j != i && ids[j] == ids[i]) revert STR_SelectionShape();
                if (st.placements[ids[j]].groupId == p.groupId) same++;
            }
            if (same < p.groupSize) revert STR_GroupUnmet();
        }
        for (uint256 i = 0; i < ids.length; i++) {
            T.Placement storage p = st.placements[ids[i]];
            (T.Call storage c, T.Round storage r) = preDeliver(st, p);
            (T.DeliveryKind kind, uint256 epoch) = IPlacementSink(c.sink).place(placing(st, c, r, ids[i], p, address(0)));
            if (kind != T.DeliveryKind.SEATED) revert STR_GroupNotNew();
            record(st, ids[i], p, c, r, kind, T.DeliveryMethod.ADMIT, epoch, bytes32(0));
        }
    }

    function deliverSubstitute(S.Store storage st, bytes32 placementId, bytes32 previousId) external {
        T.Placement storage p = st.placement(placementId);
        if (p.selection == T.Selection.CONDITIONAL) revert STR_ConditionalOnly();
        (T.Call storage c, T.Round storage r) = preDeliver(st, p);
        T.Placement storage q = st.placements[previousId];
        if (q.state != T.PlacementState.DELIVERED || st.rounds[q.roundId].callId != r.callId || q.roleId != p.roleId) {
            revert STR_NotPredecessor();
        }
        if (q.supersededBy != bytes32(0)) revert STR_Superseded();
        if (!st.lapseStanding(q)) revert STR_NoLapse();
        uint256 epoch = IPlacementSink(c.sink).substitute(placing(st, c, r, placementId, p, q.account));
        q.supersededBy = placementId;
        address bond = st.rounds[q.roundId].bond;
        if (bond != address(0)) IBondModule(bond).release(previousId);
        record(st, placementId, p, c, r, T.DeliveryKind.SEATED, T.DeliveryMethod.SUBSTITUTE, epoch, previousId);
    }

    // ------------------------------------------------------------------ terms after delivery

    /// The call's recruiter offers new terms and a new action root for a delivered placement, naming the
    /// terms version they replace. A zero terms hash withdraws the open offer. For a DELEGATED call the
    /// recruiter must still hold the mandate it opened the call under.
    function offerTerms(S.Store storage st, bytes32 placementId, uint32 baseVersion, bytes32 termsHash, bytes32 actionRoot)
        external
    {
        T.Placement storage p = st.placement(placementId);
        T.Call storage c = st.calls[st.rounds[p.roundId].callId];
        if (msg.sender != c.recruiter) revert STR_NotRecruiter();
        if (c.retiredAt != 0) revert STR_CallRetired();
        if (c.mandate == T.Mandate.DELEGATED) {
            T.Mandate_ storage m = st.mandates[c.mandateId];
            if (m.recruiter != msg.sender || m.revoked || (m.until != 0 && block.timestamp > m.until)) revert STR_MandateNotHeld();
        }
        if (p.state != T.PlacementState.DELIVERED || p.supersededBy != bytes32(0)) revert STR_NotDelivered();
        if (baseVersion != p.termsVersion) revert STR_StaleTermsVersion();
        if (termsHash == bytes32(0)) delete st.termsOffers[placementId];
        else st.termsOffers[placementId] = T.TermsOffer(baseVersion, termsHash, actionRoot);
        emit TermsOffered(placementId, baseVersion, termsHash, actionRoot);
    }

    /// The placement's account accepts the open offer, naming the version it replaces and exactly the terms
    /// and action root offered; the new terms apply atomically as the next version and the offer is spent.
    function reaffirm(S.Store storage st, bytes32 placementId, uint32 baseVersion, bytes32 termsHash, bytes32 actionRoot)
        external
    {
        T.Placement storage p = st.placement(placementId);
        if (msg.sender != p.account) revert STR_NotAccount();
        if (p.state != T.PlacementState.DELIVERED || p.supersededBy != bytes32(0)) revert STR_NotDelivered();
        if (baseVersion != p.termsVersion) revert STR_StaleTermsVersion();
        T.TermsOffer storage o = st.termsOffers[placementId];
        if (termsHash == bytes32(0) || o.termsHash != termsHash || o.actionRoot != actionRoot || o.baseVersion != baseVersion) {
            revert STR_NoTermsOffer();
        }
        bytes32 previous = p.termsHash;
        p.termsHash = termsHash; p.actionRoot = actionRoot; p.termsVersion = baseVersion + 1;
        delete st.termsOffers[placementId];
        emit Reaffirmed(placementId, baseVersion, previous, termsHash, actionRoot, p.termsVersion);
    }

    // ------------------------------------------------------------------ internals

    function preDeliver(S.Store storage st, T.Placement storage p) private view returns (T.Call storage c, T.Round storage r) {
        r = st.rounds[p.roundId];
        c = st.calls[r.callId];
        if (p.state != T.PlacementState.SELECTED) revert STR_NotDeliverable();
        if (p.selection != T.Selection.DELIVERABLE && p.selection != T.Selection.CONDITIONAL) revert STR_NotDeliverable();
        if (block.timestamp > p.expiresAt || block.timestamp > r.deliverUntil) revert STR_OfferExpired();
        if (r.intake == T.Intake.BATCH) { if (r.state != T.RoundState.DELIVERING) revert STR_WrongRoundState(); }
        else if (r.state != T.RoundState.OPEN) revert STR_WrongRoundState();
        if (c.retiredAt != 0) revert STR_CallRetired();
        if (c.source != address(0)) S.requireTaskLive(c.task, c.source);
        T.RoleQuota storage q = st.quotas[p.roundId][st.quotaIndex[p.roundId][p.roleId] - 1];
        if (q.max != 0 && st.deliveredRole[p.roundId][p.roleId] >= q.max) revert STR_NotDeliverable();
    }

    function placing(S.Store storage st, T.Call storage c, T.Round storage r, bytes32 placementId, T.Placement storage p,
                     address previous) private view returns (IPlacementSink.Placing memory)
    {
        return IPlacementSink.Placing({
            callId: r.callId, placementId: placementId, swarmId: c.swarmId, account: p.account, roleId: p.roleId,
            phase: r.phase, previous: previous, charterHash: st.charterHashes[placementId],
            charterDeadline: st.charterDeadlines[placementId], charterSig: st.charterSigs[placementId]
        });
    }

    function record(S.Store storage st, bytes32 placementId, T.Placement storage p, T.Call storage c, T.Round storage r,
                    T.DeliveryKind kind, T.DeliveryMethod method, uint256 epoch, bytes32 previous) private
    {
        if (r.bond != address(0)) IBondModule(r.bond).lock(placementId, p.account, p.termsHash);
        p.state = T.PlacementState.DELIVERED; p.kind = kind; p.method = method; p.seatEpoch = epoch; p.phase = r.phase;
        p.deliveredAt = uint64(block.timestamp); p.termsVersion = 1; p.previous = previous;
        r.deliveredCount += 1;
        st.deliveredRole[p.roundId][p.roleId] += 1;
        st.delivered[r.callId].push(placementId);
        emit PlacementDelivered(placementId, r.callId, p.account, p.roleId, kind, method, c.swarmId, epoch, r.phase, previous);
    }
}
