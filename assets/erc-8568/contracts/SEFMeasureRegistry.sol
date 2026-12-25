// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.28;

import {SEFTypes as T} from "./SEFTypes.sol";
import {ISEFMeasureRegistry} from "./interfaces/ISEFMeasureRegistry.sol";
import "./SEFErrors.sol";

/// @title  SEFMeasureRegistry — reference implementation (v0.1.0)
contract SEFMeasureRegistry is ISEFMeasureRegistry {
    mapping(bytes32 => T.Measure) private _measures;
    mapping(bytes32 => T.MetricSpec[]) private _metrics;

    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == type(ISEFMeasureRegistry).interfaceId || interfaceId == 0x01ffc9a7;
    }

    /// @inheritdoc ISEFMeasureRegistry
    function measureIdOf(T.MeasureInput calldata input) public pure returns (bytes32) {
        uint256 n = input.metrics.length;
        bytes32[] memory ids = new bytes32[](n);
        bytes32[] memory algos = new bytes32[](n);
        uint8[] memory units = new uint8[](n);
        for (uint256 i; i < n; ++i) {
            ids[i] = input.metrics[i].metricId;
            algos[i] = input.metrics[i].algorithmId;
            units[i] = uint8(input.metrics[i].unit);
        }
        return keccak256(abi.encode(T.TYPE_MEASURE, input.descriptorHash, ids, algos, units));
    }

    /// @inheritdoc ISEFMeasureRegistry
    function registerMeasure(T.MeasureInput calldata input) external returns (bytes32 measureId) {
        uint256 n = input.metrics.length;
        if (n == 0 || n > T.MAX_METRICS) revert SEF_BadInput(SEFInputCodes.METRIC_COUNT);
        if (bytes(input.descriptorURI).length > T.MAX_URI) revert SEF_UriTooLong(bytes(input.descriptorURI).length);
        for (uint256 i; i < n; ++i) {
            bytes32 id = input.metrics[i].metricId;
            if (id == bytes32(0)) revert SEF_BadInput(SEFInputCodes.METRIC_ID);
            if (input.metrics[i].algorithmId == bytes32(0)) revert SEF_BadInput(SEFInputCodes.ALGORITHM_ID);
            for (uint256 j; j < i; ++j) {
                if (input.metrics[j].metricId == id) revert SEF_BadInput(SEFInputCodes.METRIC_ID);
            }
        }
        measureId = measureIdOf(input);
        if (_measures[measureId].metricCount != 0) return measureId; // identical content: no new record, no ownership
        T.Measure storage m = _measures[measureId];
        m.descriptorHash = input.descriptorHash;
        m.descriptorURI = input.descriptorURI;
        m.registeredBy = msg.sender;
        m.registeredAt = uint48(block.timestamp);
        m.metricCount = uint32(n);
        T.MetricSpec[] storage specs = _metrics[measureId];
        for (uint256 i; i < n; ++i) specs.push(input.metrics[i]);
        emit MeasureRegistered(measureId, input.descriptorHash, uint32(n), msg.sender);
    }

    function measureExists(bytes32 measureId) public view returns (bool) {
        return _measures[measureId].metricCount != 0;
    }

    function getMeasure(bytes32 measureId) external view returns (T.Measure memory) {
        if (!measureExists(measureId)) revert SEF_UnknownMeasure(measureId);
        return _measures[measureId];
    }

    function metricAt(bytes32 measureId, uint32 index) external view returns (T.MetricSpec memory) {
        if (!measureExists(measureId)) revert SEF_UnknownMeasure(measureId);
        return _metrics[measureId][index];
    }

    function metricCountOf(bytes32 measureId) external view returns (uint32) {
        return _measures[measureId].metricCount;
    }

    /// @dev Unit of metric `index`, for callers that validate values against the measure.
    function unitOf(bytes32 measureId, uint256 index) external view returns (T.UnitKind) {
        return _metrics[measureId][index].unit;
    }
}
