// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {STRTypes as T} from "./STRTypes.sol";
import "./STRErrors.sol";
import {IRecruitmentRegistry} from "./interfaces/IRecruitmentRegistry.sol";
import {IPlacementSink} from "./interfaces/IPlacementSink.sol";
import {IObligationSource, IScreeningModule, IBondModule} from "./interfaces/IModules.sol";
import {SignatureChecker} from "./libraries/SignatureChecker.sol";
import {STRStore as S} from "./libraries/STRStore.sol";
import {PlacementLib} from "./libraries/PlacementLib.sol";

/// @title  RecruitmentRegistry — Swarm Task Recruitment reference kernel (v0.1)
/// @notice Records mandates, calls, rounds and placements; executes the named transitions; holds
///         no value and opens no seat itself. Selection and delivery live in the linked
///         PlacementLib and run in this contract's context. See IRecruitmentRegistry.
contract RecruitmentRegistry is IRecruitmentRegistry {
    using SignatureChecker for address;
    using S for S.Store;

    S.Store internal st;

    bytes32 private constant DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 private constant ASSENT_TYPEHASH = keccak256(
        "Assent(bytes32 roundId,address account,bytes32 roleId,bytes32 termsHash,bytes32 dataHash,bytes32 actionRoot,"
        "uint256 bid,bytes32 groupId,uint16 groupSize,uint64 expiresAt,bool revocable,bytes32 charterHash,uint256 charterDeadline,"
        "bytes charterSig,uint256 nonce,uint256 deadline)");

    // ------------------------------------------------------------------ mandate

    function mandateIdOf(T.TaskRef calldata task, address source, address recruiter, bytes32 scopeHash) public view returns (bytes32) {
        return keccak256(abi.encode(block.chainid, address(this), task, source, recruiter, scopeHash));
    }

    function registerMandate(T.TaskRef calldata task, address source, address recruiter, bytes32 scopeHash, uint64 until)
        external returns (bytes32 mandateId)
    {
        if (source == address(0) || recruiter == address(0)) revert STR_ZeroAddress();
        if (IObligationSource(source).publisherOf(task) != msg.sender) revert STR_NotPublisher();
        S.requireTaskLive(task, source);
        mandateId = mandateIdOf(task, source, recruiter, scopeHash);
        T.Mandate_ storage m = st.mandates[mandateId];
        m.task = task; m.source = source; m.recruiter = recruiter; m.scopeHash = scopeHash; m.until = until;
        m.registeredAt = uint64(block.timestamp); m.revoked = false;
        emit MandateRegistered(mandateId, recruiter, task.target, task.id, task.version, task.taskHash, scopeHash, until, msg.sender);
    }

    function revokeMandate(bytes32 mandateId) external {
        T.Mandate_ storage m = st.mandates[mandateId];
        if (m.registeredAt == 0) revert STR_UnknownMandate();
        if (IObligationSource(m.source).publisherOf(m.task) != msg.sender) revert STR_NotPublisher();
        m.revoked = true;
        emit MandateRevoked(mandateId, msg.sender);
    }

    function getMandate(bytes32 mandateId) external view returns (T.Mandate_ memory) { return st.mandates[mandateId]; }

    // ------------------------------------------------------------------ call

    function openCall(T.CallInput calldata input) external returns (bytes32 callId) {
        if (input.sink == address(0)) revert STR_ZeroAddress();
        if (input.swarmId == bytes32(0) || input.requirementHash == bytes32(0)) revert STR_ZeroHash();
        if (input.requirement.length == 0) revert STR_RequirementShape();
        if (input.source != address(0)) S.requireTaskLive(input.task, input.source);
        if (input.mandate == T.Mandate.DELEGATED) {
            T.Mandate_ storage m = st.mandates[input.mandateId];
            if (m.registeredAt == 0) revert STR_UnknownMandate();
            if (m.recruiter != msg.sender || m.revoked || (m.until != 0 && block.timestamp > m.until)) revert STR_MandateNotHeld();
            if (keccak256(abi.encode(m.task, m.source)) != keccak256(abi.encode(input.task, input.source))) revert STR_MandateTaskMismatch();
        } else if (input.mandateId != bytes32(0)) {
            revert STR_MandateTaskMismatch();
        }
        callId = keccak256(abi.encode(block.chainid, address(this), ++st.callNonce));
        T.Call storage c = st.calls[callId];
        c.recruiter = msg.sender; c.task = input.task; c.source = input.source; c.mandate = input.mandate;
        c.mandateId = input.mandateId; c.sink = input.sink; c.swarmId = input.swarmId;
        c.requirementHash = input.requirementHash; c.uri = input.uri; c.openedAt = uint64(block.timestamp);
        for (uint256 i = 0; i < input.requirement.length; i++) {
            if (input.requirement[i].roleId == bytes32(0)) revert STR_RequirementShape();
            st.requirements[callId].push(input.requirement[i]);
        }
        emit CallOpened(callId, msg.sender, input.task.target, input.task.id, input.task.version, input.task.taskHash,
                        input.mandate, input.mandateId, input.sink, input.swarmId, input.requirementHash);
    }

    function retireCall(bytes32 callId) external {
        T.Call storage c = st.call(callId);
        if (c.retiredAt != 0) revert STR_CallRetired();
        if (msg.sender != c.recruiter) {
            bool cause = IPlacementSink(c.sink).rosterGone(c.swarmId);
            if (!cause && c.source != address(0)) {
                (bool exists,,, bool cancelled) = IObligationSource(c.source).status(c.task);
                cause = !exists || cancelled;
            }
            if (!cause) revert STR_NoRetireCause();
        }
        if (c.liveRound != bytes32(0)) _closeRound(c.liveRound, true);
        c.retiredAt = uint64(block.timestamp);
        bytes32[] storage ds = st.delivered[callId];
        for (uint256 i = 0; i < ds.length; i++) {
            T.Placement storage p = st.placements[ds[i]];
            address bond = st.rounds[p.roundId].bond;
            if (bond != address(0) && p.supersededBy == bytes32(0)) IBondModule(bond).release(ds[i]);
        }
        emit CallRetired(callId, msg.sender);
    }

    function getCall(bytes32 callId) external view returns (T.Call memory) { return st.calls[callId]; }
    function requirementOf(bytes32 callId) external view returns (T.RoleQuota[] memory) { return st.requirements[callId]; }
    function deliveredOf(bytes32 callId) external view returns (bytes32[] memory) { return st.delivered[callId]; }

    function coverageMet(bytes32 callId) external view returns (bool met, bytes32[] memory missing) {
        T.Call storage c = st.calls[callId];
        T.RoleQuota[] storage req = st.requirements[callId];
        uint32[] memory held = new uint32[](req.length);
        bytes32[] storage ds = st.delivered[callId];
        for (uint256 i = 0; i < ds.length; i++) {
            T.Placement storage p = st.placements[ds[i]];
            if (p.supersededBy != bytes32(0)) continue;
            if (!IPlacementSink(c.sink).seatHeld(c.swarmId, p.account, p.roleId, p.seatEpoch)) continue;
            for (uint256 r = 0; r < req.length; r++) if (req[r].roleId == p.roleId) { held[r] += 1; break; }
        }
        uint256 n;
        for (uint256 r = 0; r < req.length; r++) if (held[r] < req[r].min) n++;
        missing = new bytes32[](n);
        uint256 k;
        for (uint256 r = 0; r < req.length; r++) if (held[r] < req[r].min) missing[k++] = req[r].roleId;
        met = n == 0;
    }

    // ------------------------------------------------------------------ round

    function openRound(bytes32 callId, T.RoundInput calldata input) external returns (bytes32 roundId) {
        T.Call storage c = st.call(callId);
        if (msg.sender != c.recruiter) revert STR_NotRecruiter();
        if (c.retiredAt != 0) revert STR_CallRetired();
        if (c.liveRound != bytes32(0)) revert STR_RoundLive();
        if (input.policyHash == bytes32(0) || input.termsHash == bytes32(0)) revert STR_ZeroHash();
        if (input.assentUntil <= block.timestamp || input.deliverUntil < input.assentUntil) revert STR_WindowShape();
        if (input.roles.length == 0) revert STR_NoRoles();
        if (input.selector == address(0)) revert STR_SelectorShape();
        if (input.selectorKind == T.SelectorKind.MODULE && input.intake != T.Intake.BATCH) revert STR_SelectorShape();
        c.roundCount += 1;
        roundId = keccak256(abi.encode(callId, c.roundCount));
        T.Round storage r = st.rounds[roundId];
        r.callId = callId; r.index = c.roundCount; r.state = T.RoundState.OPEN;
        r.policyHash = input.policyHash; r.termsHash = input.termsHash; r.intake = input.intake;
        r.selectorKind = input.selectorKind; r.selector = input.selector; r.screen = input.screen; r.bond = input.bond;
        r.observer = input.observer == address(0) ? c.recruiter : input.observer;
        r.assentUntil = input.assentUntil; r.deliverUntil = input.deliverUntil; r.cureWindow = input.cureWindow;
        r.phase = input.phase; r.openedAt = uint64(block.timestamp);
        for (uint256 i = 0; i < input.roles.length; i++) {
            if (input.roles[i].roleId == bytes32(0) || st.quotaIndex[roundId][input.roles[i].roleId] != 0) revert STR_RequirementShape();
            st.quotas[roundId].push(input.roles[i]);
            st.quotaIndex[roundId][input.roles[i].roleId] = i + 1;
        }
        c.liveRound = roundId;
        emit RoundOpened(roundId, callId, c.roundCount, input.policyHash, input.termsHash, input.intake, input.selectorKind,
                         input.selector, input.phase);
    }

    function closeIntake(bytes32 roundId) external { PlacementLib.closeIntake(st, roundId); }

    function closeSelection(bytes32 roundId) external {
        T.Round storage r = st.round(roundId);
        if (r.state != T.RoundState.SELECTING) revert STR_WrongRoundState();
        if (r.selectorKind != T.SelectorKind.ADDRESS || msg.sender != r.selector) revert STR_NotSelector();
        r.state = T.RoundState.DELIVERING;
        emit SelectionClosed(roundId);
    }

    function closeRound(bytes32 roundId) external {
        T.Round storage r = st.round(roundId);
        if (r.state == T.RoundState.CLOSED) revert STR_WrongRoundState();
        bool recruiter = msg.sender == st.calls[r.callId].recruiter;
        if (!recruiter && block.timestamp <= r.deliverUntil) revert STR_BeforeDeadline();
        _closeRound(roundId, recruiter);
    }

    function _closeRound(bytes32 roundId, bool byRecruiter) private {
        T.Round storage r = st.rounds[roundId];
        T.RoleQuota[] storage q = st.quotas[roundId];
        bool filled = true;
        for (uint256 i = 0; i < q.length; i++) if (st.deliveredRole[roundId][q[i].roleId] < q[i].min) { filled = false; break; }
        T.RoundOutcome o;
        if (r.deliveredCount == 0) o = byRecruiter ? T.RoundOutcome.CANCELLED : T.RoundOutcome.UNFILLED;
        else o = filled ? T.RoundOutcome.FILLED : T.RoundOutcome.PARTIAL;
        r.state = T.RoundState.CLOSED; r.outcome = o; r.closedAt = uint64(block.timestamp);
        st.calls[r.callId].liveRound = bytes32(0);
        emit RoundClosed(roundId, o, r.deliveredCount);
    }

    function getRound(bytes32 roundId) external view returns (T.Round memory) { return st.rounds[roundId]; }
    function roleQuotasOf(bytes32 roundId) external view returns (T.RoleQuota[] memory) { return st.quotas[roundId]; }
    function placementsOf(bytes32 roundId) external view returns (bytes32[] memory) { return st.roundPlacements[roundId]; }
    function deliveredInRole(bytes32 roundId, bytes32 roleId) external view returns (uint32) { return st.deliveredRole[roundId][roleId]; }
    function poolOf(bytes32 roundId) external view returns (bytes32[] memory) {
        return st.rounds[roundId].poolRoot != bytes32(0) ? st.frozenPools[roundId] : st.pool(roundId);
    }

    // ------------------------------------------------------------------ assent

    function placementIdOf(bytes32 roundId, address account) public pure returns (bytes32) {
        return keccak256(abi.encode(roundId, account));
    }

    function nonces(address account) external view returns (uint256) { return st.nonces[account]; }

    function assent(T.AssentInput calldata input) external returns (bytes32 placementId) {
        return _assent(input, msg.sender, false);
    }

    function assentBySig(T.AssentInput calldata input, address account, uint256 deadline, bytes calldata signature)
        external returns (bytes32 placementId)
    {
        if (block.timestamp > deadline) revert STR_SignatureExpired();
        bytes32 digest = assentDigest(input, account, deadline);
        if (!account.isValid(digest, signature)) revert STR_BadSignature();
        st.nonces[account] += 1;
        return _assent(input, account, true);
    }

    function assentDigest(T.AssentInput calldata input, address account, uint256 deadline) public view returns (bytes32) {
        bytes32 domain = keccak256(abi.encode(DOMAIN_TYPEHASH, keccak256("STR"), keccak256("1"), block.chainid, address(this)));
        bytes32 structHash = keccak256(abi.encode(ASSENT_TYPEHASH, input.roundId, account, input.roleId, input.termsHash,
            input.dataHash, input.actionRoot, input.bid, input.groupId, input.groupSize, input.expiresAt, input.revocable,
            input.charterHash, input.charterDeadline, keccak256(input.charterSig), st.nonces[account], deadline));
        return keccak256(abi.encodePacked("\x19\x01", domain, structHash));
    }

    function _assent(T.AssentInput calldata input, address account, bool signed) private returns (bytes32 placementId) {
        T.Round storage r = st.round(input.roundId);
        if (r.state != T.RoundState.OPEN) revert STR_WrongRoundState();
        if (block.timestamp > r.assentUntil) revert STR_AfterDeadline();
        if (input.termsHash != r.termsHash) revert STR_TermsMismatch();
        if (st.quotaIndex[input.roundId][input.roleId] == 0) revert STR_UnknownRole();
        if (input.expiresAt <= block.timestamp) revert STR_ExpiryShape();
        if ((input.groupId == bytes32(0)) != (input.groupSize == 0) || input.groupSize == 1) revert STR_GroupShape();
        placementId = placementIdOf(input.roundId, account);
        T.Placement storage p = st.placements[placementId];
        if (p.state != T.PlacementState.NONE && p.state != T.PlacementState.WITHDRAWN && p.state != T.PlacementState.EXPIRED) {
            revert STR_AlreadyAssented();
        }
        if (p.state == T.PlacementState.NONE) st.roundPlacements[input.roundId].push(placementId);
        r.assentCount += 1;
        p.roundId = input.roundId; p.account = account; p.roleId = input.roleId; p.termsHash = input.termsHash;
        p.dataHash = input.dataHash; p.actionRoot = input.actionRoot; p.bid = input.bid; p.groupId = input.groupId;
        p.groupSize = input.groupSize; p.expiresAt = input.expiresAt; p.revocable = input.revocable;
        p.state = T.PlacementState.ASSENTED; p.selection = T.Selection.NONE; p.ruleRef = bytes32(0);
        p.assentedAt = uint64(block.timestamp); p.selectedAt = 0;
        if (input.charterHash != bytes32(0)) {
            st.charterHashes[placementId] = input.charterHash;
            st.charterDeadlines[placementId] = input.charterDeadline;
            st.charterSigs[placementId] = input.charterSig;
        } else {
            delete st.charterHashes[placementId]; delete st.charterDeadlines[placementId]; delete st.charterSigs[placementId];
        }
        emit Assented(placementId, input.roundId, account, input.roleId, input.dataHash, input.actionRoot, input.bid,
                      input.groupId, input.groupSize, input.expiresAt, signed);
        if (r.screen == address(0)) { p.screen = T.Screen.PASS; return placementId; }
        (T.Screen v, bytes32 reason) = IScreeningModule(r.screen).screen(p.roundId, p.roleId, p.account, p.dataHash);
        if (v == T.Screen.FAIL || v == T.Screen.PENDING) revert STR_ScreenFailed();
        p.screen = v;
        emit Screened(placementId, v, reason);
    }

    function rescreen(bytes32 placementId) external {
        T.Placement storage p = st.placement(placementId);
        T.Round storage r = st.rounds[p.roundId];
        if (p.state != T.PlacementState.ASSENTED || p.screen != T.Screen.DEFERRED) revert STR_WrongPlacementState();
        if (r.state != T.RoundState.OPEN) revert STR_WrongRoundState();
        (T.Screen v, bytes32 reason) = IScreeningModule(r.screen).screen(p.roundId, p.roleId, p.account, p.dataHash);
        p.screen = (v == T.Screen.PASS || v == T.Screen.DEFERRED) ? v : T.Screen.FAIL;
        emit Screened(placementId, p.screen, reason);
    }

    function withdraw(bytes32 placementId) external {
        T.Placement storage p = st.placement(placementId);
        if (msg.sender != p.account) revert STR_NotAccount();
        if (p.state != T.PlacementState.ASSENTED && p.state != T.PlacementState.SELECTED) revert STR_WrongPlacementState();
        if (!p.revocable && block.timestamp <= p.expiresAt) revert STR_NotRevocable();
        p.state = T.PlacementState.WITHDRAWN;
        emit Withdrawn(placementId);
    }

    function expire(bytes32 placementId) external {
        T.Placement storage p = st.placement(placementId);
        if (p.state != T.PlacementState.ASSENTED && p.state != T.PlacementState.SELECTED) revert STR_WrongPlacementState();
        T.Round storage r = st.rounds[p.roundId];
        bool over = block.timestamp > p.expiresAt || block.timestamp > r.deliverUntil || r.state == T.RoundState.CLOSED;
        if (!over) revert STR_BeforeDeadline();
        p.state = T.PlacementState.EXPIRED;
        emit PlacementExpired(placementId);
    }

    // ------------------------------------------------------------------ selection and delivery (PlacementLib)

    function select(bytes32 roundId, bytes32[] calldata ids, T.Selection[] calldata sel, bytes32 ruleRef) external {
        PlacementLib.select(st, roundId, ids, sel, ruleRef);
    }
    function selectByModule(bytes32 roundId) external { PlacementLib.selectByModule(st, roundId); }
    function deliver(bytes32 placementId) external { PlacementLib.deliver(st, placementId); }
    function deliverGroup(bytes32[] calldata ids) external { PlacementLib.deliverGroup(st, ids); }
    function deliverSubstitute(bytes32 placementId, bytes32 previousId) external { PlacementLib.deliverSubstitute(st, placementId, previousId); }

    // ------------------------------------------------------------------ receipt

    function getPlacement(bytes32 placementId) external view returns (T.Placement memory) { return st.placements[placementId]; }

    function charterSigOf(bytes32 placementId) external view returns (bytes32, uint256, bytes memory) {
        return (st.charterHashes[placementId], st.charterDeadlines[placementId], st.charterSigs[placementId]);
    }

    function seatHeld(bytes32 placementId) public view returns (bool) {
        T.Placement storage p = st.placements[placementId];
        if (p.state != T.PlacementState.DELIVERED || p.supersededBy != bytes32(0)) return false;
        T.Call storage c = st.calls[st.rounds[p.roundId].callId];
        if (c.retiredAt != 0) return false;
        return IPlacementSink(c.sink).seatHeld(c.swarmId, p.account, p.roleId, p.seatEpoch);
    }

    function authorizedFor(bytes32 placementId, bytes32 actionRef, bytes32[] calldata proof)
        external view returns (bool authorized, uint32 termsVersion, bool charterCurrent)
    {
        T.Placement storage p = st.placements[placementId];
        termsVersion = p.termsVersion;
        if (!seatHeld(placementId)) return (false, termsVersion, false);
        T.Call storage c = st.calls[st.rounds[p.roundId].callId];
        charterCurrent = IPlacementSink(c.sink).acceptanceCurrent(c.swarmId, p.account);
        bytes32 node = keccak256(abi.encodePacked(actionRef));
        for (uint256 i = 0; i < proof.length; i++) {
            node = node <= proof[i] ? keccak256(abi.encodePacked(node, proof[i])) : keccak256(abi.encodePacked(proof[i], node));
        }
        authorized = node == p.actionRoot && p.actionRoot != bytes32(0);
    }

    function offerTerms(bytes32 placementId, uint32 baseVersion, bytes32 termsHash, bytes32 actionRoot) external {
        PlacementLib.offerTerms(st, placementId, baseVersion, termsHash, actionRoot);
    }

    function reaffirm(bytes32 placementId, uint32 baseVersion, bytes32 termsHash, bytes32 actionRoot) external {
        PlacementLib.reaffirm(st, placementId, baseVersion, termsHash, actionRoot);
    }

    function termsOfferOf(bytes32 placementId) external view returns (T.TermsOffer memory) { return st.termsOffers[placementId]; }

    // ------------------------------------------------------------------ response duty

    function reportLapse(bytes32 placementId, bytes32 dutyRef, bytes32 evidenceRef) external {
        T.Placement storage p = st.placement(placementId);
        if (p.state != T.PlacementState.DELIVERED || p.supersededBy != bytes32(0)) revert STR_NotDelivered();
        if (msg.sender != st.rounds[p.roundId].observer) revert STR_NotObserver();
        if (p.lapsedAt != 0) revert STR_LapseOpen();
        p.lapsedAt = uint64(block.timestamp); p.lapseRef = dutyRef;
        emit LapseReported(placementId, dutyRef, evidenceRef, msg.sender);
    }

    function cureLapse(bytes32 placementId, bytes32 evidenceRef) external {
        T.Placement storage p = st.placement(placementId);
        T.Round storage r = st.rounds[p.roundId];
        if (msg.sender != r.observer) revert STR_NotObserver();
        if (p.lapsedAt == 0) revert STR_NoLapse();
        if (block.timestamp > p.lapsedAt + r.cureWindow) revert STR_CureWindowOver();
        p.lapsedAt = 0; p.lapseRef = bytes32(0);
        emit LapseCured(placementId, evidenceRef, msg.sender);
    }

    function lapseStanding(bytes32 placementId) external view returns (bool) { return st.lapseStanding(st.placements[placementId]); }

    // ------------------------------------------------------------------ clock and ERC-165

    function clock() external view returns (uint48) { return uint48(block.timestamp); }
    function CLOCK_MODE() external pure returns (string memory) { return "mode=timestamp"; }

    function supportsInterface(bytes4 id) external pure returns (bool) {
        return id == type(IRecruitmentRegistry).interfaceId || id == 0x01ffc9a7;
    }
}
