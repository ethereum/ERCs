// SPDX-License-Identifier: BSD-3-Clause
pragma solidity 0.8.36;

import {IERCTrustKernel, TrustKernelTypes} from "../generated/IERCTrustKernel.sol";
import {TrustNativeDecision} from "../TrustNativeDecision.sol";
import {TrexV5ProfileTypes} from "./TrexV5ProfileTypes.sol";
import {ITrexV5Token, ITrexV5Compliance} from "./ITrexV5.sol";
import {TrexV5ProfileChecks} from "./TrexV5ProfileChecks.sol";

/// @dev Statically linked initialization and binding operations. All writes
///      target the storage references supplied by the adapter.
library TrexV5Sealing {
    uint16 private constant SEAL_INVALID = 302;
    uint16 private constant IMPORT_MISMATCH = 303;

    event RegulatoryStateImported(
        bytes32 indexed caseId,
        bytes32 indexed actionId,
        address indexed subject,
        uint8 family,
        uint256 frozenAmount,
        bool restricted
    );

    struct Configuration {
        bytes32 manifestHash;
        bytes32 tokenImplementationHash;
        bytes32 identityImplementationHash;
        bytes32 policyImplementationHash;
        bytes32 declaredIdentityRules;
    }

    struct SealContext {
        address token;
        address rule;
        address tracker;
        address governor;
        bool verifiedFull;
        TrexV5ProfileChecks checks;
    }

    function activate(
        TrexV5ProfileTypes.SealState storage seal,
        TrexV5ProfileTypes.RuleState storage state,
        SealContext calldata context,
        Configuration calldata configuration,
        TrexV5ProfileTypes.ImportEntry[] calldata entries
    ) external {
        ITrexV5Token upstream = ITrexV5Token(context.token);
        address registry = upstream.identityRegistry();
        address policy = upstream.compliance();
        if (
            seal.active || configuration.manifestHash == bytes32(0)
                || !context.checks.supportsSeal(context.token, registry, policy, context.rule, context.tracker)
                || (context.verifiedFull && (entries.length != 0 || upstream.totalSupply() != 0 || !upstream.paused()))
        ) revert IERCTrustKernel.TrustOperationalFailure(bytes32(0), SEAL_INVALID, _reference(context.token));

        seal.identityImplementationHash = configuration.identityImplementationHash;
        seal.policyImplementationHash = configuration.policyImplementationHash;
        bytes32 importHash = keccak256(abi.encode(entries));
        seal.epoch = 1;
        _bind(
            seal,
            context.checks,
            context.verifiedFull,
            TrustKernelTypes.BindingKind.IDENTITY,
            registry,
            configuration.declaredIdentityRules
        );
        _bind(seal, context.checks, context.verifiedFull, TrustKernelTypes.BindingKind.POLICY, policy, bytes32(0));
        seal.root = _root(seal);
        seal.manifestHash = context.verifiedFull
            ? configuration.manifestHash
            : keccak256(
                abi.encode(
                    context.token,
                    context.token.codehash,
                    context.rule,
                    context.rule.codehash,
                    context.tracker,
                    context.tracker.codehash,
                    seal.root,
                    configuration,
                    importHash
                )
            );
        _importEntries(state, context, entries, importHash);
        seal.active = true;
        if (!context.checks
                .liveTopology(
                    context.token,
                    registry,
                    policy,
                    context.rule,
                    context.tracker,
                    context.verifiedFull ? context.governor : address(0)
                )) {
            revert IERCTrustKernel.TrustOperationalFailure(bytes32(0), SEAL_INVALID, _reference(context.token));
        }
        _emitBinding(seal, TrustKernelTypes.BindingKind.POLICY, bytes32(0));
        _emitBinding(seal, TrustKernelTypes.BindingKind.IDENTITY, bytes32(0));
    }

    function rebind(
        TrexV5ProfileTypes.SealState storage seal,
        TrexV5ProfileChecks checks,
        bool verifiedFull,
        TrustKernelTypes.BindingKind kind,
        bytes32 declaredIdentityRules
    ) external {
        if (kind != TrustKernelTypes.BindingKind.IDENTITY && kind != TrustKernelTypes.BindingKind.POLICY) {
            revert IERCTrustKernel.TrustInvalidCommand(bytes32(0), 6);
        }
        TrexV5ProfileTypes.DependencyBinding storage previous = seal.bindings[kind];
        bytes32 previousHash = previous.bindingHash;
        _bind(seal, checks, verifiedFull, kind, previous.dependency, declaredIdentityRules);
        seal.root = _root(seal);
        seal.epoch += 1;
        _emitBinding(seal, kind, previousHash);
    }

    function _bind(
        TrexV5ProfileTypes.SealState storage seal,
        TrexV5ProfileChecks checks,
        bool verifiedFull,
        TrustKernelTypes.BindingKind kind,
        address dependency,
        bytes32 declaredRules
    ) private {
        TrexV5ProfileTypes.DependencyBinding storage binding = seal.bindings[kind];
        bool identity = kind == TrustKernelTypes.BindingKind.IDENTITY;
        bytes32 configuration = identity
            ? checks.identityConfiguration(dependency, declaredRules)
            : keccak256(abi.encode(ITrexV5Compliance(dependency).getModules()));
        bytes32 codeHash = dependency.codehash;
        uint64 epoch = binding.epoch + 1;
        binding.dependency = dependency;
        binding.runtimeCodeHash = codeHash;
        binding.epoch = epoch;
        binding.bindingHash = keccak256(
            abi.encode(
                TrustKernelTypes.DOMAIN,
                uint8(kind),
                dependency,
                codeHash,
                identity ? seal.identityImplementationHash : seal.policyImplementationHash,
                configuration,
                verifiedFull
                    ? TrustKernelTypes.PROFILE_ERC3643_VERIFIED_FULL
                    : TrustKernelTypes.PROFILE_ERC3643_PARTIAL,
                identity,
                epoch
            )
        );
    }

    function _root(TrexV5ProfileTypes.SealState storage seal) private view returns (bytes32) {
        return TrustNativeDecision.dependencyRoot(
            seal.bindings[TrustKernelTypes.BindingKind.POLICY].bindingHash,
            seal.bindings[TrustKernelTypes.BindingKind.IDENTITY].bindingHash,
            bytes32(0),
            bytes32(0)
        );
    }

    function _emitBinding(
        TrexV5ProfileTypes.SealState storage seal,
        TrustKernelTypes.BindingKind kind,
        bytes32 previous
    ) private {
        emit IERCTrustKernel.TrustDependencyChanged(
            uint8(kind), previous, seal.bindings[kind].bindingHash, seal.root, seal.epoch
        );
    }

    function _importEntries(
        TrexV5ProfileTypes.RuleState storage state,
        SealContext calldata context,
        TrexV5ProfileTypes.ImportEntry[] calldata entries,
        bytes32 manifest
    ) private {
        address previous;
        for (uint256 i; i < entries.length; ++i) {
            TrexV5ProfileTypes.ImportEntry calldata entry = entries[i];
            if (
                entry.account <= previous || entry.authorityRef == bytes32(0)
                    || (entry.frozenAmount == 0 && !entry.restricted)
            ) {
                revert IERCTrustKernel.TrustOperationalFailure(bytes32(0), IMPORT_MISMATCH, _reference(entry.account));
            }
            uint256 frozen = context.checks
                .readField(bytes32(0), context.token, entry.account, TrexV5ProfileChecks.ReadField.FrozenAmount);
            bool restricted = context.checks
                .readField(bytes32(0), context.token, entry.account, TrexV5ProfileChecks.ReadField.FrozenFlag) == 1;
            if (frozen != entry.frozenAmount || restricted != entry.restricted) {
                revert IERCTrustKernel.TrustOperationalFailure(bytes32(0), IMPORT_MISMATCH, _reference(entry.account));
            }
            state.owned[entry.account] = TrexV5ProfileTypes.OwnedState(frozen, frozen, restricted ? 1 : 0);
            if (frozen != 0) _importCase(state, entry, manifest, true);
            if (restricted) _importCase(state, entry, manifest, false);
            previous = entry.account;
        }
    }

    function _importCase(
        TrexV5ProfileTypes.RuleState storage state,
        TrexV5ProfileTypes.ImportEntry calldata entry,
        bytes32 manifest,
        bool freeze
    ) private {
        TrustKernelTypes.CaseFamily family = freeze
            ? TrustKernelTypes.CaseFamily.FREEZE
            : TrustKernelTypes.CaseFamily.RESTRICT;
        bytes32 caseId = keccak256(
            abi.encode(
                TrustKernelTypes.DOMAIN,
                TrustKernelTypes.ERC3643_PARTIAL_IMPORT_TAG,
                manifest,
                entry.account,
                uint8(family)
            )
        );
        bytes32 actionId =
            keccak256(abi.encode(TrustKernelTypes.DOMAIN, TrustKernelTypes.ERC3643_PARTIAL_IMPORT_TAG, caseId));
        TrustKernelTypes.ActionRecord storage record = state.actions[actionId];
        record.action = freeze ? TrustKernelTypes.ActionKind.FREEZE : TrustKernelTypes.ActionKind.RESTRICT;
        record.lifecycle = TrustKernelTypes.Lifecycle.APPLIED;
        record.subject = entry.account;
        record.source = entry.account;
        record.amount = freeze ? entry.frozenAmount : 0;
        record.caseId = caseId;
        record.authorityRef = entry.authorityRef;
        record.dependencyEpoch = 1;

        TrexV5ProfileTypes.EffectHead storage head = state.overlayHeads[caseId];
        head.actionId = actionId;
        head.generation = 1;
        state.effects[actionId].generation = 1;
        TrustKernelTypes.CaseRecord storage imported = state.cases[caseId];
        imported.phase = TrustKernelTypes.CasePhase.OPEN;
        imported.family = family;
        imported.headActionId = actionId;
        imported.generation = 1;
        emit RegulatoryStateImported(caseId, actionId, entry.account, uint8(family), record.amount, entry.restricted);
    }

    function _reference(address account) private pure returns (bytes32) {
        return bytes32(uint256(uint160(account)));
    }
}
