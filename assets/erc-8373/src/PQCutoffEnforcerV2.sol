// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {IPQAnchorRegistry, IPQCompanionVerifier, PQReason} from "./IPQKeyBindingConsumer.sol";
import {PQCutoffEnforcer} from "./PQCutoffEnforcer.sol";

/// @title A reference ERC-8373 cutoff enforcer for the `pq_key_binding.v2` profile
/// @notice `pq_key_binding.v1` plus the holder date. `C_eff = min(C, H)`, or `C` when `H` is absent.
/// @dev    A statement with `holder_cutoff` S and anchor time A applies to an artifact anchored at t
///         only if A < t, and then takes effect at max(S, A). H is the earliest such value in the
///         chain. Superseded and revoked statements still count, so neither rotation nor revocation
///         relaxes a holder date, and H can only make `C` earlier. This is the rule
///         `cutoff_enforce.py` applies under v2 and `pq-key-binding-v2.holder-cutoff-vectors.json`
///         pins.
contract PQCutoffEnforcerV2 is PQCutoffEnforcer {
    constructor(
        uint64 cutoff_,
        IPQAnchorRegistry anchorRegistry_,
        IPQCompanionVerifier companionVerifier_,
        address classicalAddress_,
        address identityRegistry_,
        uint256 agentId_
    ) PQCutoffEnforcer(cutoff_, anchorRegistry_, companionVerifier_, classicalAddress_, identityRegistry_, agentId_) {}

    function profile() public pure override returns (string memory) {
        return "pq_key_binding.v2";
    }

    /// @notice The holder date for an artifact anchored at `anchorTime`, if one applies.
    function holderDateAt(uint64 anchorTime) public view returns (bool applicable, uint64 h) {
        for (uint256 i = 0; i < _chain.length; i++) {
            Binding storage b = _chain[i];
            // Only statements anchored strictly before the artifact, so a later statement cannot
            // reach back. An un-anchored statement has no time and cannot apply.
            if (!b.holderDeclared || !b.anchored || b.anchorTime >= anchorTime) continue;
            // A date declared before its own anchor takes effect at that anchor, never earlier.
            uint64 d = b.holderCutoff > b.anchorTime ? b.holderCutoff : b.anchorTime;
            if (!applicable || d < h) (applicable, h) = (true, d);
        }
    }

    /// @dev Resolution as of the artifact's anchor time `t`: only bindings and revocations anchored
    ///      at or before `t` take part. A malformation is flagged on the later statement that
    ///      creates it, so it reaches only artifacts anchored at or after that statement. With no
    ///      anchored binding on record at `t` the artifact is pre_baseline: the earliest-anchored
    ///      binding is read for that classification only, unrevoked and with its anchor as B, and
    ///      since its anchor is after `t` that is always pre_baseline. Nothing on record leaves
    ///      `earliestActivation` at its maximum, which is that case.
    function _resolve(uint64 t) internal view override returns (bytes32, PQReason) {
        if (!chainLoaded) return (bytes32(0), PQReason.ChainUnavailable);
        if (_chain.length == 0) return (bytes32(0), PQReason.NoBindingsInChain);

        bool anyAnchored;
        uint64 earliestActivation = type(uint64).max;
        for (uint256 i = 0; i < _chain.length; i++) {
            Binding storage b = _chain[i];
            if (!b.anchored) continue;
            anyAnchored = true;
            if (b.anchorTime > t) continue;
            if (b.malformed) return (bytes32(0), PQReason.ChainMalformed);
            if (b.revokedAt != 0 && b.revokedAt <= t && b.revokedAt < b.activatedAt) {
                return (bytes32(0), PQReason.ChainMalformed);
            }
            if (b.activatedAt < earliestActivation) earliestActivation = b.activatedAt;
        }

        if (!anyAnchored) return (bytes32(0), PQReason.BindingAnchorUnavailable);
        if (t < earliestActivation) return (bytes32(0), PQReason.PreBaseline);

        for (uint256 i = _chain.length; i > 0; i--) {
            Binding storage b = _chain[i - 1];
            if (!b.anchored || b.anchorTime > t || b.activatedAt > t) continue;
            if (b.revokedAt != 0 && b.revokedAt <= t) return (bytes32(0), PQReason.NoInForceBinding);
            return (b.contentAddress, PQReason.ResolvedAtAnchorTime);
        }
        return (bytes32(0), PQReason.NoInForceBinding);
    }

    function _effectiveCutoff(uint64 anchorTime) internal view override returns (uint64) {
        (bool applicable, uint64 h) = holderDateAt(anchorTime);
        return applicable && h < cutoff ? h : cutoff;
    }
}
