// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {STRTypes as T} from "../STRTypes.sol";
import "../STRErrors.sol";
import {IObligationSource} from "../interfaces/IModules.sol";

/// @title  STRStore — the kernel's storage layout and the internal reads shared by its libraries.
library STRStore {
    struct Store {
        mapping(bytes32 => T.Mandate_) mandates;
        mapping(bytes32 => T.Call) calls;
        mapping(bytes32 => T.RoleQuota[]) requirements;
        mapping(bytes32 => bytes32[]) delivered;                           // callId => delivered placements
        mapping(bytes32 => T.Round) rounds;
        mapping(bytes32 => T.RoleQuota[]) quotas;
        mapping(bytes32 => mapping(bytes32 => uint256)) quotaIndex;        // roundId => roleId => index + 1
        mapping(bytes32 => mapping(bytes32 => uint32)) deliveredRole;      // roundId => roleId => delivered
        mapping(bytes32 => bytes32[]) roundPlacements;                     // roundId => every placement assented
        mapping(bytes32 => T.Placement) placements;
        mapping(bytes32 => bytes) charterSigs;
        mapping(bytes32 => bytes32) charterHashes;
        mapping(bytes32 => uint256) charterDeadlines;
        mapping(address => uint256) nonces;
        mapping(bytes32 => bytes32[]) frozenPools;                         // roundId => pool frozen at closeIntake
        mapping(bytes32 => T.TermsOffer) termsOffers;                      // placementId => open terms offer
        uint256 callNonce;
    }

    function call(Store storage st, bytes32 callId) internal view returns (T.Call storage c) {
        c = st.calls[callId];
        if (c.openedAt == 0) revert STR_UnknownCall();
    }

    function round(Store storage st, bytes32 roundId) internal view returns (T.Round storage r) {
        r = st.rounds[roundId];
        if (r.openedAt == 0) revert STR_UnknownRound();
    }

    function placement(Store storage st, bytes32 placementId) internal view returns (T.Placement storage p) {
        p = st.placements[placementId];
        if (p.assentedAt == 0) revert STR_UnknownPlacement();
    }

    function requireTaskLive(T.TaskRef memory task, address source) internal view {
        (bool exists, uint64 version, bytes32 taskHash, bool cancelled) = IObligationSource(source).status(task);
        if (!exists || version != task.version || taskHash != task.taskHash) revert STR_TaskMismatch();
        if (cancelled) revert STR_TaskCancelled();
    }

    /// The frozen pool: assents standing, screened PASS, not expired, in assent order.
    function pool(Store storage st, bytes32 roundId) internal view returns (bytes32[] memory out) {
        bytes32[] storage all = st.roundPlacements[roundId];
        uint256 n;
        for (uint256 i = 0; i < all.length; i++) if (inPool(st.placements[all[i]])) n++;
        out = new bytes32[](n);
        uint256 k;
        for (uint256 i = 0; i < all.length; i++) if (inPool(st.placements[all[i]])) out[k++] = all[i];
    }

    function inPool(T.Placement storage p) internal view returns (bool) {
        return p.state == T.PlacementState.ASSENTED && p.screen == T.Screen.PASS && block.timestamp <= p.expiresAt;
    }

    function lapseStanding(Store storage st, T.Placement storage p) internal view returns (bool) {
        return p.lapsedAt != 0 && block.timestamp > p.lapsedAt + st.rounds[p.roundId].cureWindow;
    }
}
