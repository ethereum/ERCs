// SPDX-License-Identifier: BSD-3-Clause
pragma solidity 0.8.36;

import {IERCTrustHolding, IERCTrustKernel, TrustKernelTypes} from "../generated/IERCTrustKernel.sol";
import {TrustNativeDecision} from "../TrustNativeDecision.sol";
import {TrustZeroAddress, TrustReentrancy, TrustConsultationGasShortfall} from "../TrustErrors.sol";
import {TrexV5ProfileTypes} from "./TrexV5ProfileTypes.sol";
import {TrexV5ProfileChecks} from "./TrexV5ProfileChecks.sol";
import {TrexV5Sealing} from "./TrexV5Sealing.sol";
import {TrexV5HoldingEngine} from "./TrexV5HoldingEngine.sol";
import {ITrexV5ModuleEndpoint, TrexV5MovementKind} from "./TrexV5TrustModules.sol";
import {ITrexV5Compliance, ITrexV5FullSeal, ITrexV5IdentityRegistry, ITrexV5Token} from "./ITrexV5.sol";

/// @notice ERC-8546 kernel version 3 adapter for a pinned T-REX 5.0.1 suite.
contract ERC3643V5Adapter is IERCTrustKernel, IERCTrustHolding, ITrexV5ModuleEndpoint {
    uint16 private constant REASON_DOMAIN = 1;
    uint16 private constant REASON_IDENTIFIER = 2;
    uint16 private constant REASON_TIME = 3;
    uint16 private constant REASON_AUTHORITY_EPOCH = 4;
    uint16 private constant REASON_DEPENDENCY_BINDING = 5;
    uint16 private constant REASON_SHAPE = 6;
    uint16 private constant REASON_REVERSAL_PAIRING = 7;
    uint16 private constant REASON_CUSTODY = 8;
    uint16 private constant REASON_ENTITLEMENT = 9;
    uint16 private constant REASON_CASE_CONFLICT = 10;
    uint16 private constant REASON_CURRENT_EFFECT = 11;
    uint16 private constant REASON_FREEZE_DIRECTION = 12;
    uint16 private constant REASON_NO_STATE_CHANGE = 13;
    uint16 private constant REASON_CASE_AUTHORITY = 17;
    uint16 private constant REASON_IDENTITY_DENIED = 101;
    uint16 private constant REASON_TOPOLOGY = 300;
    uint16 private constant REASON_UPSTREAM_STATE_NOT_OWNED = 304;
    uint16 private constant REASON_UPSTREAM_CALL_FAILED = 400;
    uint16 private constant REASON_UPSTREAM_POSTSTATE_MISMATCH = 401;
    uint16 private constant REASON_PAUSED = 404;
    uint16 private constant REASON_ADAPTER_NOT_VERIFIED = 405;

    uint8 private constant CONSULTED_IDENTITY = 2;
    uint256 public constant UPSTREAM_CALL_GAS = 2_000_000;
    uint256 private constant UPSTREAM_GAS_FLOOR = UPSTREAM_CALL_GAS + UPSTREAM_CALL_GAS / 63 + 8_000;

    address public immutable token;
    address public immutable governor;
    bool public immutable isVerifiedFull;
    TrexV5ProfileChecks public immutable profileChecks;
    TrexV5HoldingEngine private immutable _holdingEngine;
    address public ruleModule;
    address public trackerModule;

    TrexV5ProfileTypes.SealState private _seal;
    TrexV5ProfileTypes.RuleState private _rules;
    bool private _entered;
    bool private _movementPending;
    TrexV5ProfileTypes.Movement private _movement;

    mapping(bytes32 => TrexV5ProfileTypes.Authority) private _authorities;
    mapping(bytes32 => bool) private _usedNonces;

    mapping(bytes32 => TrustKernelTypes.Receipt) private _receipts;
    mapping(bytes32 => TrexV5ProfileTypes.CustodyRecord) private _custody;
    mapping(bytes32 => bool) private _consumedEntitlements;
    mapping(address => uint256) private _custodyBacking;

    event RegulatoryStateImported(
        bytes32 indexed caseId,
        bytes32 indexed actionId,
        address indexed subject,
        uint8 family,
        uint256 frozenAmount,
        bool restricted
    );

    modifier nonReentrant() {
        if (_entered) revert TrustReentrancy();
        _entered = true;
        _;
        _entered = false;
    }

    modifier onlyGovernor() {
        if (msg.sender != governor) revert TrustUnauthorized(msg.sender, bytes32(0));
        _;
    }

    constructor(address token_, address governor_, bool verifiedFull_) {
        if (token_ == address(0) || governor_ == address(0)) revert TrustZeroAddress();
        token = token_;
        governor = governor_;
        isVerifiedFull = verifiedFull_;
        profileChecks = new TrexV5ProfileChecks();
        _holdingEngine = new TrexV5HoldingEngine(token_, profileChecks);
    }

    function activateSeal(
        address rule,
        address tracker,
        TrexV5Sealing.Configuration calldata configuration,
        TrexV5ProfileTypes.ImportEntry[] calldata entries
    ) external onlyGovernor nonReentrant {
        ruleModule = rule;
        trackerModule = tracker;
        TrexV5Sealing.activate(
            _seal,
            _rules,
            TrexV5Sealing.SealContext(token, rule, tracker, governor, isVerifiedFull, profileChecks),
            configuration,
            entries
        );
    }

    function configureAuthority(bytes32 authorityRef, address account, bool active) external onlyGovernor nonReentrant {
        uint64 epoch = _configureAuthority(_authorities, authorityRef, account, active);
        emit TrustAuthorityChanged(authorityRef, account, epoch, active);
    }

    function configureIssuerAuthority(bytes32 authorityRef, address account, bool active)
        external
        onlyGovernor
        nonReentrant
    {
        uint64 epoch = _holdingEngine.configureIssuer(authorityRef, account, active);
        emit TrustIssuerAuthorityChanged(authorityRef, account, epoch, active);
    }

    function rebindProfileConfiguration(TrustKernelTypes.BindingKind kind, bytes32 declaredIdentityRules)
        external
        onlyGovernor
        nonReentrant
    {
        _requireLiveTopology(bytes32(0));
        TrexV5Sealing.rebind(_seal, profileChecks, isVerifiedFull, kind, declaredIdentityRules);
    }

    function sealingLibrary() external pure returns (address) {
        return address(TrexV5Sealing);
    }

    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == 0x01ffc9a7 || interfaceId == type(IERCTrustKernel).interfaceId
            || interfaceId == type(IERCTrustHolding).interfaceId;
    }

    function deriveActionId(TrustKernelTypes.ActionRequest calldata request) external view returns (bytes32) {
        return _actionHash(request, true);
    }

    function deriveReversalId(TrustKernelTypes.ReversalRequest calldata request) external view returns (bytes32) {
        return _reversalHash(request, true);
    }

    function deriveHoldingOperationId(TrustKernelTypes.HoldingRequest calldata request)
        external
        view
        returns (bytes32)
    {
        return _holdingEngine.deriveId(request);
    }

    function actionRecord(bytes32 actionId) external view returns (TrustKernelTypes.ActionRecord memory) {
        return _rules.actions[actionId];
    }

    function receipt(bytes32 commandId) external view returns (TrustKernelTypes.Receipt memory) {
        return _receipts[commandId];
    }

    function caseRecord(bytes32 caseId) external view returns (TrustKernelTypes.CaseRecord memory) {
        return _rules.cases[caseId];
    }

    function holdingReceiptHash(bytes32 operationId) external view returns (bytes32) {
        return _holdingEngine.receiptHash(operationId);
    }

    function dependencyState() external view returns (bytes32 dependencyRoot, uint64 dependencyEpoch) {
        return (_seal.root, _seal.epoch);
    }

    function trustProfile() external view returns (TrustKernelTypes.ProfileDescriptor memory descriptor) {
        return TrustKernelTypes.ProfileDescriptor({
            profileId: _profileId(),
            profileKind: isVerifiedFull
                ? TrustKernelTypes.ProfileKind.VERIFIED_FULL
                : TrustKernelTypes.ProfileKind.PARTIAL,
            standardVersion: TrustKernelTypes.STANDARD_VERSION,
            actionMask: 0x3f,
            reversalMask: 0x07,
            underlyingToken: token,
            manifestHash: _seal.manifestHash,
            full: isVerifiedFull && _sealedTopologyLive(),
            proxySupported: false
        });
    }

    function ownedState(address account) external view returns (uint256, uint256, bool) {
        TrexV5ProfileTypes.OwnedState storage owned = _rules.owned[account];
        return (owned.frozenTarget, owned.appliedFrozen, owned.restrictionCount != 0);
    }

    function isRestricted(address account) external view returns (bool) {
        return _rules.owned[account].restrictionCount != 0;
    }

    function ordinaryTransferLimit(address account) external view returns (uint256) {
        if (_rules.owned[account].restrictionCount != 0) return 0;
        if (_rules.owned[account].frozenTarget == 0 && _custodyBacking[account] == 0) return type(uint256).max;
        return _ordinaryAvailable(account, ITrexV5Token(token).balanceOf(account));
    }

    function resynchroniseFrozen(address account) external nonReentrant returns (uint256) {
        _requireExecutionTopology(bytes32(0));
        _requireOwnedUpstreamState(bytes32(0), account);
        _verifyAndSync(bytes32(0), account, _upstreamBalance(bytes32(0), account));
        return _rules.owned[account].appliedFrozen;
    }

    function consumeMovement(address from, address to, uint256 amount, uint8 kind) external returns (bool) {
        if (msg.sender != trackerModule || !_movementPending) return false;
        TrexV5ProfileTypes.Movement memory expected = _movement;
        if (from != expected.from || to != expected.to || amount != expected.amount || kind != expected.kind) {
            return false;
        }
        _movementPending = false;
        delete _movement;
        return true;
    }

    function executeRegulatoryAction(TrustKernelTypes.ActionRequest calldata request)
        external
        nonReentrant
        returns (bytes32)
    {
        _requireCalldataLength(644);
        bytes32 id = request.actionId;
        _requireDomain(id, request.domain);
        if (id == bytes32(0) || id != _actionHash(request, true)) revert TrustInvalidCommand(id, REASON_IDENTIFIER);
        if (_rules.actions[id].lifecycle != TrustKernelTypes.Lifecycle.NONE) revert TrustReplay(id);
        _requireWindow(id, request.validAfter, request.validBefore);
        _requireAuthority(_authorities, id, request.authorityRef, request.authorityEpoch);
        _requireDependencyPair(id, request.dependencyRoot, request.dependencyEpoch);
        _requireFreshNonce(request.authorityRef, request.authorityEpoch, request.nonce);
        _validateActionShape(request);
        _requireExecutionTopology(id);
        bytes32 digest = _actionHash(request, false);
        address holder;
        bytes32 evidence;
        if (TrustNativeDecision.isForcedTransferAction(request.action)) {
            holder = _assessMovement(request);
            evidence = _assessmentEvidence(digest, CONSULTED_IDENTITY, holder);
            _requireUnpaused(id);
            _requireOwnedUpstreamState(id, request.source);
            _requireOwnedUpstreamState(id, request.destination);
        } else {
            _requireOwnedUpstreamState(id, request.subject);
            evidence = _assessmentEvidence(digest, 0, address(0));
        }
        _consumeActionAuthorization(request, digest, evidence);
        return _applyActionPrepared(request, holder);
    }

    function executeRegulatoryReversal(TrustKernelTypes.ReversalRequest calldata request)
        external
        nonReentrant
        returns (bytes32)
    {
        _requireCalldataLength(420);
        bytes32 id = request.reversalId;
        _requireDomain(id, request.domain);
        if (id == bytes32(0) || id != _reversalHash(request, true)) revert TrustInvalidCommand(id, REASON_IDENTIFIER);
        if (_receipts[id].receiptKind != TrustKernelTypes.ReceiptKind.NONE) revert TrustReplay(id);
        _requireWindow(id, request.validAfter, request.validBefore);
        _requireAuthority(_authorities, id, request.authorityRef, request.authorityEpoch);
        _requireDependencyPair(id, request.dependencyRoot, request.dependencyEpoch);
        _requireFreshNonce(request.authorityRef, request.authorityEpoch, request.nonce);
        bool release = request.reversal == TrustKernelTypes.ReversalKind.RELEASE;
        if (request.provenanceCommitment == bytes32(0) || (!release && request.destination != address(0))) {
            revert TrustInvalidCommand(id, REASON_SHAPE);
        }

        TrustKernelTypes.ActionRecord storage original = _rules.actions[request.actionId];
        if (_rules.cases[original.caseId].phase == TrustKernelTypes.CasePhase.TERMINAL) {
            revert TrustTerminal(original.caseId);
        }
        if (original.lifecycle != TrustKernelTypes.Lifecycle.APPLIED) {
            revert TrustInvalidCommand(id, REASON_CURRENT_EFFECT);
        }
        if (!TrustNativeDecision.reversalMatches(original.action, request.reversal)) {
            revert TrustInvalidCommand(id, REASON_REVERSAL_PAIRING);
        }
        _validateCurrentEffect(id, request.actionId, request.reversal, original);
        if (!release && request.authorityRef != original.authorityRef) {
            revert TrustInvalidCommand(id, REASON_CASE_AUTHORITY);
        }
        if (
            request.destination != address(0)
                && (request.destination == original.custodian || request.destination == original.source)
        ) {
            revert TrustInvalidCommand(id, REASON_SHAPE);
        }
        _requireExecutionTopology(id);

        bytes32 digest = _reversalHash(request, false);
        bytes32 evidence;
        if (release) {
            address destination = _releaseDestination(request, original);
            _requireVerified(id, destination);
            address holder = _custody[original.caseId].holderIdentity;
            if (request.destination != address(0) && _walletIdentity(id, destination) != holder) {
                revert TrustRejected(id, REASON_IDENTITY_DENIED);
            }
            evidence = _assessmentEvidence(digest, CONSULTED_IDENTITY, holder);
            _requireUnpaused(id);
            _requireOwnedUpstreamState(id, original.custodian);
            _requireOwnedUpstreamState(id, destination);
        } else {
            _requireOwnedUpstreamState(id, original.subject);
            evidence = _assessmentEvidence(digest, 0, address(0));
        }
        _usedNonces[_nonceKey(request.authorityRef, request.authorityEpoch, request.nonce)] = true;
        return _applyReversalPrepared(request, evidence);
    }

    function executeHoldingOperation(TrustKernelTypes.HoldingRequest calldata request)
        external
        nonReentrant
        returns (bytes32)
    {
        _requireCalldataLength(452);
        (uint256 moved, bytes32 evidence, address holder, bytes32 nonce) = _holdingEngine.authorize(request, msg.sender);
        bytes32 id = request.operationId;
        _requireOwnedUpstreamState(id, request.account);
        if (request.counterparty != address(0)) _requireOwnedUpstreamState(id, request.counterparty);
        _holdingEngine.consumeNonce(nonce);
        return _applyHolding(request, moved, evidence, holder);
    }

    function holdingTopology(bytes32 id) external view returns (address registry, address policy, bytes32 manifest) {
        _requireExecutionTopology(id);
        return (
            _seal.bindings[TrustKernelTypes.BindingKind.IDENTITY].dependency,
            _seal.bindings[TrustKernelTypes.BindingKind.POLICY].dependency,
            _seal.manifestHash
        );
    }

    function holdingWalletState(address account, uint256 balance)
        external
        view
        returns (bool restricted, bool regulated, bool custodian, uint256 capacity)
    {
        return (
            _rules.owned[account].restrictionCount != 0,
            _holdsRegulatoryState(account),
            _custodyBacking[account] != 0,
            _ordinaryAvailable(account, balance)
        );
    }

    function _holdsRegulatoryState(address account) private view returns (bool) {
        TrexV5ProfileTypes.OwnedState storage owned = _rules.owned[account];
        return owned.restrictionCount != 0 || owned.frozenTarget != 0;
    }

    function _releaseDestination(
        TrustKernelTypes.ReversalRequest calldata request,
        TrustKernelTypes.ActionRecord storage original
    ) private view returns (address) {
        return request.destination == address(0) ? _custody[original.caseId].declaredPriorHolder : request.destination;
    }

    function _assessMovement(TrustKernelTypes.ActionRequest calldata request) private view returns (address holder) {
        bytes32 id = request.actionId;
        if (request.action == TrustKernelTypes.ActionKind.SEIZE) {
            holder = _walletIdentity(id, request.subject);
            if (holder == address(0)) revert TrustRejected(id, REASON_IDENTITY_DENIED);
        }
        _requireVerified(id, request.destination);
        if (request.action == TrustKernelTypes.ActionKind.RECOVER) {
            holder = _custody[request.caseId].active
                ? _custody[request.caseId].holderIdentity
                : _walletIdentity(id, request.source);
            if (_walletIdentity(id, request.destination) == holder) revert TrustRejected(id, REASON_IDENTITY_DENIED);
        }
    }

    function _assessmentEvidence(bytes32 digest, uint8 bindings, address holder) private view returns (bytes32) {
        return keccak256(abi.encode(_seal.manifestHash, _seal.root, digest, bindings, holder));
    }

    function _requireFreshNonce(bytes32 requestedRef, uint64 requestedEpoch, uint256 nonce) internal view {
        bytes32 key = _nonceKey(requestedRef, requestedEpoch, nonce);
        if (_usedNonces[key]) revert TrustReplay(key);
    }

    function _validateCurrentEffect(
        bytes32 reversalId,
        bytes32 actionId,
        TrustKernelTypes.ReversalKind reversal,
        TrustKernelTypes.ActionRecord storage original
    ) internal view {
        if (reversal == TrustKernelTypes.ReversalKind.RELEASE) {
            TrexV5ProfileTypes.CustodyRecord storage custody = _custody[original.caseId];
            if (
                !custody.active || custody.actionId != actionId || custody.custodian != original.custodian
                    || custody.declaredPriorHolder != original.source || custody.encumberedAmount != original.amount
                    || _custodyBacking[custody.custodian] < custody.encumberedAmount
            ) {
                revert TrustInvalidCommand(reversalId, REASON_CUSTODY);
            }
            return;
        }
        if (_rules.effects[actionId].generation == 0) revert TrustInvalidCommand(reversalId, REASON_CURRENT_EFFECT);
        TrexV5ProfileTypes.EffectHead storage head = _rules.overlayHeads[original.caseId];
        TrexV5ProfileTypes.OwnedState storage owned = _rules.owned[original.subject];
        bool stateMatches = reversal == TrustKernelTypes.ReversalKind.UNFREEZE
            ? owned.frozenTarget >= original.amount
            : owned.restrictionCount != 0;
        if (head.actionId != actionId || !stateMatches) {
            revert TrustInvalidCommand(reversalId, REASON_CURRENT_EFFECT);
        }
    }

    function _requireOwnedUpstreamState(bytes32 commandId, address account) internal view {
        TrexV5ProfileTypes.OwnedState storage owned = _rules.owned[account];
        if (
            _upstreamFrozen(commandId, account) != owned.appliedFrozen
                || _upstreamRestricted(commandId, account) != (owned.restrictionCount != 0)
        ) {
            revert TrustOperationalFailure(commandId, REASON_UPSTREAM_STATE_NOT_OWNED, _addressRef(account));
        }
    }

    function _consumeActionAuthorization(
        TrustKernelTypes.ActionRequest calldata request,
        bytes32 digest,
        bytes32 evidence
    ) internal {
        _usedNonces[_nonceKey(request.authorityRef, request.authorityEpoch, request.nonce)] = true;
        _rules.actions[request.actionId] = TrustKernelTypes.ActionRecord({
            action: request.action,
            lifecycle: TrustKernelTypes.Lifecycle.PREPARED,
            subject: request.subject,
            source: request.source,
            destination: request.destination,
            custodian: request.custodian,
            amount: request.amount,
            priorAmount: 0,
            priorFlag: false,
            caseId: request.caseId,
            authorityRef: request.authorityRef,
            authorityEpoch: request.authorityEpoch,
            dependencyEpoch: request.dependencyEpoch,
            commandHash: digest,
            evidenceHash: evidence,
            receiptHash: bytes32(0)
        });
    }

    function _applyActionPrepared(TrustKernelTypes.ActionRequest calldata request, address holder)
        internal
        returns (bytes32 receiptHash)
    {
        TrustKernelTypes.ActionRecord storage record = _rules.actions[request.actionId];
        if (record.lifecycle != TrustKernelTypes.Lifecycle.PREPARED) revert TrustReplay(request.actionId);
        TrustKernelTypes.CaseRecord storage caseState = _rules.cases[request.caseId];
        bytes32 preState =
            _observation(request.actionId, request.subject, request.source, request.destination, request.caseId);

        if (request.action == TrustKernelTypes.ActionKind.FREEZE) {
            TrexV5ProfileTypes.OwnedState storage owned = _rules.owned[request.subject];
            TrexV5ProfileTypes.EffectHead storage head = _rules.overlayHeads[request.caseId];
            record.priorAmount = _rules.actions[head.actionId].amount;
            owned.frozenTarget += request.amount - record.priorAmount;
            _pushEffect(request.actionId, head);
            _syncFrozen(request.actionId, request.subject);
            _openOverlay(caseState, TrustKernelTypes.CaseFamily.FREEZE, request.actionId);
        } else if (request.action == TrustKernelTypes.ActionKind.RESTRICT) {
            _pushEffect(request.actionId, _rules.overlayHeads[request.caseId]);
            _updateRestriction(request.actionId, request.subject, true);
            _openOverlay(caseState, TrustKernelTypes.CaseFamily.RESTRICT, request.actionId);
        } else if (request.action == TrustKernelTypes.ActionKind.SEIZE) {
            _requireUnbacked(request.actionId, request.source, request.amount);
            _forcedTransfer(request.actionId, request.source, request.custodian, request.amount);
            _custody[request.caseId] = TrexV5ProfileTypes.CustodyRecord({
                custodian: request.custodian,
                declaredPriorHolder: request.source,
                holderIdentity: holder,
                encumberedAmount: request.amount,
                actionId: request.actionId,
                active: true
            });
            _custodyBacking[request.custodian] += request.amount;
            caseState.phase = TrustKernelTypes.CasePhase.OPEN;
            caseState.family = TrustKernelTypes.CaseFamily.CUSTODY;
            caseState.headActionId = request.actionId;
        } else {
            bool consumedCustody = _consumeMatchingCustody(request);
            if (!consumedCustody) _requireUnbacked(request.actionId, request.source, request.amount);
            _forcedTransfer(request.actionId, request.source, request.destination, request.amount);
            if (request.action == TrustKernelTypes.ActionKind.RECOVER) {
                _consumedEntitlements[request.entitlementCommitment] = true;
            }
            if (!consumedCustody) caseState.family = TrustKernelTypes.CaseFamily.DISPOSITION;
            caseState.phase = TrustKernelTypes.CasePhase.TERMINAL;
            caseState.headActionId = bytes32(0);
        }
        caseState.generation += 1;

        record.lifecycle = TrustKernelTypes.Lifecycle.APPLIED;
        bytes32 postState =
            _observation(request.actionId, request.subject, request.source, request.destination, request.caseId);
        bytes32 externalCommitment = request.action == TrustKernelTypes.ActionKind.LIQUIDATE
            ? keccak256(abi.encode(request.settlementCommitment, request.proceedsCommitment))
            : request.action == TrustKernelTypes.ActionKind.RECOVER ? request.entitlementCommitment : bytes32(0);
        receiptHash = _storeReceipt(
            TrustKernelTypes.Receipt({
                receiptKind: TrustKernelTypes.ReceiptKind.ACTION,
                commandId: request.actionId,
                commandKind: uint8(request.action),
                parentCommandId: bytes32(0),
                subject: request.subject,
                source: request.source,
                destination: request.destination,
                amount: request.amount,
                caseId: request.caseId,
                authorityRef: request.authorityRef,
                dependencyRoot: request.dependencyRoot,
                provenanceCommitment: request.provenanceCommitment,
                assessmentEvidence: record.evidenceHash,
                preState: preState,
                postState: postState,
                externalCommitment: externalCommitment,
                receiptHash: bytes32(0)
            })
        );
        record.receiptHash = receiptHash;
        emit RegulatoryActionApplied(request.actionId, uint8(request.action), request.caseId, receiptHash);
    }

    function _applyReversalPrepared(TrustKernelTypes.ReversalRequest calldata request, bytes32 evidence)
        internal
        returns (bytes32 receiptHash)
    {
        TrustKernelTypes.ActionRecord storage original = _rules.actions[request.actionId];
        TrustKernelTypes.CaseRecord storage caseState = _rules.cases[original.caseId];
        bool release = request.reversal == TrustKernelTypes.ReversalKind.RELEASE;
        address source = release ? original.custodian : original.subject;
        address destination = release ? _releaseDestination(request, original) : original.subject;
        bytes32 preState = _observation(request.reversalId, original.subject, source, destination, original.caseId);

        if (request.reversal == TrustKernelTypes.ReversalKind.UNFREEZE) {
            bytes32 parent = _popEffect(_rules.effects[request.actionId], _rules.overlayHeads[original.caseId]);
            _rules.owned[original.subject].frozenTarget -= original.amount - original.priorAmount;
            _syncFrozen(request.reversalId, original.subject);
            if (parent != bytes32(0)) {
                caseState.headActionId = parent;
            } else {
                _closeCase(caseState);
            }
        } else if (request.reversal == TrustKernelTypes.ReversalKind.UNRESTRICT) {
            _popEffect(_rules.effects[request.actionId], _rules.overlayHeads[original.caseId]);
            _updateRestriction(request.reversalId, original.subject, false);
            _closeCase(caseState);
        } else {
            TrexV5ProfileTypes.CustodyRecord storage custody = _custody[original.caseId];
            _custodyBacking[custody.custodian] -= original.amount;
            custody.active = false;
            custody.encumberedAmount = 0;
            _forcedTransfer(request.reversalId, source, destination, original.amount);
            _closeCase(caseState);
        }
        caseState.generation += 1;

        original.lifecycle = TrustKernelTypes.Lifecycle.REVERSED;
        bytes32 postState = _observation(request.reversalId, original.subject, source, destination, original.caseId);
        receiptHash = _storeReceipt(
            TrustKernelTypes.Receipt({
                receiptKind: TrustKernelTypes.ReceiptKind.REVERSAL,
                commandId: request.reversalId,
                commandKind: uint8(request.reversal),
                parentCommandId: request.actionId,
                subject: original.subject,
                source: source,
                destination: destination,
                amount: original.amount,
                caseId: original.caseId,
                authorityRef: request.authorityRef,
                dependencyRoot: request.dependencyRoot,
                provenanceCommitment: request.provenanceCommitment,
                assessmentEvidence: evidence,
                preState: preState,
                postState: postState,
                externalCommitment: bytes32(0),
                receiptHash: bytes32(0)
            })
        );
        emit RegulatoryReversalApplied(request.reversalId, uint8(request.reversal), request.actionId, receiptHash);
    }

    function _storeReceipt(TrustKernelTypes.Receipt memory record) internal returns (bytes32 receiptHash) {
        bytes32 domain = TrustKernelTypes.DOMAIN;
        assembly ("memory-safe") {
            let ptr := mload(0x40)
            mstore(ptr, domain)
            mcopy(add(ptr, 0x20), record, 0x200)
            receiptHash := keccak256(ptr, 0x220)
        }
        record.receiptHash = receiptHash;
        _receipts[record.commandId] = record;
    }

    function _openOverlay(
        TrustKernelTypes.CaseRecord storage caseState,
        TrustKernelTypes.CaseFamily family,
        bytes32 actionId
    ) internal {
        if (caseState.phase == TrustKernelTypes.CasePhase.NONE) {
            caseState.phase = TrustKernelTypes.CasePhase.OPEN;
            caseState.family = family;
        }
        caseState.headActionId = actionId;
    }

    function _closeCase(TrustKernelTypes.CaseRecord storage caseState) internal {
        caseState.phase = TrustKernelTypes.CasePhase.TERMINAL;
        caseState.headActionId = bytes32(0);
    }

    function _consumeMatchingCustody(TrustKernelTypes.ActionRequest memory request) internal returns (bool consumed) {
        TrexV5ProfileTypes.CustodyRecord storage custody = _custody[request.caseId];
        if (!custody.active) return false;
        _custodyBacking[custody.custodian] -= custody.encumberedAmount;
        custody.active = false;
        custody.encumberedAmount = 0;
        return true;
    }

    function _pushEffect(bytes32 actionId, TrexV5ProfileTypes.EffectHead storage head) internal {
        TrexV5ProfileTypes.EffectRecord storage effect = _rules.effects[actionId];
        effect.parentActionId = head.actionId;
        effect.generation = head.generation + 1;
        head.actionId = actionId;
        head.generation = effect.generation;
    }

    function _popEffect(
        TrexV5ProfileTypes.EffectRecord storage originalEffect,
        TrexV5ProfileTypes.EffectHead storage head
    ) internal returns (bytes32 parent) {
        parent = originalEffect.parentActionId;
        head.actionId = parent;
        head.generation += 1;
    }

    function _requireUnbacked(bytes32 commandId, address account, uint256 amount) internal view {
        uint256 balance = _upstreamBalance(commandId, account);
        uint256 backing = _custodyBacking[account];
        if (balance < backing || amount > balance - backing) revert TrustInvalidCommand(commandId, REASON_CUSTODY);
    }

    function _requireCalldataLength(uint256 expected) internal pure {
        assembly ("memory-safe") {
            if xor(calldatasize(), expected) { revert(0, 0) }
        }
    }

    function _tokenRef() internal view returns (bytes32) {
        return bytes32(uint256(uint160(token)));
    }

    function _addressRef(address account) internal pure returns (bytes32) {
        return bytes32(uint256(uint160(account)));
    }

    function _actionHash(TrustKernelTypes.ActionRequest calldata request, bool clearId)
        internal
        view
        returns (bytes32 result)
    {
        bytes32 domain = TrustKernelTypes.DOMAIN;
        assembly ("memory-safe") {
            let ptr := mload(0x40)
            mstore(ptr, domain)
            mstore(add(ptr, 0x20), address())
            mstore(add(ptr, 0x40), chainid())
            calldatacopy(add(ptr, 0x60), request, 0x280)
            if clearId { mstore(add(ptr, 0x80), 0) }
            result := keccak256(ptr, 0x2e0)
        }
    }

    function _reversalHash(TrustKernelTypes.ReversalRequest calldata request, bool clearId)
        internal
        view
        returns (bytes32 result)
    {
        bytes32 domain = TrustKernelTypes.DOMAIN;
        assembly ("memory-safe") {
            let ptr := mload(0x40)
            mstore(ptr, domain)
            mstore(add(ptr, 0x20), address())
            mstore(add(ptr, 0x40), chainid())
            calldatacopy(add(ptr, 0x60), request, 0x1a0)
            if clearId { mstore(add(ptr, 0x80), 0) }
            result := keccak256(ptr, 0x200)
        }
    }

    function _applyHolding(
        TrustKernelTypes.HoldingRequest calldata request,
        uint256 moved,
        bytes32 evidence,
        address holder
    ) private returns (bytes32 receiptHash) {
        address account = request.account;
        address counterparty = request.counterparty;
        bytes32 id = request.operationId;
        TrustKernelTypes.HoldingReceipt memory record = TrustKernelTypes.HoldingReceipt({
            operationId: id,
            operation: request.operation,
            account: account,
            counterparty: counterparty,
            amount: moved,
            referenceCommitment: request.referenceCommitment,
            authorityRef: request.authorityRef,
            dependencyRoot: _seal.root,
            assessmentEvidence: evidence,
            stateCommitment: bytes32(0),
            accountBalanceBefore: _upstreamBalance(id, account),
            accountBalanceAfter: 0,
            counterpartyBalanceBefore: counterparty == address(0) ? 0 : _upstreamBalance(id, counterparty),
            counterpartyBalanceAfter: 0,
            totalSupplyBefore: _upstreamSupply(id),
            totalSupplyAfter: 0,
            receiptHash: bytes32(0)
        });
        _moveHolding(record, holder);
        _verifyAndSync(id, account, record.accountBalanceAfter);
        if (counterparty != address(0)) {
            _verifyAndSync(id, counterparty, record.counterpartyBalanceAfter);
        }
        _verifySupply(id, record.totalSupplyAfter);

        (record.stateCommitment, receiptHash) = _holdingEngine.finalize(record);
        record.receiptHash = receiptHash;
        bytes32 topic = HoldingOperationApplied.selector;
        assembly ("memory-safe") {
            log4(add(record, 0x60), 0x1c0, topic, mload(record), mload(add(record, 0x20)), mload(add(record, 0x40)))
        }
    }

    function _moveHolding(TrustKernelTypes.HoldingReceipt memory record, address holder) private {
        uint256 amount = record.amount;
        address account = record.account;
        address counterparty = record.counterparty;
        bytes32 id = record.operationId;
        if (record.operation == TrustKernelTypes.HoldingKind.ISSUE) {
            _recordMovement(address(0), account, amount, TrexV5MovementKind.MINT);
            _callVoid(id, abi.encodeCall(ITrexV5Token.mint, (account, amount)));
            record.accountBalanceAfter = record.accountBalanceBefore + amount;
            record.totalSupplyAfter = record.totalSupplyBefore + amount;
        } else if (record.operation == TrustKernelTypes.HoldingKind.REDEEM) {
            _recordMovement(account, address(0), amount, TrexV5MovementKind.BURN);
            _callVoid(id, abi.encodeCall(ITrexV5Token.burn, (account, amount)));
            record.accountBalanceAfter = record.accountBalanceBefore - amount;
            record.totalSupplyAfter = record.totalSupplyBefore - amount;
        } else {
            bool locallyRegistered = _isLocallyRegistered(id, account);
            _recordMovement(account, counterparty, amount, TrexV5MovementKind.RECOVERY);
            _callToken(id, abi.encodeCall(ITrexV5Token.recoveryAddress, (account, counterparty, holder)), true);
            if (locallyRegistered && (_isLocallyRegistered(id, account) || _walletIdentity(id, account) != holder)) {
                revert TrustOperationalFailure(id, REASON_UPSTREAM_POSTSTATE_MISMATCH, _addressRef(account));
            }
            record.accountBalanceAfter = 0;
            record.counterpartyBalanceAfter = record.counterpartyBalanceBefore + amount;
            record.totalSupplyAfter = record.totalSupplyBefore;
        }
        _requireMovementConsumed(id);
    }

    function _forcedTransfer(bytes32 id, address from, address to, uint256 amount) internal {
        uint256 beforeFrom = _upstreamBalance(id, from);
        uint256 beforeTo = _upstreamBalance(id, to);
        uint256 supply = _upstreamSupply(id);

        _recordMovement(from, to, amount, TrexV5MovementKind.FORCED_TRANSFER);
        _callToken(id, abi.encodeCall(ITrexV5Token.forcedTransfer, (from, to, amount)), true);
        _requireMovementConsumed(id);
        if (beforeFrom < amount || amount > type(uint256).max - beforeTo) {
            revert TrustOperationalFailure(id, REASON_UPSTREAM_POSTSTATE_MISMATCH, _tokenRef());
        }
        _verifyAndSync(id, from, beforeFrom - amount);
        _verifyAndSync(id, to, beforeTo + amount);
        _verifySupply(id, supply);
    }

    function _recordMovement(address from, address to, uint256 amount, uint8 kind) private {
        _movement = TrexV5ProfileTypes.Movement(from, to, amount, kind);
        _movementPending = true;
    }

    function _requireMovementConsumed(bytes32 id) private view {
        if (_movementPending) revert TrustOperationalFailure(id, REASON_UPSTREAM_POSTSTATE_MISMATCH, _tokenRef());
    }

    function _verifySupply(bytes32 id, uint256 expected) private view {
        if (_upstreamSupply(id) != expected) {
            revert TrustOperationalFailure(id, REASON_UPSTREAM_POSTSTATE_MISMATCH, _tokenRef());
        }
    }

    function _verifyAndSync(bytes32 id, address account, uint256 expectedBalance) private {
        uint256 target = _rules.owned[account].frozenTarget;
        uint256 expectedFrozen = target < expectedBalance ? target : expectedBalance;
        uint256 currentFrozen = _upstreamFrozen(id, account);
        if (expectedFrozen > currentFrozen) {
            _callVoid(id, abi.encodeCall(ITrexV5Token.freezePartialTokens, (account, expectedFrozen - currentFrozen)));
        } else if (currentFrozen > expectedFrozen) {
            _callVoid(id, abi.encodeCall(ITrexV5Token.unfreezePartialTokens, (account, currentFrozen - expectedFrozen)));
        }
        if (
            _upstreamBalance(id, account) != expectedBalance || _upstreamFrozen(id, account) != expectedFrozen
                || _upstreamRestricted(id, account) != (_rules.owned[account].restrictionCount != 0)
        ) {
            revert TrustOperationalFailure(id, REASON_UPSTREAM_POSTSTATE_MISMATCH, _addressRef(account));
        }
        _rules.owned[account].appliedFrozen = expectedFrozen;
    }

    function _syncFrozen(bytes32 id, address account) private {
        uint256 supply = _upstreamSupply(id);
        _verifyAndSync(id, account, _upstreamBalance(id, account));
        _verifySupply(id, supply);
    }

    function _updateRestriction(bytes32 id, address account, bool add) private {
        TrexV5ProfileTypes.OwnedState storage owned = _rules.owned[account];
        bool wasRestricted = owned.restrictionCount != 0;
        if (add) {
            owned.restrictionCount += 1;
        } else {
            owned.restrictionCount -= 1;
        }
        bool restricted = owned.restrictionCount != 0;
        if (restricted == wasRestricted) {
            _syncFrozen(id, account);
            return;
        }

        uint256 balance = _upstreamBalance(id, account);
        uint256 supply = _upstreamSupply(id);
        _callVoid(id, abi.encodeCall(ITrexV5Token.setAddressFrozen, (account, restricted)));
        _verifyAndSync(id, account, balance);
        _verifySupply(id, supply);
    }

    function _callVoid(bytes32 id, bytes memory data) private {
        _callToken(id, data, false);
    }

    function _callToken(bytes32 id, bytes memory data, bool returnsBool) private {
        address target = token;
        bool success;
        uint256 size;
        uint256 result;
        uint256 callGas = UPSTREAM_CALL_GAS;
        _requireCallGas();
        assembly ("memory-safe") {
            success := call(callGas, target, 0, add(data, 0x20), mload(data), 0, 0x20)
            size := returndatasize()
            result := mload(0)
        }
        if (!success || (returnsBool ? size != 32 || result != 1 : size != 0)) {
            revert TrustOperationalFailure(id, REASON_UPSTREAM_CALL_FAILED, _tokenRef());
        }
    }

    function _requireCallGas() private view {
        if (gasleft() < UPSTREAM_GAS_FLOOR) revert TrustConsultationGasShortfall(UPSTREAM_GAS_FLOOR);
    }

    function _upstreamBalance(bytes32 id, address account) private view returns (uint256) {
        return profileChecks.readField(id, token, account, TrexV5ProfileChecks.ReadField.Balance);
    }

    function _upstreamSupply(bytes32 id) private view returns (uint256) {
        return profileChecks.readField(id, token, address(0), TrexV5ProfileChecks.ReadField.Supply);
    }

    function _upstreamFrozen(bytes32 id, address account) private view returns (uint256) {
        return profileChecks.readField(id, token, account, TrexV5ProfileChecks.ReadField.FrozenAmount);
    }

    function _upstreamRestricted(bytes32 id, address account) private view returns (bool) {
        return profileChecks.readField(id, token, account, TrexV5ProfileChecks.ReadField.FrozenFlag) == 1;
    }

    function _requireUnpaused(bytes32 id) private view {
        if (profileChecks.readField(id, token, address(0), TrexV5ProfileChecks.ReadField.Paused) == 1) {
            revert TrustOperationalFailure(id, REASON_PAUSED, _tokenRef());
        }
    }

    function _walletIdentity(bytes32 id, address wallet) private view returns (address) {
        address registry = _seal.bindings[TrustKernelTypes.BindingKind.IDENTITY].dependency;
        return
            address(
                uint160(profileChecks.readField(id, registry, wallet, TrexV5ProfileChecks.ReadField.WalletIdentity))
            );
    }

    function _isLocallyRegistered(bytes32 id, address wallet) private view returns (bool) {
        address registry = _seal.bindings[TrustKernelTypes.BindingKind.IDENTITY].dependency;
        return profileChecks.readField(id, registry, wallet, TrexV5ProfileChecks.ReadField.WalletLocal) == 1;
    }

    function _requireVerified(bytes32 id, address wallet) private view {
        address registry = _seal.bindings[TrustKernelTypes.BindingKind.IDENTITY].dependency;
        if (profileChecks.readField(id, registry, wallet, TrexV5ProfileChecks.ReadField.WalletVerified) == 1) return;
        if (wallet == address(this)) {
            revert TrustOperationalFailure(id, REASON_ADAPTER_NOT_VERIFIED, _addressRef(registry));
        }
        revert TrustRejected(id, REASON_IDENTITY_DENIED);
    }

    function _ordinaryAvailable(address account, uint256 balance) private view returns (uint256) {
        uint256 frozen = _rules.owned[account].frozenTarget;
        if (frozen >= balance) return 0;
        uint256 capacity = balance - frozen;
        uint256 backing = _custodyBacking[account];
        return backing >= capacity ? 0 : capacity - backing;
    }

    function _profileId() private view returns (bytes32) {
        return
            isVerifiedFull ? TrustKernelTypes.PROFILE_ERC3643_VERIFIED_FULL : TrustKernelTypes.PROFILE_ERC3643_PARTIAL;
    }

    function _requireExecutionTopology(bytes32 id) private view {
        _requireLiveTopology(id);
        if (isVerifiedFull && ITrexV5FullSeal(governor).issuerGateActive()) revert TrustReentrancy();
    }

    function _sealedTopologyLive() private view returns (bool) {
        if (!_seal.active) return false;
        TrexV5ProfileTypes.DependencyBinding storage identity = _seal.bindings[TrustKernelTypes.BindingKind.IDENTITY];
        TrexV5ProfileTypes.DependencyBinding storage policy = _seal.bindings[TrustKernelTypes.BindingKind.POLICY];
        return identity.dependency.codehash == identity.runtimeCodeHash
            && policy.dependency.codehash == policy.runtimeCodeHash
            && profileChecks.liveTopology(
            token,
            identity.dependency,
            policy.dependency,
            ruleModule,
            trackerModule,
            isVerifiedFull ? governor : address(0)
        );
    }

    function _requireLiveTopology(bytes32 id) private view {
        if (!_sealedTopologyLive()) revert TrustOperationalFailure(id, REASON_TOPOLOGY, _tokenRef());
    }

    function _configureAuthority(
        mapping(bytes32 => TrexV5ProfileTypes.Authority) storage register,
        bytes32 authorityRef,
        address account,
        bool active
    ) private returns (uint64 epoch) {
        if (authorityRef == bytes32(0) || (active && account == address(0))) revert TrustZeroAddress();
        epoch = register[authorityRef].epoch + 1;
        register[authorityRef] = TrexV5ProfileTypes.Authority(account, epoch, active);
    }

    function _requireAuthority(
        mapping(bytes32 => TrexV5ProfileTypes.Authority) storage register,
        bytes32 id,
        bytes32 ref,
        uint64 epoch
    ) private view {
        TrexV5ProfileTypes.Authority storage authority = register[ref];
        if (authority.epoch != epoch) revert TrustInvalidCommand(id, REASON_AUTHORITY_EPOCH);
        if (!authority.active || authority.account != msg.sender) revert TrustUnauthorized(msg.sender, ref);
    }

    function _requireDomain(bytes32 id, bytes32 domain) private pure {
        if (domain != TrustKernelTypes.DOMAIN) revert TrustInvalidCommand(id, REASON_DOMAIN);
    }

    function _requireWindow(bytes32 id, uint48 validAfter, uint48 validBefore) private view {
        if (block.timestamp < validAfter || validBefore == 0 || block.timestamp > validBefore) {
            revert TrustInvalidCommand(id, REASON_TIME);
        }
    }

    function _requireDependencyPair(bytes32 id, bytes32 root, uint64 epoch) private view {
        if (root != _seal.root || epoch != _seal.epoch) {
            revert TrustInvalidCommand(id, REASON_DEPENDENCY_BINDING);
        }
    }

    function _nonceKey(bytes32 ref, uint64 epoch, uint256 nonce) private pure returns (bytes32) {
        return TrustNativeDecision.nonceKey(ref, epoch, nonce);
    }

    function _observation(bytes32 id, address subject, address source, address destination, bytes32 caseId)
        private
        view
        returns (bytes32)
    {
        return keccak256(
            abi.encode(
                token,
                subject,
                _accountObservation(id, subject),
                source,
                _accountObservation(id, source),
                destination,
                _accountObservation(id, destination),
                _custody[caseId],
                _rules.overlayHeads[caseId],
                _rules.cases[caseId],
                _seal.manifestHash
            )
        );
    }

    function _accountObservation(bytes32 id, address account) private view returns (bytes32) {
        if (account == address(0)) return bytes32(0);
        TrexV5ProfileTypes.OwnedState storage owned = _rules.owned[account];
        return keccak256(
            abi.encode(
                _upstreamBalance(id, account),
                owned.frozenTarget,
                _upstreamFrozen(id, account),
                owned.restrictionCount,
                _upstreamRestricted(id, account),
                _custodyBacking[account]
            )
        );
    }

    function _validateActionShape(TrustKernelTypes.ActionRequest calldata request) private view {
        TrustKernelTypes.CaseRecord storage caseState = _rules.cases[request.caseId];
        TrexV5ProfileTypes.CustodyRecord storage custody = _custody[request.caseId];
        TrustKernelTypes.ActionRecord storage head = _rules.actions[caseState.headActionId];
        TrexV5ProfileChecks.ActionState memory state = TrexV5ProfileChecks.ActionState({
            phase: caseState.phase,
            family: caseState.family,
            headSubject: head.subject,
            headAuthority: head.authorityRef,
            headAmount: head.amount,
            frozenTarget: _rules.owned[request.subject].frozenTarget,
            custodian: custody.custodian,
            priorHolder: custody.declaredPriorHolder,
            encumberedAmount: custody.encumberedAmount,
            backing: _custodyBacking[custody.custodian],
            activeCustody: custody.active,
            entitlementUsed: _consumedEntitlements[request.entitlementCommitment]
        });
        profileChecks.validateAction(request, state);
    }
}
