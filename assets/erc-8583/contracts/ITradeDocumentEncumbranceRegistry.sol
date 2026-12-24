// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

interface ITradeDocumentEncumbranceRegistry {
    enum Status { None, Active, PastEndDate, Released }

    enum ReleaseReason { Unspecified, Settled, NotFunded, FiledInError, Replaced }

    struct Encumbrance {
        Status status;
        ReleaseReason releaseReason; // meaningful only when status is Released
        uint16 shareBps;             // 1 to 10000; 0 means not disclosed
        address claimant;            // the only account that can change the record
        uint64 filedAt;
        uint64 activeThrough;
        uint64 releasedAt;           // 0 until released
        bytes32 evidence;
    }

    /// Emitted once for every document key, when it is filed or added.
    event EncumbranceFiled(
        uint256 indexed recordId,
        bytes32 indexed documentKey,
        address indexed claimant,
        uint16 shareBps,
        uint64 activeThrough,
        bytes32 evidence
    );

    event EncumbranceExtended(uint256 indexed recordId, address indexed claimant, uint64 activeThrough);

    event EncumbranceReleased(uint256 indexed recordId, address indexed claimant, ReleaseReason reason);

    /// How the document keys of this registry are derived.
    function keyScheme() external view returns (bytes32 scheme, bytes memory publicKey);

    /// Record a claim of the caller on the documents behind `documentKeys`.
    function fileEncumbrance(
        bytes32[] calldata documentKeys,
        uint16 shareBps,
        uint64 activeThrough,
        bytes32 evidence
    ) external returns (uint256 recordId);

    /// Add documents issued later in the same deal to a record of the caller.
    function addDocumentKeys(uint256 recordId, bytes32[] calldata documentKeys) external;

    /// Move the end date of a record of the caller to a later time.
    function extendEncumbrance(uint256 recordId, uint64 activeThrough) external;

    /// Release a record of the caller. The record stays readable.
    function releaseEncumbrance(uint256 recordId, ReleaseReason reason) external;

    function encumbrance(uint256 recordId) external view returns (Encumbrance memory);

    function documentKeysOf(uint256 recordId) external view returns (bytes32[] memory);

    /// Records, in any status, that name `documentKey`.
    function encumbranceCount(bytes32 documentKey) external view returns (uint256);

    function encumbranceAt(bytes32 documentKey, uint256 index) external view returns (uint256 recordId);
}
