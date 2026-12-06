// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {IPQAnchorRegistry, IPQCompanionVerifier} from "./IPQKeyBindingConsumer.sol";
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
        address classicalAddress_
    ) PQCutoffEnforcer(cutoff_, anchorRegistry_, companionVerifier_, classicalAddress_) {}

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

    function _effectiveCutoff(uint64 anchorTime) internal view override returns (uint64) {
        (bool applicable, uint64 h) = holderDateAt(anchorTime);
        return applicable && h < cutoff ? h : cutoff;
    }
}
