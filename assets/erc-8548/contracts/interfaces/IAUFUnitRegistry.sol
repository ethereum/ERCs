// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

/// @notice Reference to a specific version of a Unit kept in the same Unit Registry (ERC-8454).
struct UnitRef {
    uint256 unitId;
    uint32 version;
}

/// @notice Acknowledgment kinds of ERC-8454 (Section 5 there).
enum AckKind {
    None,
    Participation,
    ResourceUse,
    FundOperation,
    DescriptionEndorsement
}

/// @title ERC-8454 Unit Registry interface, as published with that proposal
/// @notice Vendored verbatim so that the Agent Trial Balance registry binds to the Unit Registry
///         without any other dependency. ERC-165 identifier: 0x7128ef29.
interface IAUFUnitRegistry {
    event UnitRegistered(uint256 indexed unitId, address indexed controller, bytes32 boundaryHash, string descriptorURI);
    event VersionPublished(
        uint256 indexed unitId, uint32 indexed version, bytes32 boundaryHash, string descriptorURI, uint256 containsCount
    );
    event ControllerChanged(uint256 indexed unitId, address indexed previousController, address indexed newController);
    event Acknowledged(
        uint256 indexed unitId, uint32 indexed version, bytes32 indexed elementId, AckKind kind, address account
    );
    event AcknowledgmentWithdrawn(
        uint256 indexed unitId, uint32 indexed version, bytes32 indexed elementId, AckKind kind, address account
    );

    function registerUnit(address controller, bytes32 boundaryHash, string calldata descriptorURI, UnitRef[] calldata contains)
        external
        returns (uint256 unitId);
    function publishVersion(uint256 unitId, bytes32 boundaryHash, string calldata descriptorURI, UnitRef[] calldata contains)
        external
        returns (uint32 version);
    function setController(uint256 unitId, address newController) external;
    function acknowledge(uint256 unitId, uint32 version, bytes32 elementId, AckKind kind) external;
    function withdrawAcknowledgment(uint256 unitId, uint32 version, bytes32 elementId, AckKind kind) external;

    function unitCount() external view returns (uint256);
    function controllerOf(uint256 unitId) external view returns (address);
    function isFrozen(uint256 unitId) external view returns (bool);
    function latestVersion(uint256 unitId) external view returns (uint32);
    function versionOf(uint256 unitId, uint32 version)
        external
        view
        returns (bytes32 boundaryHash, string memory descriptorURI, uint64 publishedAt, uint256 containsCount);
    function containedAt(uint256 unitId, uint32 version, uint256 index) external view returns (UnitRef memory);
    function acknowledgedAt(uint256 unitId, uint32 version, bytes32 elementId, AckKind kind, address account)
        external
        view
        returns (uint64);
}
