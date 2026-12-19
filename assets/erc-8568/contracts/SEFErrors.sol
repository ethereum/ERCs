// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.28;

/// @notice Errors of the Swarm Entropy Framework registries. Each names the fact that was checked.
error SEF_UnknownMeasure(bytes32 measureId);
error SEF_UnknownSeries(bytes32 seriesId);
error SEF_UnknownObservation(bytes32 observationId);
error SEF_UnknownComparison(bytes32 comparisonId);
error SEF_UnknownTarget(bytes32 target);
error SEF_AlreadyExists(bytes32 id);
error SEF_NotController(bytes32 seriesId, address caller);
error SEF_BadInput(uint8 code);
error SEF_TooMany(uint256 given, uint256 max);
error SEF_BadWindow(uint48 start, uint48 end);
error SEF_BadMetrics(uint256 given, uint256 expected);
error SEF_BadValue(uint256 index);
error SEF_SeriesSealed(bytes32 seriesId);
error SEF_BadRevision(bytes32 revises);
error SEF_BadParent(bytes32 parentSeriesId);
error SEF_BadSubject();
error SEF_SubjectUnverifiable(address registry, bytes32 id);
error SEF_IdentityUnverifiable(address registry, bytes32 id);
error SEF_RoleNotHeld(uint8 role, address caller);
error SEF_InputNotCurrent(bytes32 observationId);
error SEF_SameInput(bytes32 observationId);
error SEF_MeasureMismatch(bytes32 left, bytes32 right);
error SEF_DeltaNotAllowed(uint256 index);
error SEF_DirectNeedsSameScopeRule(uint256 index);
error SEF_AdjustmentMissing(uint256 index);
error SEF_ReasonRequired(uint256 index);
error SEF_ReasonClassMismatch(uint256 index, uint16 reasonCode);
error SEF_DirectNeedsValidReadings(uint256 index);
error SEF_DirectDeltaMismatch(uint256 index, int256 storedDifference, int256 delta);
error SEF_NotRecorded(bytes32 observationId);
error SEF_UriTooLong(uint256 length);

/// @dev `SEF_BadInput` codes.
library SEFInputCodes {
    uint8 internal constant METRIC_COUNT        = 1;  // zero or more than MAX_METRICS metrics
    uint8 internal constant METRIC_ID           = 2;  // zero or duplicate metric id
    uint8 internal constant ALGORITHM_ID        = 3;  // zero algorithm id
    uint8 internal constant SCOPE_RULE          = 4;  // zero scope rule hash
    uint8 internal constant PLAN                = 5;  // zero plan hash
    uint8 internal constant SELECTION           = 6;  // child series without a selection hash
    uint8 internal constant CHAIN_ID            = 7;  // native subject not on this chain
    uint8 internal constant REGISTRY            = 8;  // zero registry address for a native subject
    uint8 internal constant ROLE_FOR_EXTERNAL   = 9;  // a native-only role claimed for an external subject
    uint8 internal constant EVIDENCE_KIND       = 10; // zero evidence kind
    uint8 internal constant METRIC_MASK         = 11; // metric mask names a metric beyond the measure
    uint8 internal constant ANNOTATION_KIND     = 12; // zero annotation kind
    uint8 internal constant LEFT_EQUALS_RIGHT   = 13;
    uint8 internal constant PPM_RANGE           = 14; // PPM value above 1_000_000
    uint8 internal constant PARENT_SCOPE        = 15; // child scope rule equals the parent's
    uint8 internal constant PARENT_SUBJECT      = 16; // child subject differs from the parent's
}
