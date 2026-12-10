// SPDX-License-Identifier: BSD-3-Clause
pragma solidity 0.8.36;

import {TrustKernelTypes} from "../generated/IERCTrustKernel.sol";

/// @notice Implementation-only records of the T-REX v5 adapter profiles.
/// @dev None of these structs is a kernel hash preimage. The kernel wire format (requests, receipts,
///      records returned by the kernel views) lives in the generated kernel types.
library TrexV5ProfileTypes {
    /// @dev One declared entry of the exact import manifest: the upstream frozen amount and address
    ///      freeze flag an account carries at the seal. Entries are sorted by strictly increasing
    ///      account and every entry declares nonzero state. The manifest proves only the correctness of
    ///      included entries; an empty manifest does not prove that the upstream has no legacy state.
    struct ImportEntry {
        address account;
        uint256 frozenAmount;
        bool restricted;
    }

    /// @dev Versioned configuration of one upstream contract.
    struct DependencyBinding {
        address dependency;
        bytes32 runtimeCodeHash;
        bytes32 bindingHash;
        uint64 epoch;
    }

    struct Authority {
        address account;
        uint64 epoch;
        bool active;
    }

    struct Movement {
        address from;
        address to;
        uint256 amount;
        uint8 kind;
    }

    /// @dev Adapter-owned upstream state of one account: the absolute frozen target, the frozen
    ///      amount the adapter last verified upstream, and the address freeze flag.
    struct OwnedState {
        uint256 frozenTarget;
        uint256 appliedFrozen;
        bool restricted;
    }

    /// @dev Per-subject live head of an overlay family (FREEZE or RESTRICT). The head is identified by
    ///      the action itself; the action record and the effect record are immutable once written, so
    ///      no separate hash of their fields is stored.
    struct EffectHead {
        bytes32 actionId;
        uint64 generation;
    }

    /// @dev Per-action position in the owning case's amendment chain.
    struct EffectRecord {
        bytes32 parentActionId;
        uint64 generation;
    }

    /// @dev Per-case custody opened by SEIZE and closed by RELEASE or a custody disposition.
    struct CustodyRecord {
        address custodian;
        address declaredPriorHolder;
        address holderIdentity;
        uint256 encumberedAmount;
        bytes32 actionId;
        bool active;
    }

    struct SealState {
        bool active;
        uint64 epoch;
        bytes32 root;
        bytes32 manifestHash;
        bytes32 identityImplementationHash;
        bytes32 policyImplementationHash;
        mapping(TrustKernelTypes.BindingKind => DependencyBinding) bindings;
    }

    struct RuleState {
        mapping(address => OwnedState) owned;
        mapping(bytes32 => TrustKernelTypes.ActionRecord) actions;
        mapping(bytes32 => TrustKernelTypes.CaseRecord) cases;
        mapping(bytes32 => EffectRecord) effects;
        mapping(address => EffectHead) freezeHeads;
        mapping(address => EffectHead) restrictionHeads;
    }
}
