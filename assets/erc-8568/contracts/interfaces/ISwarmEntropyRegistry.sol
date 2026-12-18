// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.28;

import {SEFTypes as T} from "../SEFTypes.sol";

/// @title  ISwarmEntropyRegistry — series, observations, comparisons and their attachments
/// @notice The registry holds provenance, structure, commitments and the relations between records.
///         It never computes an entropy, never verifies an evidence reference and never decides a
///         dispute: a client recomputes from the committed integer tables, a recomputation record says
///         what it found, an annotation says what someone objects to, and a comparison says what its
///         issuer concluded under which rules. What the registry does enforce is structural: who may
///         write to a series, that every observation is bound to one measure, one scope rule, one window
///         and one evidence set, that a difference is only recorded where the verdict admits one, that a
///         DIRECT verdict needs the same scope rule on both sides, and that a withdrawn or superseded
///         observation makes every comparison over it STALE.
interface ISwarmEntropyRegistry {
    function supportsInterface(bytes4 interfaceId) external view returns (bool);

    event SeriesOpened(bytes32 indexed seriesId, address indexed controller, bytes32 indexed measureId,
                       T.Subject subject, bytes32 scopeRuleHash, bytes32 planHash, bytes32 parentSeriesId,
                       bytes32 comparabilityClass);
    event SeriesSealed(bytes32 indexed seriesId, address by);
    event ObservationRecorded(bytes32 indexed observationId, bytes32 indexed seriesId, address indexed issuer,
                              T.IssuerRole role, uint48 windowStart, uint48 windowEnd, bool retrospective, bytes32 revises);
    event ObservationSuperseded(bytes32 indexed previous, bytes32 indexed replacement);
    event ObservationWithdrawn(bytes32 indexed observationId, address by);
    event ComparisonRecorded(bytes32 indexed comparisonId, bytes32 indexed left, bytes32 indexed right,
                             address issuer, bytes32 questionHash, bytes32 policyHash);
    event RecomputationAttested(bytes32 indexed recomputationId, bytes32 indexed observationId, address indexed attester,
                                T.RecomputationLevel level, T.RecomputationOutcome outcome);
    event EvidenceAssociated(bytes32 indexed associationId, bytes32 indexed observationId, bytes32 indexed kind,
                             address registry, bytes32 subject, bytes32 ref);
    event Annotated(bytes32 indexed annotationId, bytes32 indexed target, address indexed issuer, bytes32 kind);

    // ---- series ----
    function openSeries(T.SeriesInput calldata input) external returns (bytes32 seriesId);
    function sealSeries(bytes32 seriesId) external;

    // ---- observations ----
    function record(T.ObservationInput calldata input) external returns (bytes32 observationId);
    function withdraw(bytes32 observationId) external;
    function associate(bytes32 observationId, T.EvidenceRef[] calldata refs) external returns (bytes32[] memory associationIds);

    // ---- third-party records ----
    function attestRecomputation(T.RecomputationInput calldata input) external returns (bytes32 recomputationId);
    function annotate(bytes32 target, bytes32 kind, bytes32 contentHash, string calldata uri) external returns (bytes32 annotationId);

    // ---- comparisons ----
    function recordComparison(T.ComparisonInput calldata input) external returns (bytes32 comparisonId);

    // ---- reads ----
    function measureRegistry() external view returns (address);
    function getSeries(bytes32 seriesId) external view returns (T.Series memory);
    function seriesObservationAt(bytes32 seriesId, uint64 index) external view returns (bytes32);
    function getObservation(bytes32 observationId) external view returns (T.Observation memory);
    function observationValues(bytes32 observationId) external view returns (T.MetricValue[] memory);
    function isCurrent(bytes32 observationId) external view returns (bool);
    function getComparison(bytes32 comparisonId) external view returns (T.Comparison memory);
    function comparisonMetrics(bytes32 comparisonId) external view returns (T.MetricComparison[] memory);
    function comparisonState(bytes32 comparisonId) external view returns (T.ComparisonState);
    function getRecomputation(bytes32 recomputationId) external view returns (T.Recomputation memory);
    function recomputationValues(bytes32 recomputationId) external view returns (T.MetricValue[] memory);
    function getAssociation(bytes32 associationId) external view returns (T.Association memory);
    function getAnnotation(bytes32 annotationId) external view returns (T.Annotation memory);
}
