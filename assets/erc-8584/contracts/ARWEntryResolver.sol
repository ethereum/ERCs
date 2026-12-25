// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {IARWEntryResolver, IERC165} from "./IARWEntryResolver.sol";
import {IARWEntryManager} from "./IARWEntryManager.sol";

/// @title Reference entry resolver for Agent Random Walk
/// @notice Holds any number of environments. Each has a stable identifier and
///         a controller whose right to change the entry can be handed over.
///         Nothing here concerns walkers: an agent needs no account, no
///         registration and no transaction to walk.
contract ARWEntryResolver is IARWEntryResolver, IARWEntryManager {
    uint8 public constant STATUS_UNSET = 0;
    uint8 public constant STATUS_ACTIVE = 1;
    uint8 public constant STATUS_SUSPENDED = 2;
    uint8 public constant STATUS_RETIRED = 3;

    struct Entry {
        address controller;
        uint64 version;
        uint8 status;
        bytes32 descriptorDigest;
        string descriptorURI;
    }

    mapping(bytes32 environmentId => Entry) private _entries;

    error ARWNotController(bytes32 environmentId, address caller);
    error ARWAlreadyUsed(bytes32 environmentId);
    error ARWWrongStatus(bytes32 environmentId, uint8 status);
    error ARWEmptyDescriptor();
    error ARWInvalidController();

    // ---------------------------------------------------------------- read

    /// @inheritdoc IARWEntryResolver
    function resolve(bytes32 environmentId)
        external
        view
        returns (uint8 status, uint64 version, bytes32 descriptorDigest, string memory descriptorURI)
    {
        Entry storage e = _entries[environmentId];
        return (e.status, e.version, e.descriptorDigest, e.descriptorURI);
    }

    /// @inheritdoc IARWEntryResolver
    function controllerOf(bytes32 environmentId) external view returns (address controller) {
        return _entries[environmentId].controller;
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == type(IERC165).interfaceId
            || interfaceId == type(IARWEntryResolver).interfaceId
            || interfaceId == type(IARWEntryManager).interfaceId;
    }

    // -------------------------------------------------------------- manage

    /// @inheritdoc IARWEntryManager
    function create(bytes32 environmentId, bytes32 descriptorDigest, string calldata descriptorURI) external {
        Entry storage e = _entries[environmentId];
        if (e.version != 0) revert ARWAlreadyUsed(environmentId);
        _requireDescriptor(descriptorDigest, descriptorURI);
        e.controller = msg.sender;
        e.status = STATUS_ACTIVE;
        e.descriptorDigest = descriptorDigest;
        e.descriptorURI = descriptorURI;
        _advance(environmentId, e);
    }

    /// @inheritdoc IARWEntryManager
    function update(bytes32 environmentId, bytes32 descriptorDigest, string calldata descriptorURI) external {
        Entry storage e = _controlled(environmentId);
        if (e.status != STATUS_ACTIVE && e.status != STATUS_SUSPENDED) revert ARWWrongStatus(environmentId, e.status);
        _requireDescriptor(descriptorDigest, descriptorURI);
        e.status = STATUS_ACTIVE;
        e.descriptorDigest = descriptorDigest;
        e.descriptorURI = descriptorURI;
        _advance(environmentId, e);
    }

    /// @inheritdoc IARWEntryManager
    function suspend(bytes32 environmentId) external {
        Entry storage e = _controlled(environmentId);
        if (e.status != STATUS_ACTIVE) revert ARWWrongStatus(environmentId, e.status);
        e.status = STATUS_SUSPENDED;
        _advance(environmentId, e);
    }

    /// @inheritdoc IARWEntryManager
    function resume(bytes32 environmentId) external {
        Entry storage e = _controlled(environmentId);
        if (e.status != STATUS_SUSPENDED) revert ARWWrongStatus(environmentId, e.status);
        e.status = STATUS_ACTIVE;
        _advance(environmentId, e);
    }

    /// @inheritdoc IARWEntryManager
    function retire(bytes32 environmentId) external {
        Entry storage e = _controlled(environmentId);
        if (e.status != STATUS_ACTIVE && e.status != STATUS_SUSPENDED) revert ARWWrongStatus(environmentId, e.status);
        e.status = STATUS_RETIRED;
        e.controller = address(0);
        e.descriptorDigest = bytes32(0);
        e.descriptorURI = "";
        _advance(environmentId, e);
    }

    /// @inheritdoc IARWEntryManager
    function transferControl(bytes32 environmentId, address newController) external {
        Entry storage e = _controlled(environmentId);
        if (e.status != STATUS_ACTIVE && e.status != STATUS_SUSPENDED) revert ARWWrongStatus(environmentId, e.status);
        if (newController == address(0) || newController == e.controller) revert ARWInvalidController();
        e.controller = newController;
        // The descriptor published by the previous controller is not offered
        // until the new controller takes it over (resume) or replaces it
        // (update).
        e.status = STATUS_SUSPENDED;
        _advance(environmentId, e);
    }

    // ------------------------------------------------------------ internal

    function _controlled(bytes32 environmentId) private view returns (Entry storage e) {
        e = _entries[environmentId];
        if (e.controller != msg.sender || msg.sender == address(0)) revert ARWNotController(environmentId, msg.sender);
    }

    function _requireDescriptor(bytes32 descriptorDigest, string calldata descriptorURI) private pure {
        if (descriptorDigest == bytes32(0) || bytes(descriptorURI).length == 0) revert ARWEmptyDescriptor();
    }

    function _advance(bytes32 environmentId, Entry storage e) private {
        e.version += 1;
        emit EntryChanged(environmentId, e.version, e.status, e.descriptorDigest, e.descriptorURI, e.controller);
    }
}
