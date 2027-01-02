// SPDX-License-Identifier: BSD-3-Clause
pragma solidity 0.8.36;

import {IERCTrustKernel, TrustKernelTypes} from "../generated/IERCTrustKernel.sol";
import {TrustNativeDecision} from "../TrustNativeDecision.sol";
import {TrustZeroAddress} from "../TrustErrors.sol";
import {TrexV5ProfileTypes} from "./TrexV5ProfileTypes.sol";
import {ITrexV5Token, ITrexV5IdentityRegistry, ITrexV5Compliance} from "./ITrexV5.sol";
import {TrexV5ProfileChecks} from "./TrexV5ProfileChecks.sol";

interface ITrexV5HoldingEndpoint {
    function dependencyState() external view returns (bytes32, uint64);
    function holdingTopology(bytes32 id) external view returns (address registry, address policy, bytes32 manifest);
    function holdingWalletState(address account, uint256 balance)
        external
        view
        returns (bool restricted, bool regulated, bool custodian, uint256 capacity);
}

/// @dev The adapter's issuer register and holding receipts. Only the immutable
///      adapter can use this contract to authorize or finalize an operation.
///      The contract has no token permissions and cannot apply any token effect.
contract TrexV5HoldingEngine {
    ITrexV5HoldingEndpoint private immutable _adapter;
    address private immutable _token;
    TrexV5ProfileChecks private immutable _checks;

    mapping(bytes32 => TrexV5ProfileTypes.Authority) private _authorities;
    mapping(bytes32 => bool) private _usedNonces;
    mapping(bytes32 => bytes32) private _receipts;

    modifier onlyAdapter() {
        if (msg.sender != address(_adapter)) revert IERCTrustKernel.TrustUnauthorized(msg.sender, bytes32(0));
        _;
    }

    constructor(address token_, TrexV5ProfileChecks checks) {
        _adapter = ITrexV5HoldingEndpoint(msg.sender);
        _token = token_;
        _checks = checks;
    }

    function configureIssuer(bytes32 ref, address account, bool active) external onlyAdapter returns (uint64 epoch) {
        if (ref == bytes32(0) || (active && account == address(0))) revert TrustZeroAddress();
        epoch = _authorities[ref].epoch + 1;
        _authorities[ref] = TrexV5ProfileTypes.Authority(account, epoch, active);
    }

    function receiptHash(bytes32 id) external view returns (bytes32) {
        return _receipts[id];
    }

    function deriveId(TrustKernelTypes.HoldingRequest calldata request) external view returns (bytes32) {
        return _hash(request, true);
    }

    function authorize(TrustKernelTypes.HoldingRequest calldata request, address caller)
        external
        view
        onlyAdapter
        returns (uint256 moved, bytes32 evidence, address holder, bytes32 nonce)
    {
        bytes32 id = request.operationId;
        if (request.domain != TrustKernelTypes.DOMAIN) revert IERCTrustKernel.TrustInvalidCommand(id, 1);
        if (id == bytes32(0) || id != _hash(request, true)) revert IERCTrustKernel.TrustInvalidCommand(id, 2);
        if (_receipts[id] != bytes32(0)) revert IERCTrustKernel.TrustReplay(id);
        if (block.timestamp < request.validAfter || request.validBefore == 0 || block.timestamp > request.validBefore) {
            revert IERCTrustKernel.TrustInvalidCommand(id, 3);
        }

        TrexV5ProfileTypes.Authority storage authority = _authorities[request.authorityRef];
        if (request.authorityEpoch != authority.epoch) revert IERCTrustKernel.TrustInvalidCommand(id, 4);
        if (!authority.active || authority.account != caller) {
            revert IERCTrustKernel.TrustUnauthorized(caller, request.authorityRef);
        }
        (bytes32 root, uint64 epoch) = _adapter.dependencyState();
        if (request.dependencyRoot != root || request.dependencyEpoch != epoch) {
            revert IERCTrustKernel.TrustInvalidCommand(id, 5);
        }
        nonce = TrustNativeDecision.holdingNonceKey(request.authorityRef, request.authorityEpoch, request.nonce);
        if (_usedNonces[nonce]) revert IERCTrustKernel.TrustReplay(nonce);

        _validateFields(request);
        (address registry, address policy, bytes32 manifest) = _adapter.holdingTopology(id);
        (uint8 consulted, address identity) = _assess(request, registry, policy);
        moved = _validateAmount(request);
        holder = identity;
        if (consulted != 0) {
            evidence = keccak256(abi.encode(manifest, root, _hash(request, false), consulted, identity));
        }
    }

    function consumeNonce(bytes32 nonce) external onlyAdapter {
        _usedNonces[nonce] = true;
    }

    function _validateFields(TrustKernelTypes.HoldingRequest calldata request) private view {
        bytes32 id = request.operationId;
        address account = request.account;
        address counterparty = request.counterparty;
        bool rekey = request.operation == TrustKernelTypes.HoldingKind.REKEY;
        if (
            request.referenceCommitment == bytes32(0) || account == address(0) || request.amount == 0
                || (rekey
                        ? counterparty == address(0) || counterparty == account || account == address(_adapter)
                        || counterparty == address(_adapter)
                        : counterparty != address(0))
        ) revert IERCTrustKernel.TrustInvalidCommand(id, 6);

        (bool restricted, bool regulated, bool custodian,) = _adapter.holdingWalletState(account, 0);
        if (rekey) {
            (, bool newRegulated, bool newCustodian,) = _adapter.holdingWalletState(counterparty, 0);
            if (custodian || newCustodian) revert IERCTrustKernel.TrustInvalidCommand(id, 6);
            if (regulated || newRegulated) revert IERCTrustKernel.TrustInvalidCommand(id, 14);
        } else if (restricted) {
            revert IERCTrustKernel.TrustInvalidCommand(id, 14);
        }
    }

    function _validateAmount(TrustKernelTypes.HoldingRequest calldata request) private view returns (uint256) {
        bytes32 id = request.operationId;
        uint256 amount = request.amount;
        if (request.operation == TrustKernelTypes.HoldingKind.ISSUE) {
            uint256 supply =
                _checks.readWord(id, _token, abi.encodeCall(ITrexV5Token.totalSupply, ()), type(uint256).max, 400);
            if (amount > type(uint256).max - supply) revert IERCTrustKernel.TrustInvalidCommand(id, 15);
            return amount;
        }
        uint256 balance = _checks.readWord(
            id, _token, abi.encodeCall(ITrexV5Token.balanceOf, (request.account)), type(uint256).max, 400
        );
        if (request.operation == TrustKernelTypes.HoldingKind.REKEY) {
            if (balance < amount) revert IERCTrustKernel.TrustInvalidCommand(id, 15);
            return balance;
        }
        (,,, uint256 capacity) = _adapter.holdingWalletState(request.account, balance);
        if (amount > capacity) revert IERCTrustKernel.TrustInvalidCommand(id, 15);
        return amount;
    }

    function _assess(TrustKernelTypes.HoldingRequest calldata request, address registry, address policy)
        private
        view
        returns (uint8 consulted, address holder)
    {
        bytes32 id = request.operationId;
        if (request.operation == TrustKernelTypes.HoldingKind.REDEEM) return (0, address(0));
        if (request.operation == TrustKernelTypes.HoldingKind.ISSUE) {
            _requireVerified(id, registry, request.account);
            uint256 approved = _checks.readWord(
                id,
                policy,
                abi.encodeCall(ITrexV5Compliance.canTransfer, (address(0), request.account, request.amount)),
                1,
                403
            );
            if (approved == 0) revert IERCTrustKernel.TrustRejected(id, 100);
            return (3, address(0));
        }
        _requireVerified(id, registry, request.counterparty);
        address identity = _identityOf(id, registry, request.account);
        if (identity == address(0) || _identityOf(id, registry, request.counterparty) != identity) {
            revert IERCTrustKernel.TrustRejected(id, 101);
        }
        if (_checks.readWord(id, _token, abi.encodeCall(ITrexV5Token.paused, ()), 1, 400) != 0) {
            revert IERCTrustKernel.TrustOperationalFailure(id, 404, bytes32(uint256(uint160(_token))));
        }
        return (2, identity);
    }

    function _requireVerified(bytes32 id, address registry, address account) private view {
        if (_checks.readWord(id, registry, abi.encodeCall(ITrexV5IdentityRegistry.isVerified, (account)), 1, 402) != 0)
        {
            return;
        }
        if (account == address(_adapter)) {
            revert IERCTrustKernel.TrustOperationalFailure(id, 405, bytes32(uint256(uint160(registry))));
        }
        revert IERCTrustKernel.TrustRejected(id, 101);
    }

    function _identityOf(bytes32 id, address registry, address account) private view returns (address) {
        uint256 word = _checks.readWord(
            id, registry, abi.encodeCall(ITrexV5IdentityRegistry.identity, (account)), type(uint160).max, 402
        );
        return address(uint160(word));
    }

    function finalize(TrustKernelTypes.HoldingReceipt memory record)
        external
        onlyAdapter
        returns (bytes32 stateCommitment, bytes32 result)
    {
        bytes32 domain = TrustKernelTypes.DOMAIN;
        bytes32 tag = TrustKernelTypes.HOLDING_RECEIPT_TAG;
        assembly ("memory-safe") {
            let ptr := mload(0x40)
            mstore(ptr, domain)
            mcopy(add(ptr, 0x20), add(record, 0x140), 0xc0)
            stateCommitment := keccak256(ptr, 0xe0)
            mstore(add(record, 0x120), stateCommitment)
            mstore(add(ptr, 0x20), tag)
            mcopy(add(ptr, 0x40), record, 0x140)
            result := keccak256(ptr, 0x180)
        }
        _receipts[record.operationId] = result;
    }

    function _hash(TrustKernelTypes.HoldingRequest calldata request, bool clearId)
        private
        view
        returns (bytes32 result)
    {
        bytes32 domain = TrustKernelTypes.DOMAIN;
        bytes32 tag = TrustKernelTypes.HOLDING_OPERATION_TAG;
        address endpoint = address(_adapter);
        assembly ("memory-safe") {
            let ptr := mload(0x40)
            mstore(ptr, domain)
            mstore(add(ptr, 0x20), tag)
            mstore(add(ptr, 0x40), endpoint)
            mstore(add(ptr, 0x60), chainid())
            calldatacopy(add(ptr, 0x80), request, 0x1c0)
            if clearId { mstore(add(ptr, 0xa0), 0) }
            result := keccak256(ptr, 0x240)
        }
    }
}
