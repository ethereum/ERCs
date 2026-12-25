// SPDX-License-Identifier: BSD-3-Clause
pragma solidity 0.8.36;

import {IERC20} from "./interfaces/IERC20.sol";
import {IERC7943Fungible} from "./interfaces/IERC7943.sol";
import {
    IERCTrustKernel,
    IERCTrustNativeRoute,
    IERCTrustHolding,
    TrustKernelTypes
} from "./generated/IERCTrustKernel.sol";
import {TrustNativeTypes} from "./TrustNativeTypes.sol";
import {TrustNativeDecision} from "./TrustNativeDecision.sol";
import {TrustStorage} from "./TrustStorage.sol";
import {TrustDependencyBinding} from "./TrustDependencyBinding.sol";
import {ERC7943RouteTicket} from "./ERC7943RouteTicket.sol";
import {
    TrustReentrancy,
    TrustUnsupported,
    TrustZeroAddress,
    TrustInsufficientBalance,
    TrustInsufficientAllowance
} from "./TrustErrors.sol";

/// @notice Immutable, unaudited ERC-TRUST native reference candidate implementing kernel version 3.
/// @dev No proxy, delegatecall, selfdestruct, public mint, or public burn surface exists; the supply
///      changes only through the typed holding operations, and no holder burn is offered. The kernel
///      types and interfaces are consumed from the generated copy of the normative machine source.
contract TrustToken is TrustStorage, IERC20, IERC7943Fungible, IERCTrustKernel, IERCTrustNativeRoute, IERCTrustHolding {
    using TrustDependencyBinding for TrustNativeTypes.Binding;

    bytes4 internal constant ERC165_INTERFACE_ID = 0x01ffc9a7;
    bytes4 internal constant ERC7943_FUNGIBLE_INTERFACE_ID = 0x3edbb4c4;
    uint16 internal constant REASON_DOMAIN = 1;
    uint16 internal constant REASON_IDENTIFIER = 2;
    uint16 internal constant REASON_TIME = 3;
    uint16 internal constant REASON_AUTHORITY_EPOCH = 4;
    uint16 internal constant REASON_DEPENDENCY_BINDING = 5;
    uint16 internal constant REASON_SHAPE = 6;
    uint16 internal constant REASON_REVERSAL_PAIRING = 7;
    uint16 internal constant REASON_CUSTODY = 8;
    uint16 internal constant REASON_ENTITLEMENT = 9;
    uint16 internal constant REASON_CASE_CONFLICT = 10;
    uint16 internal constant REASON_CURRENT_EFFECT = 11;
    uint16 internal constant REASON_FREEZE_DIRECTION = 12;
    uint16 internal constant REASON_NO_STATE_CHANGE = 13;
    uint16 internal constant REASON_HOLDING_TARGET_ENCUMBERED = 14;
    uint16 internal constant REASON_HOLDING_AMOUNT_UNAVAILABLE = 15;
    uint16 internal constant REASON_FREEZE_TOTAL_OUT_OF_RANGE = 16;
    uint16 internal constant REASON_CASE_AUTHORITY = 17;
    uint16 internal constant REASON_DEPENDENCY_UNAVAILABLE_AT_BIND = 205;
    uint8 internal constant REVERSAL_OPERATION_TAG = 0x80;
    uint8 internal constant HOLDING_OPERATION_FLAG = 0x40;
    uint256 internal constant ACTION_CALLDATA_LENGTH = 644;
    uint256 internal constant REVERSAL_CALLDATA_LENGTH = 420;
    uint256 internal constant HOLDING_CALLDATA_LENGTH = 452;
    uint256 internal constant NATIVE_ACTION_MASK = 0x3f;
    uint256 internal constant NATIVE_REVERSAL_MASK = 0x07;

    modifier nonReentrant() {
        if (_entered != 0) revert TrustReentrancy();
        _entered = 1;
        _;
        _entered = 0;
    }

    modifier onlyGovernor() {
        if (msg.sender != governor) revert TrustUnauthorized(msg.sender, bytes32(0));
        _;
    }

    constructor(
        string memory name_,
        string memory symbol_,
        uint8 decimals_,
        address governor_,
        address initialHolder,
        uint256 initialSupply,
        bytes32 authorityRef,
        address initialAuthority,
        address policy,
        address identity,
        address settlement,
        address entitlement,
        bytes32 schema
    ) {
        if (governor_ == address(0) || initialHolder == address(0) || initialAuthority == address(0)) {
            revert TrustZeroAddress();
        }
        name = name_;
        symbol = symbol_;
        decimals = decimals_;
        governor = governor_;
        _authorities[authorityRef] = TrustNativeTypes.Authority({account: initialAuthority, epoch: 1, active: true});
        emit TrustAuthorityChanged(authorityRef, initialAuthority, 1, true);

        _bind(TrustKernelTypes.BindingKind.POLICY, policy, schema, 1, bytes32(0));
        _bind(TrustKernelTypes.BindingKind.IDENTITY, identity, schema, 1, bytes32(0));
        _bind(TrustKernelTypes.BindingKind.SETTLEMENT, settlement, schema, 1, bytes32(0));
        _bind(TrustKernelTypes.BindingKind.ENTITLEMENT, entitlement, schema, 1, bytes32(0));
        _dependencyEpoch = 1;
        _dependencyRoot = _computeDependencyRoot();
        for (uint8 kind = 0; kind < 4; ++kind) {
            emit TrustDependencyChanged(
                kind, bytes32(0), _bindings[TrustKernelTypes.BindingKind(kind)].bindingHash, _dependencyRoot, 1
            );
        }

        _totalSupply = initialSupply;
        _balances[initialHolder] = initialSupply;
        emit Transfer(address(0), initialHolder, initialSupply);
    }

    // ---------------------------------------------------------------------
    // ERC-165 / ERC-20 / ERC-7943 views
    // ---------------------------------------------------------------------

    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId != 0xffffffff
            && (interfaceId == ERC165_INTERFACE_ID
                || interfaceId == ERC7943_FUNGIBLE_INTERFACE_ID
                || interfaceId == type(IERCTrustKernel).interfaceId
                || interfaceId == type(IERCTrustNativeRoute).interfaceId
                || interfaceId == type(IERCTrustHolding).interfaceId);
    }

    function balanceOf(address account) external view returns (uint256) {
        return _balances[account];
    }

    function totalSupply() external view returns (uint256) {
        return _totalSupply;
    }

    function allowance(address owner, address spender) external view returns (uint256) {
        return _allowances[owner][spender];
    }

    function approve(address spender, uint256 value) external returns (bool) {
        if (spender == address(0)) revert TrustZeroAddress();
        _allowances[msg.sender][spender] = value;
        emit Approval(msg.sender, spender, value);
        return true;
    }

    function transfer(address to, uint256 value) external nonReentrant returns (bool) {
        _ordinaryTransfer(msg.sender, to, value);
        return true;
    }

    function transferFrom(address from, address to, uint256 value) external nonReentrant returns (bool) {
        uint256 current = _allowances[from][msg.sender];
        if (current < value) revert TrustInsufficientAllowance(from, msg.sender, current, value);
        if (current != type(uint256).max) {
            _allowances[from][msg.sender] = current - value;
            emit Approval(from, msg.sender, current - value);
        }
        _ordinaryTransfer(from, to, value);
        return true;
    }

    function canSend(address account) public view returns (bool) {
        return account != address(0) && _restrictionCounts[account] == 0;
    }

    function canReceive(address account) public view returns (bool) {
        return account != address(0) && _restrictionCounts[account] == 0;
    }

    function getFrozenTokens(address account) external view returns (uint256) {
        return _reportedFrozen(account, _frozen[account]);
    }

    /// @dev With nothing frozen and no custody backing, the amount is not compared with the balance:
    ///      that check belongs to the base standard, as ERC-7943 leaves it.
    function canTransfer(address from, address to, uint256 amount) public view returns (bool) {
        if (!canSend(from) || !canReceive(to)) return false;
        if (_frozen[from] == 0 && _custodyBacking[from] == 0) return true;
        return amount <= _ordinaryAvailable(from);
    }

    // ---------------------------------------------------------------------
    // Kernel views
    // ---------------------------------------------------------------------

    function deriveActionId(TrustKernelTypes.ActionRequest calldata request) external view returns (bytes32) {
        return _actionHash(request, true);
    }

    function deriveReversalId(TrustKernelTypes.ReversalRequest calldata request) external view returns (bytes32) {
        return _reversalHash(request, true);
    }

    function actionRecord(bytes32 actionId) external view returns (TrustKernelTypes.ActionRecord memory) {
        return _actions[actionId];
    }

    function receipt(bytes32 commandId) external view returns (TrustKernelTypes.Receipt memory) {
        return _receipts[commandId];
    }

    function caseRecord(bytes32 caseId) external view returns (TrustKernelTypes.CaseRecord memory) {
        return _cases[caseId];
    }

    function dependencyState() external view returns (bytes32 dependencyRoot, uint64 dependencyEpoch) {
        return (_dependencyRoot, _dependencyEpoch);
    }

    /// @dev `full` is computed from the live dependency topology on every call, never stored.
    function trustProfile() external view returns (TrustKernelTypes.ProfileDescriptor memory descriptor) {
        bool full = true;
        for (uint8 kind = 0; kind < 4; ++kind) {
            if (!_bindings[TrustKernelTypes.BindingKind(kind)].live()) {
                full = false;
                break;
            }
        }
        descriptor = TrustKernelTypes.ProfileDescriptor({
            profileId: TrustKernelTypes.PROFILE_NATIVE_FULL,
            profileKind: TrustKernelTypes.ProfileKind.NATIVE_FULL,
            standardVersion: TrustKernelTypes.STANDARD_VERSION,
            actionMask: NATIVE_ACTION_MASK,
            reversalMask: NATIVE_REVERSAL_MASK,
            underlyingToken: address(0),
            manifestHash: _dependencyRoot,
            full: full,
            proxySupported: false
        });
    }

    // ---------------------------------------------------------------------
    // Canonical typed entrypoints
    // ---------------------------------------------------------------------

    function executeRegulatoryAction(TrustKernelTypes.ActionRequest calldata request)
        external
        nonReentrant
        returns (bytes32 receiptHash)
    {
        _requireCalldataLength(ACTION_CALLDATA_LENGTH);
        bytes32 digest = _validateAndAuthorizeAction(request, msg.sender);
        bytes32 evidence = _assessOrRevert(request, digest);
        _consumeActionAuthorization(request, digest, evidence);
        TrustKernelTypes.ActionRequest memory copy = request;
        return _applyActionPrepared(copy);
    }

    function executeRegulatoryReversal(TrustKernelTypes.ReversalRequest calldata request)
        external
        nonReentrant
        returns (bytes32 receiptHash)
    {
        _requireCalldataLength(REVERSAL_CALLDATA_LENGTH);
        bytes32 digest = _validateAndAuthorizeReversal(request, msg.sender);
        bytes32 evidence = _assessReversalOrRevert(request, digest);
        _consumeReversalAuthorization(request);
        return _applyReversalPrepared(request.reversalId, _pendingReversalOf(request, evidence));
    }

    /// @notice Same-transaction exact-use route for the sensitive ERC-7943 selectors.
    function executeERC7943Action(TrustKernelTypes.ActionRequest calldata request)
        external
        nonReentrant
        returns (bytes32 receiptHash)
    {
        _requireCalldataLength(ACTION_CALLDATA_LENGTH);
        bytes32 digest = _validateAndAuthorizeAction(request, msg.sender);
        if (request.action == TrustKernelTypes.ActionKind.RESTRICT) {
            revert TrustInvalidCommand(request.actionId, REASON_SHAPE);
        }
        bytes32 evidence = _assessOrRevert(request, digest);
        _consumeActionAuthorization(request, digest, evidence);
        _pendingCommitments[request.actionId] = TrustNativeTypes.PendingCommitments({
            provenanceCommitment: request.provenanceCommitment,
            settlementCommitment: request.settlementCommitment,
            proceedsCommitment: request.proceedsCommitment,
            entitlementCommitment: request.entitlementCommitment
        });

        bytes memory data;
        bytes4 selector;
        if (request.action == TrustKernelTypes.ActionKind.FREEZE) {
            uint256 target = _freezeTotalAfter(request.subject, request.caseId, request.amount);
            data = abi.encodeCall(
                IERC7943Fungible.setFrozenTokens, (request.subject, _reportedFrozen(request.subject, target))
            );
            selector = IERC7943Fungible.setFrozenTokens.selector;
        } else {
            data =
                abi.encodeCall(IERC7943Fungible.forcedTransfer, (request.source, request.destination, request.amount));
            selector = IERC7943Fungible.forcedTransfer.selector;
        }
        _prepareRoute(request.actionId, selector, keccak256(data), TrustNativeTypes.RouteKind.ACTION);
        (bool ok, bytes memory result) = address(this).call(data);
        if (!ok) _bubble(result);
        return _receipts[request.actionId].receiptHash;
    }

    function executeERC7943Reversal(TrustKernelTypes.ReversalRequest calldata request)
        external
        nonReentrant
        returns (bytes32 receiptHash)
    {
        _requireCalldataLength(REVERSAL_CALLDATA_LENGTH);
        bytes32 digest = _validateAndAuthorizeReversal(request, msg.sender);
        if (request.reversal != TrustKernelTypes.ReversalKind.UNFREEZE) {
            revert TrustInvalidCommand(request.reversalId, REASON_REVERSAL_PAIRING);
        }
        bytes32 evidence = _assessReversalOrRevert(request, digest);
        _consumeReversalAuthorization(request);
        _pendingReversals[request.reversalId] = _pendingReversalOf(request, evidence);
        TrustKernelTypes.ActionRecord storage original = _actions[request.actionId];
        bytes memory data =
            abi.encodeCall(IERC7943Fungible.setFrozenTokens, (original.subject, _reportedAfterUnfreeze(original)));
        _prepareRoute(
            request.reversalId,
            IERC7943Fungible.setFrozenTokens.selector,
            keccak256(data),
            TrustNativeTypes.RouteKind.REVERSAL
        );
        (bool ok, bytes memory result) = address(this).call(data);
        if (!ok) _bubble(result);
        return _receipts[request.reversalId].receiptHash;
    }

    /// @dev Raw calls always fail: a ticket can only exist during an executing wrapper call.
    function setFrozenTokens(address account, uint256 amount) external returns (bool result) {
        TrustNativeTypes.RouteTicket memory ticket =
            _consumeRoute(IERC7943Fungible.setFrozenTokens.selector, keccak256(msg.data));
        if (ticket.routeKind == TrustNativeTypes.RouteKind.ACTION) {
            TrustKernelTypes.ActionRecord storage record = _actions[ticket.commandId];
            if (
                record.action != TrustKernelTypes.ActionKind.FREEZE || record.subject != account
                    || _reportedFrozen(account, _freezeTotalAfter(account, record.caseId, record.amount)) != amount
            ) {
                revert TrustRouteMismatch(_routeId());
            }
            _applyActionPrepared(_requestFromRecord(ticket.commandId, record));
            return true;
        }
        if (ticket.routeKind == TrustNativeTypes.RouteKind.REVERSAL) {
            TrustNativeTypes.PendingReversal memory pending = _pendingReversals[ticket.commandId];
            TrustKernelTypes.ActionRecord storage original = _actions[pending.actionId];
            if (original.subject != account || _reportedAfterUnfreeze(original) != amount) {
                revert TrustRouteMismatch(_routeId());
            }
            delete _pendingReversals[ticket.commandId];
            _applyReversalPrepared(ticket.commandId, pending);
            return true;
        }
        revert TrustRouteMismatch(_routeId());
    }

    function forcedTransfer(address from, address to, uint256 amount) external returns (bool result) {
        TrustNativeTypes.RouteTicket memory ticket =
            _consumeRoute(IERC7943Fungible.forcedTransfer.selector, keccak256(msg.data));
        if (ticket.routeKind != TrustNativeTypes.RouteKind.ACTION) revert TrustRouteMismatch(_routeId());
        TrustKernelTypes.ActionRecord storage record = _actions[ticket.commandId];
        if (
            !TrustNativeDecision.isForcedTransferAction(record.action) || record.source != from
                || record.destination != to || record.amount != amount
        ) {
            revert TrustRouteMismatch(_routeId());
        }
        _applyActionPrepared(_requestFromRecord(ticket.commandId, record));
        return true;
    }

    // ---------------------------------------------------------------------
    // Typed holding operations
    // ---------------------------------------------------------------------

    function deriveHoldingOperationId(TrustKernelTypes.HoldingRequest calldata request)
        external
        view
        returns (bytes32)
    {
        return _holdingHash(request, true);
    }

    function holdingReceiptHash(bytes32 operationId) external view returns (bytes32) {
        return _holdingReceipts[operationId];
    }

    /// @notice ISSUE, REDEEM, or REKEY submitted by an issuer authority. A holding operation belongs to no
    ///         case and writes only balances, the total supply, its identifier, its holding nonce, and its
    ///         receipt hash; it changes no regulatory state.
    function executeHoldingOperation(TrustKernelTypes.HoldingRequest calldata request)
        external
        nonReentrant
        returns (bytes32 receiptHash)
    {
        _requireCalldataLength(HOLDING_CALLDATA_LENGTH);
        uint256 moved = _validateAndAuthorizeHolding(request, msg.sender);
        bytes32 evidence = _assessHoldingOrRevert(request, moved);
        _usedHoldingNonces[request.authorityRef][request.authorityEpoch][request.nonce] = true;
        return _applyHolding(request, moved, evidence);
    }

    // ---------------------------------------------------------------------
    // Governance and versioned dependency bindings
    // ---------------------------------------------------------------------

    function configureAuthority(
        bytes32 authorityRef,
        address account,
        bool active,
        bytes32 governanceAuthorizationId,
        uint256 governanceNonce
    ) external onlyGovernor {
        uint64 epoch = _updateAuthority(
            _authorities, authorityRef, account, active, governanceAuthorizationId, governanceNonce
        );
        emit TrustAuthorityChanged(authorityRef, account, epoch, active);
    }

    /// @dev The register of issuer authorities is kept apart from the command authorities under the same
    ///      rules: every change advances the epoch, so requests built under the previous epoch are stale.
    function configureIssuerAuthority(
        bytes32 authorityRef,
        address account,
        bool active,
        bytes32 governanceAuthorizationId,
        uint256 governanceNonce
    ) external onlyGovernor {
        uint64 epoch = _updateAuthority(
            _issuerAuthorities, authorityRef, account, active, governanceAuthorizationId, governanceNonce
        );
        emit TrustIssuerAuthorityChanged(authorityRef, account, epoch, active);
    }

    /// @dev Every rebind of any kind advances the global dependency epoch by exactly one and
    ///      recomputes the ordered dependency root, so commands built under the previous root are stale.
    function rebindDependency(
        TrustKernelTypes.BindingKind kind,
        address dependency,
        bytes32 schema,
        bytes32 governanceAuthorizationId,
        uint256 governanceNonce
    ) external onlyGovernor {
        _consumeGovernance(governanceAuthorizationId, governanceNonce);
        TrustNativeTypes.Binding storage bindingConfig = _bindings[kind];
        bytes32 previous = bindingConfig.bindingHash;
        _bind(kind, dependency, schema, bindingConfig.epoch + 1, governanceAuthorizationId);
        _dependencyEpoch += 1;
        _dependencyRoot = _computeDependencyRoot();
        emit TrustDependencyChanged(uint8(kind), previous, bindingConfig.bindingHash, _dependencyRoot, _dependencyEpoch);
    }

    // ---------------------------------------------------------------------
    // Validation and assessment
    // ---------------------------------------------------------------------

    function _validateAndAuthorizeAction(TrustKernelTypes.ActionRequest calldata request, address caller)
        internal
        view
        returns (bytes32 digest)
    {
        _requireDomain(request.actionId, request.domain);
        if (request.actionId == bytes32(0) || request.actionId != _actionHash(request, true)) {
            revert TrustInvalidCommand(request.actionId, REASON_IDENTIFIER);
        }
        if (_actions[request.actionId].lifecycle != TrustKernelTypes.Lifecycle.NONE) {
            revert TrustReplay(request.actionId);
        }
        _requireWindow(request.actionId, request.validAfter, request.validBefore);
        _requireAuthority(_authorities, request.actionId, request.authorityRef, request.authorityEpoch, caller);
        _requireDependencyPair(request.actionId, request.dependencyRoot, request.dependencyEpoch);
        _requireFreshNonce(request.authorityRef, request.authorityEpoch, request.nonce);
        _validateActionShape(request);
        digest = _actionHash(request, false);
    }

    function _validateAndAuthorizeReversal(TrustKernelTypes.ReversalRequest calldata request, address caller)
        internal
        view
        returns (bytes32 digest)
    {
        _requireDomain(request.reversalId, request.domain);
        if (request.reversalId == bytes32(0) || request.reversalId != _reversalHash(request, true)) {
            revert TrustInvalidCommand(request.reversalId, REASON_IDENTIFIER);
        }
        if (_receipts[request.reversalId].receiptKind != TrustKernelTypes.ReceiptKind.NONE) {
            revert TrustReplay(request.reversalId);
        }
        _requireWindow(request.reversalId, request.validAfter, request.validBefore);
        _requireAuthority(_authorities, request.reversalId, request.authorityRef, request.authorityEpoch, caller);
        _requireDependencyPair(request.reversalId, request.dependencyRoot, request.dependencyEpoch);
        _requireFreshNonce(request.authorityRef, request.authorityEpoch, request.nonce);
        // The common rule (reason 6): a provenance commitment, and a zero destination unless the reversal is
        // a RELEASE. Reading the destination here also rejects dirty high bits before any external call.
        address destination = request.destination;
        if (
            request.provenanceCommitment == bytes32(0)
                || (destination != address(0) && request.reversal != TrustKernelTypes.ReversalKind.RELEASE)
        ) {
            revert TrustInvalidCommand(request.reversalId, REASON_SHAPE);
        }
        TrustKernelTypes.ActionRecord storage original = _actions[request.actionId];
        if (_cases[original.caseId].phase == TrustKernelTypes.CasePhase.TERMINAL) {
            revert TrustTerminal(original.caseId);
        }
        if (original.lifecycle != TrustKernelTypes.Lifecycle.APPLIED) {
            revert TrustInvalidCommand(request.reversalId, REASON_CURRENT_EFFECT);
        }
        if (!TrustNativeDecision.reversalMatches(original.action, request.reversal)) {
            revert TrustInvalidCommand(request.reversalId, REASON_REVERSAL_PAIRING);
        }
        _validateCurrentEffect(request.reversalId, request.actionId, request.reversal, original);
        if (request.reversal != TrustKernelTypes.ReversalKind.RELEASE && request.authorityRef != original.authorityRef)
        {
            revert TrustInvalidCommand(request.reversalId, REASON_CASE_AUTHORITY);
        }
        // The destination rule of a RELEASE, after the current effect (reason 6): a nonzero destination is
        // neither the custodian nor the declared prior holder, and only an IDENTITY binding that judges
        // holders can admit it.
        if (destination != address(0)) {
            TrustNativeTypes.CustodyRecord storage custody = _custody[original.caseId];
            if (
                destination == custody.custodian || destination == custody.declaredPriorHolder
                    || !_bindings[TrustKernelTypes.BindingKind.IDENTITY].judgesHolders
            ) {
                revert TrustInvalidCommand(request.reversalId, REASON_SHAPE);
            }
        }
        digest = _reversalHash(request, false);
    }

    /// @dev Typed holding validation, in order: domain, identifier, replay of the identifier, validity
    ///      window, issuer authority epoch and account, dependency pair, holding nonce, the field and role
    ///      rules (reason 6), and the state rules (reasons 14 and 15). Returns the amount the operation
    ///      moves: the request amount for ISSUE and REDEEM, and the balance of the old wallet for REKEY.
    function _validateAndAuthorizeHolding(TrustKernelTypes.HoldingRequest calldata request, address caller)
        internal
        view
        returns (uint256 moved)
    {
        bytes32 operationId = request.operationId;
        _requireDomain(operationId, request.domain);
        if (operationId == bytes32(0) || operationId != _holdingHash(request, true)) {
            revert TrustInvalidCommand(operationId, REASON_IDENTIFIER);
        }
        if (_holdingReceipts[operationId] != bytes32(0)) revert TrustReplay(operationId);
        _requireWindow(operationId, request.validAfter, request.validBefore);
        _requireAuthority(_issuerAuthorities, operationId, request.authorityRef, request.authorityEpoch, caller);
        _requireDependencyPair(operationId, request.dependencyRoot, request.dependencyEpoch);
        if (_usedHoldingNonces[request.authorityRef][request.authorityEpoch][request.nonce]) {
            revert TrustReplay(TrustNativeDecision.holdingNonceKey(
                    request.authorityRef, request.authorityEpoch, request.nonce
                ));
        }

        TrustKernelTypes.HoldingKind operation = request.operation;
        address account = request.account;
        address counterparty = request.counterparty;
        uint256 amount = request.amount;
        bool rekey = operation == TrustKernelTypes.HoldingKind.REKEY;
        // Field and role rules (reason 6). Every custody record encumbers a nonzero amount, so an account
        // is the custodian of an active custody record exactly when it carries custody backing.
        if (
            request.referenceCommitment == bytes32(0) || account == address(0) || amount == 0
                || (rekey
                        ? counterparty == address(0) || counterparty == account || account == address(this)
                        || counterparty == address(this) || _custodyBacking[account] != 0
                        || _custodyBacking[counterparty] != 0
                        || !_bindings[TrustKernelTypes.BindingKind.IDENTITY].judgesHolders
                        : counterparty != address(0))
        ) {
            revert TrustInvalidCommand(operationId, REASON_SHAPE);
        }

        // State rules. The old wallet's custody backing is already refused by the role rule above.
        if (rekey
                ? _holdsRegulatoryState(account) || _holdsRegulatoryState(counterparty)
                : _restrictionCounts[account] != 0) {
            revert TrustInvalidCommand(operationId, REASON_HOLDING_TARGET_ENCUMBERED);
        }
        moved = rekey ? _balances[account] : amount;
        if (operation == TrustKernelTypes.HoldingKind.ISSUE
                ? amount > type(uint256).max - _totalSupply
                : rekey ? moved < amount : amount > _ordinaryAvailable(account)) {
            revert TrustInvalidCommand(operationId, REASON_HOLDING_AMOUNT_UNAVAILABLE);
        }
    }

    function _holdsRegulatoryState(address account) internal view returns (bool) {
        return _restrictionCounts[account] != 0 || _frozen[account] != 0;
    }

    // The checks below are shared by actions, reversals, and holding operations, which apply them in
    // the same order; commandId is the identifier the failure reports.

    function _requireDomain(bytes32 commandId, bytes32 domain) internal pure {
        if (domain != TrustKernelTypes.DOMAIN) revert TrustInvalidCommand(commandId, REASON_DOMAIN);
    }

    function _requireWindow(bytes32 commandId, uint48 validAfter, uint48 validBefore) internal view {
        if (block.timestamp < validAfter || validBefore == 0 || block.timestamp > validBefore) {
            revert TrustInvalidCommand(commandId, REASON_TIME);
        }
    }

    function _requireDependencyPair(bytes32 commandId, bytes32 root, uint64 epoch) internal view {
        if (root != _dependencyRoot || epoch != _dependencyEpoch) {
            revert TrustInvalidCommand(commandId, REASON_DEPENDENCY_BINDING);
        }
    }

    function _requireAuthority(
        mapping(bytes32 => TrustNativeTypes.Authority) storage register,
        bytes32 commandId,
        bytes32 authorityRef,
        uint64 authorityEpoch,
        address caller
    ) internal view {
        TrustNativeTypes.Authority storage authority_ = register[authorityRef];
        if (authority_.epoch != authorityEpoch) revert TrustInvalidCommand(commandId, REASON_AUTHORITY_EPOCH);
        if (!authority_.active || caller != authority_.account) revert TrustUnauthorized(caller, authorityRef);
    }

    function _requireFreshNonce(bytes32 authorityRef, uint64 authorityEpoch, uint256 nonce) internal view {
        if (_usedNonces[authorityRef][authorityEpoch][nonce]) {
            revert TrustReplay(TrustNativeDecision.nonceKey(authorityRef, authorityEpoch, nonce));
        }
    }

    /// @dev Per-action field rules and the case transition table. Reason codes follow shapeRules.
    function _validateActionShape(TrustKernelTypes.ActionRequest calldata request) internal view {
        if (request.subject == address(0) || request.caseId == bytes32(0) || request.provenanceCommitment == bytes32(0))
        {
            revert TrustInvalidCommand(request.actionId, REASON_SHAPE);
        }
        TrustKernelTypes.CaseRecord storage caseState = _cases[request.caseId];
        if (caseState.phase == TrustKernelTypes.CasePhase.TERMINAL) revert TrustTerminal(request.caseId);
        TrustKernelTypes.ActionKind action = request.action;

        if (action == TrustKernelTypes.ActionKind.FREEZE) {
            if (
                request.source != request.subject || request.destination != address(0)
                    || request.custodian != address(0)
            ) {
                revert TrustInvalidCommand(request.actionId, REASON_SHAPE);
            }
            uint256 priorTarget = _requireOverlayAdmissible(request, caseState, TrustKernelTypes.CaseFamily.FREEZE);
            if (request.amount <= priorTarget) {
                revert TrustInvalidCommand(request.actionId, REASON_FREEZE_DIRECTION);
            }
            if (request.amount - priorTarget > type(uint256).max - _frozen[request.subject]) {
                revert TrustInvalidCommand(request.actionId, REASON_FREEZE_TOTAL_OUT_OF_RANGE);
            }
        } else if (action == TrustKernelTypes.ActionKind.RESTRICT) {
            if (
                request.source != request.subject || request.destination != address(0)
                    || request.custodian != address(0) || request.amount != 0
            ) {
                revert TrustInvalidCommand(request.actionId, REASON_SHAPE);
            }
            _requireOverlayAdmissible(request, caseState, TrustKernelTypes.CaseFamily.RESTRICT);
            if (caseState.phase == TrustKernelTypes.CasePhase.OPEN) {
                revert TrustInvalidCommand(request.actionId, REASON_NO_STATE_CHANGE);
            }
        } else {
            if (
                request.source == address(0) || request.destination == address(0)
                    || request.source == request.destination || request.amount == 0
            ) {
                revert TrustInvalidCommand(request.actionId, REASON_SHAPE);
            }
            if (action == TrustKernelTypes.ActionKind.SEIZE) {
                if (
                    request.subject != request.source || request.custodian == address(0)
                        || request.destination != request.custodian
                ) {
                    revert TrustInvalidCommand(request.actionId, REASON_SHAPE);
                }
                if (caseState.phase == TrustKernelTypes.CasePhase.OPEN) {
                    revert TrustInvalidCommand(
                        request.actionId,
                        caseState.family == TrustKernelTypes.CaseFamily.CUSTODY ? REASON_CUSTODY : REASON_CASE_CONFLICT
                    );
                }
            } else {
                if (request.custodian != address(0)) revert TrustInvalidCommand(request.actionId, REASON_SHAPE);
                if (caseState.phase == TrustKernelTypes.CasePhase.OPEN) {
                    if (caseState.family != TrustKernelTypes.CaseFamily.CUSTODY) {
                        revert TrustInvalidCommand(request.actionId, REASON_CASE_CONFLICT);
                    }
                } else if (request.subject != request.source) {
                    revert TrustInvalidCommand(request.actionId, REASON_SHAPE);
                }
            }
        }

        if (action == TrustKernelTypes.ActionKind.LIQUIDATE) {
            if (request.settlementCommitment == bytes32(0) || request.proceedsCommitment == bytes32(0)) {
                revert TrustInvalidCommand(request.actionId, REASON_SHAPE);
            }
        } else if (request.settlementCommitment != bytes32(0) || request.proceedsCommitment != bytes32(0)) {
            revert TrustInvalidCommand(request.actionId, REASON_SHAPE);
        }
        if (action == TrustKernelTypes.ActionKind.RECOVER) {
            if (request.entitlementCommitment == bytes32(0)) {
                revert TrustInvalidCommand(request.actionId, REASON_SHAPE);
            }
            if (_consumedEntitlements[request.entitlementCommitment]) {
                revert TrustInvalidCommand(request.actionId, REASON_ENTITLEMENT);
            }
        } else if (request.entitlementCommitment != bytes32(0)) {
            revert TrustInvalidCommand(request.actionId, REASON_SHAPE);
        }
    }

    function _requireOverlayAdmissible(
        TrustKernelTypes.ActionRequest calldata request,
        TrustKernelTypes.CaseRecord storage caseState,
        TrustKernelTypes.CaseFamily family
    ) internal view returns (uint256 priorTarget) {
        if (caseState.phase == TrustKernelTypes.CasePhase.NONE) return 0;
        TrustKernelTypes.ActionRecord storage head = _actions[caseState.headActionId];
        if (caseState.family != family || head.subject != request.subject) {
            revert TrustInvalidCommand(request.actionId, REASON_CASE_CONFLICT);
        }
        if (head.authorityRef != request.authorityRef) {
            revert TrustInvalidCommand(request.actionId, REASON_CASE_AUTHORITY);
        }
        return head.amount;
    }

    function _assessOrRevert(TrustKernelTypes.ActionRequest calldata request, bytes32 digest)
        internal
        view
        returns (bytes32 evidence)
    {
        uint8 operation = uint8(request.action);
        evidence = _assessBinding(
            request.actionId,
            TrustKernelTypes.BindingKind.POLICY,
            digest,
            operation,
            request.subject,
            request.destination,
            request.amount
        );
        if (request.destination != address(0)) {
            evidence = _chainEvidence(
                evidence,
                _assessBinding(
                    request.actionId,
                    TrustKernelTypes.BindingKind.IDENTITY,
                    digest,
                    operation,
                    request.subject,
                    request.destination,
                    request.amount
                )
            );
        }
        if (request.action == TrustKernelTypes.ActionKind.LIQUIDATE) {
            evidence = _chainEvidence(
                evidence,
                _assessBinding(
                    request.actionId,
                    TrustKernelTypes.BindingKind.SETTLEMENT,
                    digest,
                    operation,
                    request.subject,
                    request.destination,
                    request.amount
                )
            );
        }
        if (request.action == TrustKernelTypes.ActionKind.RECOVER) {
            evidence = _chainEvidence(
                evidence,
                _assessBinding(
                    request.actionId,
                    TrustKernelTypes.BindingKind.ENTITLEMENT,
                    digest,
                    operation,
                    request.subject,
                    request.destination,
                    request.amount
                )
            );
        }
    }

    function _assessReversalOrRevert(TrustKernelTypes.ReversalRequest calldata request, bytes32 digest)
        internal
        view
        returns (bytes32 evidence)
    {
        TrustKernelTypes.ActionRecord storage original = _actions[request.actionId];
        bool release = request.reversal == TrustKernelTypes.ReversalKind.RELEASE;
        // A RELEASE credits its effective destination: the request's destination when nonzero, otherwise
        // the declared prior holder, which is the source of the referenced SEIZE.
        address destination =
            release ? (request.destination == address(0) ? original.source : request.destination) : original.subject;
        uint8 operation = REVERSAL_OPERATION_TAG | uint8(request.reversal);
        evidence = _assessBinding(
            request.reversalId,
            TrustKernelTypes.BindingKind.POLICY,
            digest,
            operation,
            original.subject,
            destination,
            original.amount
        );
        // RELEASE credits an account of the declared prior holder, so it consults IDENTITY about that
        // account, as every action that credits an account does.
        if (release) {
            evidence = _chainEvidence(
                evidence,
                _assessBinding(
                    request.reversalId,
                    TrustKernelTypes.BindingKind.IDENTITY,
                    digest,
                    operation,
                    original.subject,
                    destination,
                    original.amount
                )
            );
        }
    }

    /// @dev ISSUE consults POLICY and then IDENTITY about the credited account, REKEY consults IDENTITY about
    ///      the two wallets and the balance it moves, and REDEEM consults no binding. The operation code is
    ///      0x40 | HoldingKind.
    function _assessHoldingOrRevert(TrustKernelTypes.HoldingRequest calldata request, uint256 moved)
        internal
        view
        returns (bytes32 evidence)
    {
        TrustKernelTypes.HoldingKind operation = request.operation;
        if (operation == TrustKernelTypes.HoldingKind.REDEEM) return bytes32(0);
        bytes32 operationId = request.operationId;
        bytes32 digest = _holdingHash(request, false);
        uint8 code = HOLDING_OPERATION_FLAG | uint8(operation);
        address account = request.account;
        if (operation == TrustKernelTypes.HoldingKind.ISSUE) {
            evidence =
                _assessBinding(operationId, TrustKernelTypes.BindingKind.POLICY, digest, code, account, account, moved);
            evidence = _chainEvidence(
                evidence,
                _assessBinding(
                    operationId, TrustKernelTypes.BindingKind.IDENTITY, digest, code, account, account, moved
                )
            );
        } else {
            evidence = _assessBinding(
                operationId, TrustKernelTypes.BindingKind.IDENTITY, digest, code, account, request.counterparty, moved
            );
        }
    }

    function _assessBinding(
        bytes32 commandId,
        TrustKernelTypes.BindingKind kind,
        bytes32 digest,
        uint8 operation,
        address subject,
        address destination,
        uint256 amount
    ) internal view returns (bytes32 evidence) {
        TrustNativeTypes.Binding storage binding = _bindings[kind];
        (TrustKernelTypes.AssessmentOutcome outcome, bytes32 reported, uint16 reason) =
            binding.assess(kind, digest, operation, subject, destination, amount);
        if (outcome == TrustKernelTypes.AssessmentOutcome.REJECTED) revert TrustRejected(commandId, reason);
        if (outcome == TrustKernelTypes.AssessmentOutcome.OPERATIONAL_FAILURE) {
            revert TrustOperationalFailure(commandId, reason, binding.bindingHash);
        }
        evidence = reported;
    }

    function _chainEvidence(bytes32 accumulated, bytes32 next) internal pure returns (bytes32) {
        return keccak256(abi.encode(accumulated, next));
    }

    // ---------------------------------------------------------------------
    // State transitions and receipts
    // ---------------------------------------------------------------------

    function _consumeActionAuthorization(
        TrustKernelTypes.ActionRequest calldata request,
        bytes32 digest,
        bytes32 evidence
    ) internal {
        _usedNonces[request.authorityRef][request.authorityEpoch][request.nonce] = true;
        _actions[request.actionId] = TrustKernelTypes.ActionRecord({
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

    function _consumeReversalAuthorization(TrustKernelTypes.ReversalRequest calldata request) internal {
        _usedNonces[request.authorityRef][request.authorityEpoch][request.nonce] = true;
    }

    function _pendingReversalOf(TrustKernelTypes.ReversalRequest calldata request, bytes32 evidence)
        internal
        pure
        returns (TrustNativeTypes.PendingReversal memory)
    {
        return TrustNativeTypes.PendingReversal({
            actionId: request.actionId,
            provenanceCommitment: request.provenanceCommitment,
            authorityRef: request.authorityRef,
            assessmentEvidence: evidence,
            reversal: uint8(request.reversal),
            destination: request.destination
        });
    }

    function _applyActionPrepared(TrustKernelTypes.ActionRequest memory request)
        internal
        returns (bytes32 receiptHash)
    {
        TrustKernelTypes.ActionRecord storage record = _actions[request.actionId];
        if (record.lifecycle != TrustKernelTypes.Lifecycle.PREPARED) revert TrustReplay(request.actionId);
        TrustKernelTypes.CaseRecord storage caseState = _cases[request.caseId];
        bytes32 preState = _observation(request.subject, request.source, request.destination, request.caseId);

        if (request.action == TrustKernelTypes.ActionKind.FREEZE) {
            TrustNativeTypes.EffectHead storage head = _overlayHeads[request.caseId];
            record.priorAmount = _actions[head.actionId].amount;
            _frozen[request.subject] += request.amount - record.priorAmount;
            _pushEffect(request.actionId, head);
            emit Frozen(request.subject, _reportedFrozen(request.subject, _frozen[request.subject]));
            _openOverlay(caseState, TrustKernelTypes.CaseFamily.FREEZE, request.actionId);
        } else if (request.action == TrustKernelTypes.ActionKind.RESTRICT) {
            _pushEffect(request.actionId, _overlayHeads[request.caseId]);
            _restrictionCounts[request.subject] += 1;
            _openOverlay(caseState, TrustKernelTypes.CaseFamily.RESTRICT, request.actionId);
        } else if (request.action == TrustKernelTypes.ActionKind.SEIZE) {
            _requireUnbacked(request.source, request.amount, request.actionId);
            _move(request.source, request.custodian, request.amount);
            _custody[request.caseId] = TrustNativeTypes.CustodyRecord({
                custodian: request.custodian,
                declaredPriorHolder: request.source,
                encumberedAmount: request.amount,
                actionId: request.actionId,
                active: true
            });
            _custodyBacking[request.custodian] += request.amount;
            emit Frozen(request.custodian, _reportedFrozen(request.custodian, _frozen[request.custodian]));
            emit ForcedTransfer(request.source, request.custodian, request.amount);
            caseState.phase = TrustKernelTypes.CasePhase.OPEN;
            caseState.family = TrustKernelTypes.CaseFamily.CUSTODY;
            caseState.headActionId = request.actionId;
        } else {
            bool consumedCustody = _consumeMatchingCustody(request);
            if (consumedCustody) {
                emit Frozen(request.source, _reportedFrozen(request.source, _frozen[request.source]));
            } else {
                _requireUnbacked(request.source, request.amount, request.actionId);
            }
            _move(request.source, request.destination, request.amount);
            if (request.action == TrustKernelTypes.ActionKind.RECOVER) {
                _consumedEntitlements[request.entitlementCommitment] = true;
            }
            emit ForcedTransfer(request.source, request.destination, request.amount);
            if (!consumedCustody) caseState.family = TrustKernelTypes.CaseFamily.DISPOSITION;
            caseState.phase = TrustKernelTypes.CasePhase.TERMINAL;
            caseState.headActionId = bytes32(0);
        }
        caseState.generation += 1;

        record.lifecycle = TrustKernelTypes.Lifecycle.APPLIED;
        bytes32 postState = _observation(request.subject, request.source, request.destination, request.caseId);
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
        delete _pendingCommitments[request.actionId];
        emit RegulatoryActionApplied(request.actionId, uint8(request.action), request.caseId, receiptHash);
    }

    function _applyReversalPrepared(bytes32 reversalId, TrustNativeTypes.PendingReversal memory pending)
        internal
        returns (bytes32 receiptHash)
    {
        TrustKernelTypes.ActionRecord storage original = _actions[pending.actionId];
        if (original.lifecycle != TrustKernelTypes.Lifecycle.APPLIED) revert TrustReplay(reversalId);
        TrustKernelTypes.CaseRecord storage caseState = _cases[original.caseId];
        TrustNativeTypes.CustodyRecord storage custody = _custody[original.caseId];
        // The receipt's source and destination, which the observation also names: the custodian and the
        // effective destination for RELEASE, and the subject for UNFREEZE and UNRESTRICT.
        bool release = pending.reversal == uint8(TrustKernelTypes.ReversalKind.RELEASE);
        address source = release ? custody.custodian : original.subject;
        address destination = release
            ? (pending.destination == address(0) ? custody.declaredPriorHolder : pending.destination)
            : original.subject;
        bytes32 preState = _observation(original.subject, source, destination, original.caseId);

        if (pending.reversal == uint8(TrustKernelTypes.ReversalKind.UNFREEZE)) {
            bytes32 parent = _popEffect(_effects[pending.actionId], _overlayHeads[original.caseId]);
            _frozen[original.subject] -= original.amount - original.priorAmount;
            emit Frozen(original.subject, _reportedFrozen(original.subject, _frozen[original.subject]));
            if (parent != bytes32(0)) {
                caseState.headActionId = parent;
            } else {
                _closeCase(caseState);
            }
        } else if (pending.reversal == uint8(TrustKernelTypes.ReversalKind.UNRESTRICT)) {
            _popEffect(_effects[pending.actionId], _overlayHeads[original.caseId]);
            _restrictionCounts[original.subject] -= 1;
            _closeCase(caseState);
        } else {
            _custodyBacking[custody.custodian] -= original.amount;
            custody.active = false;
            custody.encumberedAmount = 0;
            emit Frozen(source, _reportedFrozen(source, _frozen[source]));
            _move(source, destination, original.amount);
            emit ForcedTransfer(source, destination, original.amount);
            _closeCase(caseState);
        }
        caseState.generation += 1;

        original.lifecycle = TrustKernelTypes.Lifecycle.REVERSED;
        bytes32 postState = _observation(original.subject, source, destination, original.caseId);
        receiptHash = _storeReceipt(
            TrustKernelTypes.Receipt({
                receiptKind: TrustKernelTypes.ReceiptKind.REVERSAL,
                commandId: reversalId,
                commandKind: pending.reversal,
                parentCommandId: pending.actionId,
                subject: original.subject,
                source: source,
                destination: destination,
                amount: original.amount,
                caseId: original.caseId,
                authorityRef: pending.authorityRef,
                dependencyRoot: _dependencyRoot,
                provenanceCommitment: pending.provenanceCommitment,
                assessmentEvidence: pending.assessmentEvidence,
                preState: preState,
                postState: postState,
                externalCommitment: bytes32(0),
                receiptHash: bytes32(0)
            })
        );
        emit RegulatoryReversalApplied(reversalId, pending.reversal, pending.actionId, receiptHash);
    }

    /// @dev hashes.receiptHash: keccak256 of the domain followed by every receipt field except
    ///      receiptHash, in schema order. The memory struct holds those sixteen fields as sixteen
    ///      consecutive words, which is exactly their canonical ABI encoding.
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

    /// @dev Applies a validated and assessed holding operation, stores its receipt hash under the operation
    ///      identifier, and emits HoldingOperationApplied as the final log. The balances of a zero
    ///      counterparty read as zero: no path credits the zero address (the constructor, `_move`, and
    ///      ISSUE all refuse it), so its balance is never written.
    function _applyHolding(TrustKernelTypes.HoldingRequest calldata request, uint256 moved, bytes32 evidence)
        internal
        returns (bytes32 receiptHash)
    {
        TrustKernelTypes.HoldingKind operation = request.operation;
        address account = request.account;
        address counterparty = request.counterparty;
        TrustKernelTypes.HoldingReceipt memory record = TrustKernelTypes.HoldingReceipt({
            operationId: request.operationId,
            operation: operation,
            account: account,
            counterparty: counterparty,
            amount: moved,
            referenceCommitment: request.referenceCommitment,
            authorityRef: request.authorityRef,
            // The root the operation was validated against, which equals the request's root.
            dependencyRoot: _dependencyRoot,
            assessmentEvidence: evidence,
            stateCommitment: bytes32(0),
            accountBalanceBefore: _balances[account],
            accountBalanceAfter: 0,
            counterpartyBalanceBefore: _balances[counterparty],
            counterpartyBalanceAfter: 0,
            totalSupplyBefore: _totalSupply,
            totalSupplyAfter: 0,
            receiptHash: bytes32(0)
        });

        if (operation == TrustKernelTypes.HoldingKind.ISSUE) {
            _totalSupply += moved;
            _balances[account] += moved;
            emit Transfer(address(0), account, moved);
        } else if (operation == TrustKernelTypes.HoldingKind.REDEEM) {
            _balances[account] -= moved;
            _totalSupply -= moved;
            emit Transfer(account, address(0), moved);
        } else {
            _move(account, counterparty, moved);
            emit ForcedTransfer(account, counterparty, moved);
        }

        record.accountBalanceAfter = _balances[account];
        record.counterpartyBalanceAfter = _balances[counterparty];
        record.totalSupplyAfter = _totalSupply;
        receiptHash = _holdingReceiptOf(record);
        _holdingReceipts[record.operationId] = receiptHash;
        // HoldingOperationApplied carries the receipt fields in declared order: the first three as topics
        // and fields 3 to 16, consecutive words of the memory receipt, as its data.
        bytes32 topic = HoldingOperationApplied.selector;
        assembly ("memory-safe") {
            log4(add(record, 0x60), 0x1c0, topic, mload(record), mload(add(record, 0x20)), mload(add(record, 0x40)))
        }
    }

    /// @dev hashes.stateCommitment and hashes.holdingReceiptHash. The memory receipt holds its fields as
    ///      consecutive words in declared order: the first ten are the receipt preimage after the domain
    ///      and the holding receipt tag, and fields 10 to 15 are the state commitment inputs after the
    ///      domain. Writes stateCommitment and receiptHash into the record.
    function _holdingReceiptOf(TrustKernelTypes.HoldingReceipt memory record)
        internal
        pure
        returns (bytes32 receiptHash)
    {
        bytes32 domain = TrustKernelTypes.DOMAIN;
        bytes32 tag = TrustKernelTypes.HOLDING_RECEIPT_TAG;
        assembly ("memory-safe") {
            let ptr := mload(0x40)
            mstore(ptr, domain)
            mcopy(add(ptr, 0x20), add(record, 0x140), 0xc0)
            mstore(add(record, 0x120), keccak256(ptr, 0xe0))
            mstore(add(ptr, 0x20), tag)
            mcopy(add(ptr, 0x40), record, 0x140)
            receiptHash := keccak256(ptr, 0x180)
        }
        record.receiptHash = receiptHash;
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

    // ---------------------------------------------------------------------
    // Internal helpers
    // ---------------------------------------------------------------------

    function _ordinaryTransfer(address from, address to, uint256 amount) internal {
        if (from == address(0) || to == address(0)) revert TrustZeroAddress();
        uint256 balance = _balances[from];
        if (balance < amount) revert TrustInsufficientBalance(from, balance, amount);
        if (!canSend(from)) revert ERC7943CannotSend(from);
        if (!canReceive(to)) revert ERC7943CannotReceive(to);
        uint256 available = _ordinaryAvailable(from);
        if (amount > available) revert ERC7943InsufficientUnfrozenBalance(from, amount, available);
        _move(from, to, amount);
    }

    // The ERC-7943 projection fits one word even when the exact target and backing sum does not.
    function _reportedFrozen(address account, uint256 target) internal view returns (uint256) {
        uint256 backing = _custodyBacking[account];
        return backing > type(uint256).max - target ? type(uint256).max : target + backing;
    }

    function _freezeTotalAfter(address account, bytes32 caseId, uint256 target) internal view returns (uint256) {
        uint256 priorTarget = _actions[_overlayHeads[caseId].actionId].amount;
        return _frozen[account] + (target - priorTarget);
    }

    function _reportedAfterUnfreeze(TrustKernelTypes.ActionRecord storage original) internal view returns (uint256) {
        return _reportedFrozen(original.subject, _frozen[original.subject] - (original.amount - original.priorAmount));
    }

    function _ordinaryAvailable(address account) internal view returns (uint256) {
        uint256 balance = _balances[account];
        uint256 backing = _custodyBacking[account];
        if (backing >= balance) return 0;
        uint256 ownPhysical = balance - backing;
        uint256 frozen = _frozen[account];
        return frozen >= ownPhysical ? 0 : ownPhysical - frozen;
    }

    /// @dev The credit is checked arithmetic: the supply is no longer fixed, so the bound on a balance is the
    ///      issuance limit of the total supply rather than a constant.
    function _move(address from, address to, uint256 amount) internal {
        if (from == address(0) || to == address(0)) revert TrustZeroAddress();
        uint256 balance = _balances[from];
        if (balance < amount) revert TrustInsufficientBalance(from, balance, amount);
        unchecked {
            _balances[from] = balance - amount;
        }
        _balances[to] += amount;
        emit Transfer(from, to, amount);
    }

    function _prepareRoute(
        bytes32 commandId,
        bytes4 selector,
        bytes32 calldataHash,
        TrustNativeTypes.RouteKind routeKind
    ) internal {
        _routeTicket = TrustNativeTypes.RouteTicket({
            commandId: commandId,
            calldataHash: calldataHash,
            dependencyRoot: _dependencyRoot,
            selector: selector,
            routeKind: routeKind,
            dependencyEpoch: _dependencyEpoch,
            live: true
        });
    }

    function _consumeRoute(bytes4 selector, bytes32 calldataHash)
        internal
        returns (TrustNativeTypes.RouteTicket memory ticket)
    {
        ticket = _routeTicket;
        if (
            msg.sender != address(this) || !ticket.live || ticket.selector != selector
                || ticket.calldataHash != calldataHash || ticket.dependencyRoot != _dependencyRoot
                || ticket.dependencyEpoch != _dependencyEpoch
        ) {
            revert TrustRouteMismatch(_routeId());
        }
        delete _routeTicket;
    }

    /// @dev Identifier of the sensitive call being rejected; computed only on failure and never stored.
    function _routeId() internal view returns (bytes32) {
        return ERC7943RouteTicket.key(address(this), msg.sig, keccak256(msg.data));
    }

    /// @dev hashes.actionId (clearId) and hashes.commandHash over the raw calldata words, which equal
    ///      the canonical encoding because every accepted request is canonical.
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

    /// @dev hashes.operationId (clearId) and hashes.holdingHash over the raw calldata words after the
    ///      domain, the holding operation tag, the endpoint, and the chain id. The tag keeps a holding
    ///      identifier apart from every command identifier.
    function _holdingHash(TrustKernelTypes.HoldingRequest calldata request, bool clearId)
        internal
        view
        returns (bytes32 result)
    {
        bytes32 domain = TrustKernelTypes.DOMAIN;
        bytes32 tag = TrustKernelTypes.HOLDING_OPERATION_TAG;
        assembly ("memory-safe") {
            let ptr := mload(0x40)
            mstore(ptr, domain)
            mstore(add(ptr, 0x20), tag)
            mstore(add(ptr, 0x40), address())
            mstore(add(ptr, 0x60), chainid())
            calldatacopy(add(ptr, 0x80), request, 0x1c0)
            if clearId { mstore(add(ptr, 0xa0), 0) }
            result := keccak256(ptr, 0x240)
        }
    }

    function _requestFromRecord(bytes32 actionId, TrustKernelTypes.ActionRecord storage record)
        internal
        view
        returns (TrustKernelTypes.ActionRequest memory request)
    {
        TrustNativeTypes.PendingCommitments storage pending = _pendingCommitments[actionId];
        request = TrustKernelTypes.ActionRequest({
            domain: TrustKernelTypes.DOMAIN,
            actionId: actionId,
            action: record.action,
            subject: record.subject,
            source: record.source,
            destination: record.destination,
            custodian: record.custodian,
            amount: record.amount,
            caseId: record.caseId,
            dependencyRoot: _dependencyRoot,
            dependencyEpoch: record.dependencyEpoch,
            provenanceCommitment: pending.provenanceCommitment,
            settlementCommitment: pending.settlementCommitment,
            proceedsCommitment: pending.proceedsCommitment,
            entitlementCommitment: pending.entitlementCommitment,
            authorityRef: record.authorityRef,
            authorityEpoch: record.authorityEpoch,
            nonce: 0,
            validAfter: 0,
            validBefore: type(uint48).max
        });
    }

    /// @dev Profile-defined observation preimage documented with the runtime identity: supply, the
    ///      subject's balance, aggregate frozen target and restriction count, the source's and destination's
    ///      balance and custody backing, and the affected case's custody, overlay head and case record.
    function _observation(address subject, address source, address destination, bytes32 caseId)
        internal
        view
        returns (bytes32)
    {
        return keccak256(
            abi.encode(
                _totalSupply,
                subject,
                _balances[subject],
                _frozen[subject],
                _restrictionCounts[subject],
                source,
                _balances[source],
                _custodyBacking[source],
                destination,
                _balances[destination],
                _custodyBacking[destination],
                _custody[caseId],
                _overlayHeads[caseId],
                _cases[caseId]
            )
        );
    }

    function _consumeMatchingCustody(TrustKernelTypes.ActionRequest memory request) internal returns (bool consumed) {
        TrustNativeTypes.CustodyRecord storage custody = _custody[request.caseId];
        if (!custody.active) return false;
        if (
            custody.custodian != request.source || custody.encumberedAmount != request.amount
                || custody.declaredPriorHolder != request.subject
                || _custodyBacking[custody.custodian] < custody.encumberedAmount
        ) {
            revert TrustInvalidCommand(request.actionId, REASON_CUSTODY);
        }
        _custodyBacking[custody.custodian] -= custody.encumberedAmount;
        custody.active = false;
        custody.encumberedAmount = 0;
        return true;
    }

    function _validateCurrentEffect(
        bytes32 reversalId,
        bytes32 actionId,
        TrustKernelTypes.ReversalKind reversal,
        TrustKernelTypes.ActionRecord storage original
    ) internal view {
        if (reversal == TrustKernelTypes.ReversalKind.RELEASE) {
            TrustNativeTypes.CustodyRecord storage custody = _custody[original.caseId];
            if (
                !custody.active || custody.actionId != actionId || custody.custodian != original.custodian
                    || custody.declaredPriorHolder != original.source || custody.encumberedAmount != original.amount
                    || _custodyBacking[custody.custodian] < custody.encumberedAmount
            ) {
                revert TrustInvalidCommand(reversalId, REASON_CUSTODY);
            }
            return;
        }
        if (_effects[actionId].generation == 0) revert TrustInvalidCommand(reversalId, REASON_CURRENT_EFFECT);
        TrustNativeTypes.EffectHead storage head = _overlayHeads[original.caseId];
        bool stateMatches = reversal == TrustKernelTypes.ReversalKind.UNFREEZE
            ? _frozen[original.subject] >= original.amount
            : _restrictionCounts[original.subject] != 0;
        if (head.actionId != actionId || !stateMatches) {
            revert TrustInvalidCommand(reversalId, REASON_CURRENT_EFFECT);
        }
    }

    function _pushEffect(bytes32 actionId, TrustNativeTypes.EffectHead storage head) internal {
        TrustNativeTypes.EffectRecord storage effect = _effects[actionId];
        effect.parentActionId = head.actionId;
        effect.generation = head.generation + 1;
        head.actionId = actionId;
        head.generation = effect.generation;
    }

    /// @dev Pops the case's live head back to the reversed action's parent and returns that parent.
    function _popEffect(TrustNativeTypes.EffectRecord storage originalEffect, TrustNativeTypes.EffectHead storage head)
        internal
        returns (bytes32 parent)
    {
        parent = originalEffect.parentActionId;
        head.actionId = parent;
        head.generation += 1;
    }

    function _requireUnbacked(address account, uint256 amount, bytes32 commandId) internal view {
        uint256 balance = _balances[account];
        uint256 backing = _custodyBacking[account];
        if (balance < backing || amount > balance - backing) {
            revert TrustInvalidCommand(commandId, REASON_CUSTODY);
        }
    }

    function _requireCalldataLength(uint256 expected) internal pure {
        assembly ("memory-safe") {
            if xor(calldatasize(), expected) { revert(0, 0) }
        }
    }

    function _consumeGovernance(bytes32 authorizationId, uint256 nonce) internal {
        bytes32 key = keccak256(abi.encode(TrustKernelTypes.DOMAIN, "GOVERNANCE", governor, nonce));
        if (authorizationId == bytes32(0) || _usedGovernanceIds[authorizationId] || _usedGovernanceIds[key]) {
            revert TrustReplay(authorizationId);
        }
        _usedGovernanceIds[authorizationId] = true;
        _usedGovernanceIds[key] = true;
    }

    /// @dev Registers `account` for `authorityRef` in `register` (the command authorities or the issuer
    ///      authorities) after consuming the governance authorization, and returns the advanced epoch.
    function _updateAuthority(
        mapping(bytes32 => TrustNativeTypes.Authority) storage register,
        bytes32 authorityRef,
        address account,
        bool active,
        bytes32 governanceAuthorizationId,
        uint256 governanceNonce
    ) internal returns (uint64 epoch) {
        _consumeGovernance(governanceAuthorizationId, governanceNonce);
        if (account == address(0)) revert TrustZeroAddress();
        TrustNativeTypes.Authority storage entry = register[authorityRef];
        epoch = entry.epoch + 1;
        entry.epoch = epoch;
        entry.account = account;
        entry.active = active;
    }

    function _bind(
        TrustKernelTypes.BindingKind kind,
        address dependency,
        bytes32 schema,
        uint64 epoch,
        bytes32 commandId
    ) internal {
        if (dependency == address(0)) revert TrustZeroAddress();
        // The code identifier is read first, as in every consultation, so the configuration call finds the
        // dependency's address warm (EIP-2929).
        bytes32 code = TrustDependencyBinding.codeId(dependency);
        (bool ok, bytes32 config) = TrustDependencyBinding.readConfiguration(dependency);
        if (!ok || code == bytes32(0)) {
            revert TrustOperationalFailure(
                commandId, REASON_DEPENDENCY_UNAVAILABLE_AT_BIND, bytes32(uint256(uint160(dependency)))
            );
        }
        // Only an IDENTITY dependency can judge holders, and it declares so itself; the declaration is read
        // once, here, and becomes part of the binding hash and so of the dependency root.
        bool judgesHolders =
            kind == TrustKernelTypes.BindingKind.IDENTITY && TrustDependencyBinding.readHolderJudgment(dependency);
        _bindings[kind] = TrustNativeTypes.Binding({
            dependency: dependency,
            judgesHolders: judgesHolders,
            codeId: code,
            configurationDigest: config,
            schema: schema,
            epoch: epoch,
            bindingHash: TrustDependencyBinding.compute(kind, dependency, code, config, schema, judgesHolders, epoch)
        });
    }

    function _computeDependencyRoot() internal view returns (bytes32) {
        return TrustNativeDecision.dependencyRoot(
            _bindings[TrustKernelTypes.BindingKind.POLICY].bindingHash,
            _bindings[TrustKernelTypes.BindingKind.IDENTITY].bindingHash,
            _bindings[TrustKernelTypes.BindingKind.SETTLEMENT].bindingHash,
            _bindings[TrustKernelTypes.BindingKind.ENTITLEMENT].bindingHash
        );
    }

    function _bubble(bytes memory result) internal pure {
        if (result.length == 0) revert TrustUnsupported(msg.sig);
        assembly ("memory-safe") {
            revert(add(result, 32), mload(result))
        }
    }
}
