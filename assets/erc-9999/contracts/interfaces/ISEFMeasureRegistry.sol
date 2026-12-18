// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.28;

import {SEFTypes as T} from "../SEFTypes.sol";

/// @title  ISEFMeasureRegistry — content-addressed, immutable measurement rules
/// @notice A measure fixes what is measured and how: the ordered metric list with its algorithms
///         and units on-chain, and the full descriptor (axes, classification, sampling units, strata
///         and weights, exclusions, missing-data handling, de-duplication, evidence requirements,
///         precision) off-chain, committed by `descriptorHash`. `measureId` depends only on that
///         content — never on the registrant, the URI or the chain — so the same measure has the same
///         identifier wherever it is registered, and registering it again confers nothing.
interface ISEFMeasureRegistry {
    function supportsInterface(bytes4 interfaceId) external view returns (bool);

    event MeasureRegistered(bytes32 indexed measureId, bytes32 indexed descriptorHash, uint32 metricCount, address by);

    /// @notice Registers a measure, or returns the identifier of an identical one already registered.
    function registerMeasure(T.MeasureInput calldata input) external returns (bytes32 measureId);

    /// @notice Pure derivation of the identifier (ERC Section 5.1).
    function measureIdOf(T.MeasureInput calldata input) external pure returns (bytes32);

    function measureExists(bytes32 measureId) external view returns (bool);
    function getMeasure(bytes32 measureId) external view returns (T.Measure memory);
    function metricAt(bytes32 measureId, uint32 index) external view returns (T.MetricSpec memory);
    function metricCountOf(bytes32 measureId) external view returns (uint32);
}
