// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {ITradeDocumentEncumbranceRegistry} from "./ITradeDocumentEncumbranceRegistry.sol";
import {ITradeDocumentEncumbranceTransfer} from "./ITradeDocumentEncumbranceTransfer.sol";

/// Minimal registry: open to every caller, no owner, not upgradeable.
/// Records are never deleted and never block one another. Not audited.
contract TradeDocumentEncumbranceRegistry is ITradeDocumentEncumbranceRegistry, ITradeDocumentEncumbranceTransfer {
    struct Record {
        address claimant;
        uint16 shareBps;
        ReleaseReason releaseReason;
        uint64 filedAt;
        uint64 activeThrough;
        uint64 releasedAt;
        bytes32 evidence;
        bytes32[] documentKeys;
    }

    error NoDocumentKeys();
    error ZeroDocumentKey();
    error DuplicateDocumentKey(bytes32 documentKey);
    error ShareAboveWhole(uint16 shareBps);
    error ActiveThroughInPast(uint64 activeThrough);
    error NotLater(uint64 activeThrough);
    error PublicKeyDoesNotFitScheme();
    error NotClaimant(uint256 recordId, address caller);
    error AlreadyReleased(uint256 recordId);
    error AlreadyClaimant(uint256 recordId);
    error NotOffered(uint256 recordId, address caller);
    error KeysChanged(uint256 recordId, uint256 keyCount);

    bytes32 private constant OPEN = keccak256("TDE1:OPEN");
    bytes32 private immutable _scheme;
    bytes private _publicKey;

    uint256 private _lastRecordId;
    mapping(uint256 recordId => Record) private _records;
    mapping(uint256 recordId => address) private _offeredTo;
    mapping(bytes32 documentKey => uint256[]) private _byKey;

    constructor(bytes32 scheme, bytes memory publicKey) {
        if (publicKey.length != (scheme == OPEN ? 0 : 33)) revert PublicKeyDoesNotFitScheme();
        _scheme = scheme;
        _publicKey = publicKey;
    }

    // --- Filing and release ---

    function fileEncumbrance(
        bytes32[] calldata documentKeys,
        uint16 shareBps,
        uint64 activeThrough,
        bytes32 evidence
    ) external returns (uint256 recordId) {
        if (shareBps > 10_000) revert ShareAboveWhole(shareBps);
        if (activeThrough < block.timestamp) revert ActiveThroughInPast(activeThrough);

        recordId = ++_lastRecordId;
        Record storage r = _records[recordId];
        r.claimant = msg.sender;
        r.shareBps = shareBps;
        r.filedAt = uint64(block.timestamp);
        r.activeThrough = activeThrough;
        r.evidence = evidence;
        _addKeys(recordId, r, documentKeys);
    }

    function addDocumentKeys(uint256 recordId, bytes32[] calldata documentKeys) external {
        _addKeys(recordId, _claimedByCaller(recordId), documentKeys);
    }

    function extendEncumbrance(uint256 recordId, uint64 activeThrough) external {
        Record storage r = _claimedByCaller(recordId);
        if (activeThrough < block.timestamp) revert ActiveThroughInPast(activeThrough);
        if (activeThrough <= r.activeThrough) revert NotLater(activeThrough);
        r.activeThrough = activeThrough;
        emit EncumbranceExtended(recordId, msg.sender, activeThrough);
    }

    function releaseEncumbrance(uint256 recordId, ReleaseReason reason) external {
        Record storage r = _claimedByCaller(recordId);
        r.releaseReason = reason;
        r.releasedAt = uint64(block.timestamp);
        delete _offeredTo[recordId];
        emit EncumbranceReleased(recordId, msg.sender, reason);
    }

    // --- Transfer ---

    function offerEncumbrance(uint256 recordId, address to) external {
        _claimedByCaller(recordId);
        if (to == msg.sender) revert AlreadyClaimant(recordId);
        _offeredTo[recordId] = to;
        emit EncumbranceTransferOffered(recordId, msg.sender, to);
    }

    function acceptEncumbrance(uint256 recordId, uint256 keyCount) external {
        if (_offeredTo[recordId] != msg.sender) revert NotOffered(recordId, msg.sender);
        Record storage r = _records[recordId];
        if (r.documentKeys.length != keyCount) revert KeysChanged(recordId, r.documentKeys.length);
        address from = r.claimant;
        r.claimant = msg.sender;
        delete _offeredTo[recordId];
        emit EncumbranceTransferred(recordId, from, msg.sender);
    }

    function offeredTo(uint256 recordId) external view returns (address) {
        return _offeredTo[recordId];
    }

    // --- Reading ---

    function keyScheme() external view returns (bytes32 scheme, bytes memory publicKey) {
        return (_scheme, _publicKey);
    }

    function encumbrance(uint256 recordId) external view returns (Encumbrance memory e) {
        Record storage r = _records[recordId];
        if (r.claimant == address(0)) return e;
        if (r.releasedAt != 0) e.status = Status.Released;
        else if (block.timestamp > r.activeThrough) e.status = Status.PastEndDate;
        else e.status = Status.Active;
        e.releaseReason = r.releaseReason;
        e.shareBps = r.shareBps;
        e.claimant = r.claimant;
        e.filedAt = r.filedAt;
        e.activeThrough = r.activeThrough;
        e.releasedAt = r.releasedAt;
        e.evidence = r.evidence;
    }

    function documentKeysOf(uint256 recordId) external view returns (bytes32[] memory) {
        return _records[recordId].documentKeys;
    }

    function encumbranceCount(bytes32 documentKey) external view returns (uint256) {
        return _byKey[documentKey].length;
    }

    function encumbranceAt(bytes32 documentKey, uint256 index) external view returns (uint256) {
        return _byKey[documentKey][index];
    }

    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == 0x01ffc9a7 // ERC-165
            || interfaceId == type(ITradeDocumentEncumbranceRegistry).interfaceId
            || interfaceId == type(ITradeDocumentEncumbranceTransfer).interfaceId;
    }

    function _addKeys(uint256 recordId, Record storage r, bytes32[] calldata documentKeys) private {
        if (documentKeys.length == 0) revert NoDocumentKeys();
        for (uint256 i = 0; i < documentKeys.length; ++i) {
            bytes32 key = documentKeys[i];
            if (key == bytes32(0)) revert ZeroDocumentKey();
            for (uint256 j = 0; j < r.documentKeys.length; ++j) {
                if (r.documentKeys[j] == key) revert DuplicateDocumentKey(key);
            }
            r.documentKeys.push(key);
            _byKey[key].push(recordId);
            emit EncumbranceFiled(recordId, key, msg.sender, r.shareBps, r.activeThrough, r.evidence);
        }
    }

    function _claimedByCaller(uint256 recordId) private view returns (Record storage r) {
        r = _records[recordId];
        if (r.claimant != msg.sender) revert NotClaimant(recordId, msg.sender);
        if (r.releasedAt != 0) revert AlreadyReleased(recordId);
    }
}
