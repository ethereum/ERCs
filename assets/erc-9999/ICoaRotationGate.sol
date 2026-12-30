// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.28;

interface ICoaRotationGate {
    error AuthorityConcentrationDetected(uint8 reasonCode, uint16 witnessMask);
    error IncumbentMismatch();
    error Unauthorized();
    error Expired();
    error InvalidEncoding();

    event Migrated(
        uint64 indexed epoch,
        bytes32 indexed oldPolicyHash,
        bytes32 indexed newPolicyHash,
        bytes32 controlDomainsRoot,
        bytes32 executionConfigRoot
    );

    function verifier() external view returns (address);
    function account() external view returns (address);
    function activePolicyHash() external view returns (bytes32);
    function controlDomainsRoot() external view returns (bytes32);
    function domainUniverseRoot() external view returns (bytes32);
    function domainCount() external view returns (uint8);
    function minBlocking() external view returns (uint8);
    function epoch() external view returns (uint64);
    function conservationMode() external view returns (uint8);

    function migrationDigest(bytes32 proposedHash, uint64 validUntil) external view returns (bytes32);
    function migrate(bytes calldata oldPolicy, bytes calldata newPolicy, bytes calldata authWitness) external;
}
