// SPDX-License-Identifier: BSD-3-Clause
pragma solidity 0.8.36;

import {IERCTrustKernel, TrustKernelTypes} from "../generated/IERCTrustKernel.sol";
import {TrustConsultationGasShortfall} from "../TrustErrors.sol";
import {
    ITrexV5AccessManager,
    ITrexV5Compliance,
    ITrexV5FullSeal,
    ITrexV5IdentityRegistry,
    ITrexV5ModulePin,
    ITrexV5Token
} from "./ITrexV5.sol";

/// @notice Stateless upstream and action checks, invoked read-only by the adapter.
contract TrexV5ProfileChecks {
    uint16 private constant REASON_SHAPE = 6;
    uint16 private constant REASON_CUSTODY = 8;
    uint16 private constant REASON_ENTITLEMENT = 9;
    uint16 private constant REASON_CASE_CONFLICT = 10;
    uint16 private constant REASON_FREEZE_DIRECTION = 12;
    uint16 private constant REASON_NO_STATE_CHANGE = 13;
    uint16 private constant REASON_FREEZE_TOTAL_OUT_OF_RANGE = 16;
    uint16 private constant REASON_CASE_AUTHORITY = 17;

    struct ActionState {
        TrustKernelTypes.CasePhase phase;
        TrustKernelTypes.CaseFamily family;
        address headSubject;
        bytes32 headAuthority;
        uint256 headAmount;
        uint256 frozenTarget;
        address custodian;
        address priorHolder;
        uint256 encumberedAmount;
        uint256 backing;
        bool activeCustody;
        bool entitlementUsed;
    }

    function supportsSeal(address token, address registry, address policy, address rule, address tracker)
        external
        view
        returns (bool)
    {
        if (
            rule == tracker || registry.code.length == 0 || policy.code.length == 0
                || !_moduleMatches(rule, policy, msg.sender, 0) || !_moduleMatches(tracker, policy, msg.sender, 2)
                || !ITrexV5IdentityRegistry(registry).isVerified(msg.sender)
        ) return false;

        ITrexV5AccessManager manager = ITrexV5AccessManager(ITrexV5Token(token).authority());
        bytes4[7] memory permissions = [
            ITrexV5Token.freezePartialTokens.selector,
            ITrexV5Token.unfreezePartialTokens.selector,
            ITrexV5Token.setAddressFrozen.selector,
            ITrexV5Token.forcedTransfer.selector,
            ITrexV5Token.mint.selector,
            ITrexV5Token.burn.selector,
            ITrexV5Token.recoveryAddress.selector
        ];
        for (uint256 i; i < permissions.length; ++i) {
            (bool immediate,) = manager.canCall(msg.sender, token, permissions[i]);
            if (!immediate) return false;
        }
        return true;
    }

    function _moduleMatches(address module, address policy, address adapter, uint8 kind) private view returns (bool) {
        if (module.code.length == 0) return false;
        return _matchesWord(module, abi.encodeCall(ITrexV5ModulePin.endpoint, ()), uint160(adapter))
            && _matchesWord(module, abi.encodeCall(ITrexV5ModulePin.compliance, ()), uint160(policy))
            && _matchesWord(module, abi.encodeCall(ITrexV5ModulePin.isComplianceBound, (policy)), 1)
            && _matchesWord(policy, abi.encodeCall(ITrexV5Compliance.isModuleBound, (module)), 1)
            && _hasSingleKind(module, kind);
    }

    function _hasSingleKind(address module, uint8 kind) private view returns (bool) {
        bytes memory data = abi.encodeCall(ITrexV5ModulePin.moduleTypes, ());
        uint256[3] memory result;
        uint256 size;
        bool ok;
        uint256 callGas = VIEW_GAS;
        if (gasleft() < VIEW_GAS_FLOOR) revert TrustConsultationGasShortfall(VIEW_GAS_FLOOR);
        assembly ("memory-safe") {
            ok := staticcall(callGas, module, add(data, 0x20), mload(data), result, 96)
            size := returndatasize()
        }
        return ok && size == 96 && result[0] == 32 && result[1] == 1 && result[2] == kind;
    }

    function identityConfiguration(address registryAddress, bytes32 declaredRules)
        external
        view
        returns (bytes32 configuration)
    {
        ITrexV5IdentityRegistry registry = ITrexV5IdentityRegistry(registryAddress);
        address[] memory issuers = registry.getTrustedIssuers();
        configuration = keccak256(abi.encode(registry.getClaimTopics(), issuers, declaredRules));
        for (uint256 i; i < issuers.length; ++i) {
            configuration =
                keccak256(abi.encode(configuration, issuers[i], registry.getTrustedIssuerClaimTopics(issuers[i])));
        }
    }

    function validateAction(TrustKernelTypes.ActionRequest calldata request, ActionState calldata state) external view {
        bytes32 id = request.actionId;
        if (request.subject == address(0) || request.caseId == bytes32(0) || request.provenanceCommitment == bytes32(0))
        {
            revert IERCTrustKernel.TrustInvalidCommand(id, REASON_SHAPE);
        }
        if (state.phase == TrustKernelTypes.CasePhase.TERMINAL) revert IERCTrustKernel.TrustTerminal(request.caseId);
        TrustKernelTypes.ActionKind action = request.action;
        if (action == TrustKernelTypes.ActionKind.FREEZE || action == TrustKernelTypes.ActionKind.RESTRICT) {
            if (
                request.source != request.subject || request.destination != address(0)
                    || request.custodian != address(0)
                    || (action == TrustKernelTypes.ActionKind.RESTRICT && request.amount != 0)
            ) revert IERCTrustKernel.TrustInvalidCommand(id, REASON_SHAPE);
            bool freeze = action == TrustKernelTypes.ActionKind.FREEZE;
            if (state.phase == TrustKernelTypes.CasePhase.OPEN) {
                TrustKernelTypes.CaseFamily family =
                    freeze ? TrustKernelTypes.CaseFamily.FREEZE : TrustKernelTypes.CaseFamily.RESTRICT;
                if (state.family != family || state.headSubject != request.subject) {
                    revert IERCTrustKernel.TrustInvalidCommand(id, REASON_CASE_CONFLICT);
                }
                if (state.headAuthority != request.authorityRef) {
                    revert IERCTrustKernel.TrustInvalidCommand(id, REASON_CASE_AUTHORITY);
                }
                if (!freeze) revert IERCTrustKernel.TrustInvalidCommand(id, REASON_NO_STATE_CHANGE);
            }
            if (freeze) {
                if (request.amount <= state.headAmount) {
                    revert IERCTrustKernel.TrustInvalidCommand(id, REASON_FREEZE_DIRECTION);
                }
                if (request.amount - state.headAmount > type(uint256).max - state.frozenTarget) {
                    revert IERCTrustKernel.TrustInvalidCommand(id, REASON_FREEZE_TOTAL_OUT_OF_RANGE);
                }
            }
        } else {
            _validateMovement(request, state);
        }

        if (action == TrustKernelTypes.ActionKind.LIQUIDATE) {
            if (request.settlementCommitment == bytes32(0) || request.proceedsCommitment == bytes32(0)) {
                revert IERCTrustKernel.TrustInvalidCommand(id, REASON_SHAPE);
            }
        } else if (request.settlementCommitment != bytes32(0) || request.proceedsCommitment != bytes32(0)) {
            revert IERCTrustKernel.TrustInvalidCommand(id, REASON_SHAPE);
        }
        if (action == TrustKernelTypes.ActionKind.RECOVER) {
            if (request.entitlementCommitment == bytes32(0)) {
                revert IERCTrustKernel.TrustInvalidCommand(id, REASON_SHAPE);
            }
            if (state.entitlementUsed) revert IERCTrustKernel.TrustInvalidCommand(id, REASON_ENTITLEMENT);
        } else if (request.entitlementCommitment != bytes32(0)) {
            revert IERCTrustKernel.TrustInvalidCommand(id, REASON_SHAPE);
        }
    }

    function _validateMovement(TrustKernelTypes.ActionRequest calldata request, ActionState calldata state)
        private
        view
    {
        bytes32 id = request.actionId;
        if (
            request.source == address(0) || request.destination == address(0) || request.source == request.destination
                || request.amount == 0
        ) {
            revert IERCTrustKernel.TrustInvalidCommand(id, REASON_SHAPE);
        }
        if (request.action == TrustKernelTypes.ActionKind.SEIZE) {
            if (
                request.subject != request.source || request.custodian != msg.sender
                    || request.destination != request.custodian
            ) {
                revert IERCTrustKernel.TrustInvalidCommand(id, REASON_SHAPE);
            }
            if (state.phase == TrustKernelTypes.CasePhase.OPEN) {
                revert IERCTrustKernel.TrustInvalidCommand(
                    id, state.family == TrustKernelTypes.CaseFamily.CUSTODY ? REASON_CUSTODY : REASON_CASE_CONFLICT
                );
            }
            return;
        }
        if (request.custodian != address(0)) revert IERCTrustKernel.TrustInvalidCommand(id, REASON_SHAPE);
        if (state.phase != TrustKernelTypes.CasePhase.OPEN) {
            if (request.subject != request.source) revert IERCTrustKernel.TrustInvalidCommand(id, REASON_SHAPE);
        } else {
            if (state.family != TrustKernelTypes.CaseFamily.CUSTODY) {
                revert IERCTrustKernel.TrustInvalidCommand(id, REASON_CASE_CONFLICT);
            }
            if (
                !state.activeCustody || state.custodian != request.source || state.priorHolder != request.subject
                    || state.encumberedAmount != request.amount || state.backing < state.encumberedAmount
            ) {
                revert IERCTrustKernel.TrustInvalidCommand(id, REASON_CUSTODY);
            }
        }
    }

    uint256 private constant VIEW_GAS = 2_000_000;
    uint256 private constant VIEW_GAS_FLOOR = VIEW_GAS + VIEW_GAS / 63 + 8_000;

    function liveTopology(
        address token,
        address registry,
        address compliance,
        address rule,
        address tracker,
        address seal
    ) external view returns (bool) {
        return _matchesWord(token, abi.encodeCall(ITrexV5Token.identityRegistry, ()), uint160(registry))
            && _matchesWord(token, abi.encodeCall(ITrexV5Token.compliance, ()), uint160(compliance))
            && _matchesWord(compliance, abi.encodeCall(ITrexV5Compliance.isModuleBound, (rule)), 1)
            && _matchesWord(compliance, abi.encodeCall(ITrexV5Compliance.isModuleBound, (tracker)), 1)
            && _matchesWord(rule, abi.encodeCall(ITrexV5ModulePin.isComplianceBound, (compliance)), 1)
            && _matchesWord(tracker, abi.encodeCall(ITrexV5ModulePin.isComplianceBound, (compliance)), 1)
            && (seal == address(0) || _matchesWord(seal, abi.encodeCall(ITrexV5FullSeal.liveSeal, (msg.sender)), 1));
    }

    function readWord(bytes32 id, address target, bytes calldata data, uint256 maximum, uint16 reason)
        external
        view
        returns (uint256)
    {
        (bool ok, uint256 word) = _staticWord(target, data);
        if (!ok || word > maximum) {
            revert IERCTrustKernel.TrustOperationalFailure(id, reason, bytes32(uint256(uint160(target))));
        }
        return word;
    }

    function _matchesWord(address target, bytes memory data, uint256 expected) private view returns (bool) {
        (bool ok, uint256 word) = _staticWord(target, data);
        return ok && word == expected;
    }

    function _staticWord(address target, bytes memory data) private view returns (bool ok, uint256 word) {
        uint256 size;
        uint256 callGas = VIEW_GAS;
        if (gasleft() < VIEW_GAS_FLOOR) revert TrustConsultationGasShortfall(VIEW_GAS_FLOOR);
        assembly ("memory-safe") {
            ok := staticcall(callGas, target, add(data, 0x20), mload(data), 0, 0x20)
            size := returndatasize()
            word := mload(0)
        }
        if (!ok || size != 32) return (false, 0);
    }

    enum ReadField {
        Balance,
        Supply,
        FrozenAmount,
        FrozenFlag,
        Paused,
        WalletIdentity,
        WalletLocal,
        WalletVerified
    }

    function readField(bytes32 id, address target, address account, ReadField field) external view returns (uint256) {
        bytes4 selector;
        uint256 maximum = type(uint256).max;
        uint16 reason = 400;
        bool takesAccount = true;
        if (field == ReadField.Balance) {
            selector = ITrexV5Token.balanceOf.selector;
        } else if (field == ReadField.Supply) {
            selector = ITrexV5Token.totalSupply.selector;
            takesAccount = false;
        } else if (field == ReadField.FrozenAmount) {
            selector = ITrexV5Token.getFrozenTokens.selector;
        } else if (field == ReadField.FrozenFlag) {
            selector = ITrexV5Token.isFrozen.selector;
            maximum = 1;
        } else if (field == ReadField.Paused) {
            selector = ITrexV5Token.paused.selector;
            maximum = 1;
            takesAccount = false;
        } else {
            reason = 402;
            if (field == ReadField.WalletIdentity) {
                selector = ITrexV5IdentityRegistry.identity.selector;
                maximum = type(uint160).max;
            } else {
                selector = field == ReadField.WalletLocal
                    ? ITrexV5IdentityRegistry.isLocallyRegistered.selector
                    : ITrexV5IdentityRegistry.isVerified.selector;
                maximum = 1;
            }
        }
        bytes memory data = takesAccount ? abi.encodeWithSelector(selector, account) : abi.encodeWithSelector(selector);
        (bool ok, uint256 word) = _staticWord(target, data);
        if (!ok || word > maximum) {
            revert IERCTrustKernel.TrustOperationalFailure(id, reason, bytes32(uint256(uint160(target))));
        }
        return word;
    }
}
