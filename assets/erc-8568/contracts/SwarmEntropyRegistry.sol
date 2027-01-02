// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.28;

import {SEFTypes as T} from "./SEFTypes.sol";
import {ISwarmEntropyRegistry} from "./interfaces/ISwarmEntropyRegistry.sol";
import {ISEFMeasureRegistry} from "./interfaces/ISEFMeasureRegistry.sol";
import {ISwarmRegistry} from "./upstream/erc8447/ISwarmRegistry.sol";
import {SAITypes} from "./upstream/erc8447/SAITypes.sol";
import "./SEFErrors.sol";

/// @title  SwarmEntropyRegistry — reference implementation (v0.1.0)
/// @notice See ISwarmEntropyRegistry for what the registry enforces and what it leaves to clients.
contract SwarmEntropyRegistry is ISwarmEntropyRegistry {
    ISEFMeasureRegistry private immutable _measures;

    mapping(bytes32 => T.Series) private _series;
    mapping(bytes32 => bytes32[]) private _seriesObservations;
    mapping(bytes32 => T.Observation) private _observations;
    mapping(bytes32 => T.MetricValue[]) private _observationValues;
    mapping(bytes32 => T.Comparison) private _comparisons;
    mapping(bytes32 => T.MetricComparison[]) private _comparisonMetrics;
    mapping(bytes32 => T.Recomputation) private _recomputations;
    mapping(bytes32 => T.MetricValue[]) private _recomputationValues;
    mapping(bytes32 => T.Association) private _associations;
    mapping(bytes32 => T.Annotation) private _annotations;

    constructor(address measureRegistry_) {
        if (measureRegistry_ == address(0) || measureRegistry_.code.length == 0) revert SEF_BadInput(SEFInputCodes.REGISTRY);
        _measures = ISEFMeasureRegistry(measureRegistry_);
    }

    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == type(ISwarmEntropyRegistry).interfaceId || interfaceId == 0x01ffc9a7;
    }

    function measureRegistry() external view returns (address) {
        return address(_measures);
    }

    // ------------------------------------------------------------------
    // Series
    // ------------------------------------------------------------------

    /// @inheritdoc ISwarmEntropyRegistry
    function openSeries(T.SeriesInput calldata input) external returns (bytes32 seriesId) {
        if (!_measures.measureExists(input.measureId)) revert SEF_UnknownMeasure(input.measureId);
        if (input.scopeRuleHash == bytes32(0)) revert SEF_BadInput(SEFInputCodes.SCOPE_RULE);
        if (input.planHash == bytes32(0)) revert SEF_BadInput(SEFInputCodes.PLAN);
        _checkSubject(input.subject);
        if (input.parentSeriesId != bytes32(0)) {
            T.Series storage parent = _series[input.parentSeriesId];
            if (parent.status == T.SeriesStatus.NONE) revert SEF_BadParent(input.parentSeriesId);
            if (input.selectionHash == bytes32(0)) revert SEF_BadInput(SEFInputCodes.SELECTION);
            if (parent.scopeRuleHash == input.scopeRuleHash) revert SEF_BadInput(SEFInputCodes.PARENT_SCOPE);
            if (keccak256(abi.encode(parent.subject)) != keccak256(abi.encode(input.subject))) {
                revert SEF_BadInput(SEFInputCodes.PARENT_SUBJECT);
            }
        }
        bytes32 content = keccak256(abi.encode(
            input.subject, input.measureId, input.scopeRuleHash, input.planHash,
            input.parentSeriesId, input.selectionHash, input.comparabilityClass, input.salt
        ));
        seriesId = keccak256(abi.encode(T.TYPE_SERIES, block.chainid, address(this), msg.sender, content));
        if (_series[seriesId].status != T.SeriesStatus.NONE) revert SEF_AlreadyExists(seriesId);

        T.Series storage s = _series[seriesId];
        s.controller = msg.sender;
        s.subject = input.subject;
        s.measureId = input.measureId;
        s.scopeRuleHash = input.scopeRuleHash;
        s.planHash = input.planHash;
        s.parentSeriesId = input.parentSeriesId;
        s.selectionHash = input.selectionHash;
        s.comparabilityClass = input.comparabilityClass;
        s.status = T.SeriesStatus.OPEN;
        s.openedAt = uint48(block.timestamp);

        emit SeriesOpened(seriesId, msg.sender, input.measureId, input.subject, input.scopeRuleHash,
                          input.planHash, input.parentSeriesId, input.comparabilityClass);
    }

    /// @inheritdoc ISwarmEntropyRegistry
    function sealSeries(bytes32 seriesId) external {
        T.Series storage s = _requireController(seriesId);
        if (s.status == T.SeriesStatus.SEALED) revert SEF_SeriesSealed(seriesId);
        s.status = T.SeriesStatus.SEALED;
        s.sealedAt = uint48(block.timestamp);
        emit SeriesSealed(seriesId, msg.sender);
    }

    // ------------------------------------------------------------------
    // Observations
    // ------------------------------------------------------------------

    /// @inheritdoc ISwarmEntropyRegistry
    function record(T.ObservationInput calldata input) external returns (bytes32 observationId) {
        T.Series storage s = _requireController(input.seriesId);
        if (input.window.start >= input.window.end) revert SEF_BadWindow(input.window.start, input.window.end);
        _checkValues(s.measureId, input.values, true);

        if (input.revises != bytes32(0)) {
            T.Observation storage prev = _observations[input.revises];
            if (prev.seriesId != input.seriesId || prev.status != T.ObservationStatus.RECORDED) revert SEF_BadRevision(input.revises);
            if (prev.window.start != input.window.start || prev.window.end != input.window.end) revert SEF_BadRevision(input.revises);
        } else if (s.status == T.SeriesStatus.SEALED) {
            revert SEF_SeriesSealed(input.seriesId);
        }

        (uint256 seatEpoch, T.RuleBoundary ruleBoundary) = _checkRole(s.subject, input.role);

        bytes32 content = keccak256(abi.encode(
            input.seriesId, input.window, input.scopeInstanceHash, input.contextHash, input.source,
            input.commitments, keccak256(abi.encode(input.values)), input.role, input.flows, input.revises
        ));
        observationId = keccak256(abi.encode(T.TYPE_OBSERVATION, block.chainid, address(this), msg.sender, content));
        if (_observations[observationId].status != T.ObservationStatus.NONE) revert SEF_AlreadyExists(observationId);

        T.Observation storage o = _observations[observationId];
        o.seriesId = input.seriesId;
        o.issuer = msg.sender;
        o.role = input.role;
        o.issuerSeatEpoch = seatEpoch;
        o.ruleBoundary = ruleBoundary;
        o.flows = input.flows;
        o.window = input.window;
        o.scopeInstanceHash = input.scopeInstanceHash;
        o.contextHash = input.contextHash;
        o.source = input.source;
        o.commitments = input.commitments;
        o.status = T.ObservationStatus.RECORDED;
        o.retrospective = s.openedAt > input.window.start;
        o.registeredAt = uint48(block.timestamp);
        o.registeredBlock = uint64(block.number);
        o.revises = input.revises;
        T.MetricValue[] storage vals = _observationValues[observationId];
        for (uint256 i; i < input.values.length; ++i) vals.push(input.values[i]);

        _seriesObservations[input.seriesId].push(observationId);
        s.observationCount += 1;

        if (input.revises != bytes32(0)) {
            T.Observation storage prev = _observations[input.revises];
            prev.status = T.ObservationStatus.SUPERSEDED;
            prev.supersededBy = observationId;
            emit ObservationSuperseded(input.revises, observationId);
        }
        emit ObservationRecorded(observationId, input.seriesId, msg.sender, input.role,
                                 input.window.start, input.window.end, o.retrospective, input.revises);
    }

    /// @inheritdoc ISwarmEntropyRegistry
    function withdraw(bytes32 observationId) external {
        T.Observation storage o = _observations[observationId];
        if (o.status == T.ObservationStatus.NONE) revert SEF_UnknownObservation(observationId);
        _requireController(o.seriesId);
        if (o.status != T.ObservationStatus.RECORDED) revert SEF_NotRecorded(observationId);
        o.status = T.ObservationStatus.WITHDRAWN;
        emit ObservationWithdrawn(observationId, msg.sender);
    }

    /// @inheritdoc ISwarmEntropyRegistry
    function associate(bytes32 observationId, T.EvidenceRef[] calldata refs) external returns (bytes32[] memory associationIds) {
        T.Observation storage o = _observations[observationId];
        if (o.status == T.ObservationStatus.NONE) revert SEF_UnknownObservation(observationId);
        T.Series storage s = _requireController(o.seriesId);
        if (refs.length == 0 || refs.length > T.MAX_REFS) revert SEF_TooMany(refs.length, T.MAX_REFS);
        uint32 metricCount = _measures.metricCountOf(s.measureId);
        associationIds = new bytes32[](refs.length);
        for (uint256 i; i < refs.length; ++i) {
            T.EvidenceRef calldata r = refs[i];
            if (r.kind == bytes32(0)) revert SEF_BadInput(SEFInputCodes.EVIDENCE_KIND);
            if (metricCount < 64 && (r.metricMask >> metricCount) != 0) revert SEF_BadInput(SEFInputCodes.METRIC_MASK);
            bytes32 id = keccak256(abi.encode(T.TYPE_ASSOCIATION, observationId, r.kind, r.version, r.chainId, r.registry, r.subject, r.ref));
            if (_associations[id].registeredAt != 0) revert SEF_AlreadyExists(id);
            T.Association storage a = _associations[id];
            a.observationId = observationId;
            a.issuer = msg.sender;
            a.registeredAt = uint48(block.timestamp);
            a.ref = r;
            associationIds[i] = id;
            emit EvidenceAssociated(id, observationId, r.kind, r.registry, r.subject, r.ref);
        }
    }

    // ------------------------------------------------------------------
    // Third-party records
    // ------------------------------------------------------------------

    /// @inheritdoc ISwarmEntropyRegistry
    function attestRecomputation(T.RecomputationInput calldata input) external returns (bytes32 recomputationId) {
        T.Observation storage o = _observations[input.observationId];
        if (o.status == T.ObservationStatus.NONE) revert SEF_UnknownObservation(input.observationId);
        bool hasValues = input.values.length != 0;
        if (hasValues) _checkValues(_series[o.seriesId].measureId, input.values, false);
        bytes32 content = keccak256(abi.encode(
            input.observationId, input.methodHash, input.commitments, input.level, input.outcome,
            keccak256(abi.encode(input.values))
        ));
        recomputationId = keccak256(abi.encode(T.TYPE_RECOMPUTATION, block.chainid, address(this), msg.sender, content));
        if (_recomputations[recomputationId].registeredAt != 0) revert SEF_AlreadyExists(recomputationId);
        T.Recomputation storage r = _recomputations[recomputationId];
        r.attester = msg.sender;
        r.observationId = input.observationId;
        r.methodHash = input.methodHash;
        r.commitments = input.commitments;
        r.level = input.level;
        r.outcome = input.outcome;
        r.registeredAt = uint48(block.timestamp);
        r.hasValues = hasValues;
        T.MetricValue[] storage vals = _recomputationValues[recomputationId];
        for (uint256 i; i < input.values.length; ++i) vals.push(input.values[i]);
        emit RecomputationAttested(recomputationId, input.observationId, msg.sender, input.level, input.outcome);
    }

    /// @inheritdoc ISwarmEntropyRegistry
    function annotate(bytes32 target, bytes32 kind, bytes32 contentHash, string calldata uri) external returns (bytes32 annotationId) {
        if (kind == bytes32(0)) revert SEF_BadInput(SEFInputCodes.ANNOTATION_KIND);
        if (bytes(uri).length > T.MAX_URI) revert SEF_UriTooLong(bytes(uri).length);
        if (_observations[target].status == T.ObservationStatus.NONE && _comparisons[target].registeredAt == 0) revert SEF_UnknownTarget(target);
        annotationId = keccak256(abi.encode(T.TYPE_ANNOTATION, block.chainid, address(this), msg.sender, target, kind, contentHash));
        if (_annotations[annotationId].registeredAt != 0) revert SEF_AlreadyExists(annotationId);
        T.Annotation storage a = _annotations[annotationId];
        a.target = target;
        a.issuer = msg.sender;
        a.kind = kind;
        a.contentHash = contentHash;
        a.registeredAt = uint48(block.timestamp);
        a.uri = uri;
        emit Annotated(annotationId, target, msg.sender, kind);
    }

    // ------------------------------------------------------------------
    // Comparisons
    // ------------------------------------------------------------------

    /// @inheritdoc ISwarmEntropyRegistry
    function recordComparison(T.ComparisonInput calldata input) external returns (bytes32 comparisonId) {
        if (input.left == input.right) revert SEF_BadInput(SEFInputCodes.LEFT_EQUALS_RIGHT);
        T.Observation storage l = _observations[input.left];
        T.Observation storage r = _observations[input.right];
        if (l.status == T.ObservationStatus.NONE) revert SEF_UnknownObservation(input.left);
        if (r.status == T.ObservationStatus.NONE) revert SEF_UnknownObservation(input.right);
        if (l.status != T.ObservationStatus.RECORDED) revert SEF_InputNotCurrent(input.left);
        if (r.status != T.ObservationStatus.RECORDED) revert SEF_InputNotCurrent(input.right);
        T.Series storage ls = _series[l.seriesId];
        T.Series storage rs = _series[r.seriesId];
        if (ls.measureId != rs.measureId) revert SEF_MeasureMismatch(ls.measureId, rs.measureId);
        uint32 metricCount = _measures.metricCountOf(ls.measureId);
        if (input.metrics.length != metricCount) revert SEF_BadMetrics(input.metrics.length, metricCount);
        bool sameScopeRule = ls.scopeRuleHash == rs.scopeRuleHash;
        for (uint256 i; i < input.metrics.length; ++i) {
            T.MetricComparison calldata m = input.metrics[i];
            _checkReason(i, m.verdict, m.reasonCode);
            if (m.verdict == T.Verdict.INCOMPARABLE || m.verdict == T.Verdict.INSUFFICIENT) {
                if (m.deltaValidity != T.DeltaValidity.NONE || m.delta != 0) revert SEF_DeltaNotAllowed(i);
            } else {
                if (m.verdict == T.Verdict.DIRECT) {
                    if (!sameScopeRule) revert SEF_DirectNeedsSameScopeRule(i);
                    _checkDirect(i, ls.measureId, input.left, input.right, m);
                }
                if (m.verdict == T.Verdict.ADJUSTED && m.adjustmentHash == bytes32(0)) revert SEF_AdjustmentMissing(i);
                if (m.deltaValidity == T.DeltaValidity.NONE && m.delta != 0) revert SEF_DeltaNotAllowed(i);
            }
        }
        bytes32 content = keccak256(abi.encode(
            input.left, input.right, input.questionHash, input.policyHash, input.resultCommitment,
            keccak256(abi.encode(input.metrics))
        ));
        comparisonId = keccak256(abi.encode(T.TYPE_COMPARISON, block.chainid, address(this), msg.sender, content));
        if (_comparisons[comparisonId].registeredAt != 0) revert SEF_AlreadyExists(comparisonId);
        T.Comparison storage c = _comparisons[comparisonId];
        c.issuer = msg.sender;
        c.left = input.left;
        c.right = input.right;
        c.measureId = ls.measureId;
        c.questionHash = input.questionHash;
        c.policyHash = input.policyHash;
        c.resultCommitment = input.resultCommitment;
        c.registeredAt = uint48(block.timestamp);
        c.metricCount = metricCount;
        T.MetricComparison[] storage ms = _comparisonMetrics[comparisonId];
        for (uint256 i; i < input.metrics.length; ++i) ms.push(input.metrics[i]);
        emit ComparisonRecorded(comparisonId, input.left, input.right, msg.sender, input.questionHash, input.policyHash);
    }

    /// @dev Section 8.3: DIRECT carries zero; every other verdict carries a non-zero code, and a code below
    ///      REASON_EXTENSION_FLOOR must belong to the verdict's class (0x01xx, 0x02xx, 0x03xx).
    function _checkReason(uint256 i, T.Verdict verdict, uint16 code) private pure {
        if (verdict == T.Verdict.DIRECT) {
            if (code != 0) revert SEF_ReasonClassMismatch(i, code);
            return;
        }
        if (code == 0) revert SEF_ReasonRequired(i);
        if (code < T.REASON_EXTENSION_FLOOR) {
            uint16 expected = verdict == T.Verdict.INCOMPARABLE ? 1 : (verdict == T.Verdict.INSUFFICIENT ? 2 : 3);
            if (code >> 8 != expected) revert SEF_ReasonClassMismatch(i, code);
        }
    }

    /// @dev Section 8.1: a DIRECT difference is right minus left of two readings this registry holds. Both
    ///      readings must be VALID and the difference present (VALID, or INSUFFICIENT_PRECISION when formed from
    ///      display values). Each stored MICROBIT or PPM value is within 0.5 of its unrounded value and the
    ///      difference is quantized once, so it lies within 1 of the difference of the stored values; COUNT,
    ///      BYTES and SECONDS are exact.
    function _checkDirect(uint256 i, bytes32 measureId, bytes32 left, bytes32 right, T.MetricComparison calldata m) private view {
        T.MetricValue storage lv = _observationValues[left][i];
        T.MetricValue storage rv = _observationValues[right][i];
        if (lv.validity != T.Validity.VALID || rv.validity != T.Validity.VALID) revert SEF_DirectNeedsValidReadings(i);
        int256 stored = int256(uint256(rv.value)) - int256(uint256(lv.value));
        if (m.deltaValidity == T.DeltaValidity.NONE) revert SEF_DirectDeltaMismatch(i, stored, m.delta);
        T.UnitKind unit = _measures.metricAt(measureId, uint32(i)).unit;
        int256 tolerance = (unit == T.UnitKind.MICROBIT || unit == T.UnitKind.PPM) ? int256(1) : int256(0);
        int256 off = m.delta - stored;
        if (off > tolerance || off < -tolerance) revert SEF_DirectDeltaMismatch(i, stored, m.delta);
    }

    // ------------------------------------------------------------------
    // Reads
    // ------------------------------------------------------------------

    function getSeries(bytes32 seriesId) external view returns (T.Series memory) {
        if (_series[seriesId].status == T.SeriesStatus.NONE) revert SEF_UnknownSeries(seriesId);
        return _series[seriesId];
    }

    function seriesObservationAt(bytes32 seriesId, uint64 index) external view returns (bytes32) {
        return _seriesObservations[seriesId][index];
    }

    function getObservation(bytes32 observationId) external view returns (T.Observation memory) {
        if (_observations[observationId].status == T.ObservationStatus.NONE) revert SEF_UnknownObservation(observationId);
        return _observations[observationId];
    }

    function observationValues(bytes32 observationId) external view returns (T.MetricValue[] memory) {
        return _observationValues[observationId];
    }

    function isCurrent(bytes32 observationId) public view returns (bool) {
        return _observations[observationId].status == T.ObservationStatus.RECORDED;
    }

    function getComparison(bytes32 comparisonId) external view returns (T.Comparison memory) {
        if (_comparisons[comparisonId].registeredAt == 0) revert SEF_UnknownComparison(comparisonId);
        return _comparisons[comparisonId];
    }

    function comparisonMetrics(bytes32 comparisonId) external view returns (T.MetricComparison[] memory) {
        return _comparisonMetrics[comparisonId];
    }

    /// @notice CURRENT while both inputs are still RECORDED; STALE once either was withdrawn or superseded.
    function comparisonState(bytes32 comparisonId) external view returns (T.ComparisonState) {
        T.Comparison storage c = _comparisons[comparisonId];
        if (c.registeredAt == 0) return T.ComparisonState.NONE;
        return (isCurrent(c.left) && isCurrent(c.right)) ? T.ComparisonState.CURRENT : T.ComparisonState.STALE;
    }

    function getRecomputation(bytes32 recomputationId) external view returns (T.Recomputation memory) {
        return _recomputations[recomputationId];
    }

    function recomputationValues(bytes32 recomputationId) external view returns (T.MetricValue[] memory) {
        return _recomputationValues[recomputationId];
    }

    function getAssociation(bytes32 associationId) external view returns (T.Association memory) {
        return _associations[associationId];
    }

    function getAnnotation(bytes32 annotationId) external view returns (T.Annotation memory) {
        return _annotations[annotationId];
    }

    // ------------------------------------------------------------------
    // Internal checks
    // ------------------------------------------------------------------

    function _requireController(bytes32 seriesId) internal view returns (T.Series storage s) {
        s = _series[seriesId];
        if (s.status == T.SeriesStatus.NONE) revert SEF_UnknownSeries(seriesId);
        if (s.controller != msg.sender) revert SEF_NotController(seriesId, msg.sender);
    }

    /// @dev Native subjects must be on this chain, in a registry that reports the ERC-8447 interface and
    ///      knows the swarm. External subjects are recorded as given and never verified.
    function _checkSubject(T.Subject calldata subject) internal view {
        if (subject.kind == T.SubjectKind.EXTERNAL) return;
        if (subject.chainId != block.chainid) revert SEF_BadInput(SEFInputCodes.CHAIN_ID);
        if (subject.registry == address(0) || subject.registry.code.length == 0) revert SEF_BadInput(SEFInputCodes.REGISTRY);
        try ISwarmRegistry(subject.registry).supportsInterface(T.ERC8447_INTERFACE_ID) returns (bool ok) {
            if (!ok) revert SEF_SubjectUnverifiable(subject.registry, subject.id);
        } catch {
            revert SEF_SubjectUnverifiable(subject.registry, subject.id);
        }
        try ISwarmRegistry(subject.registry).getSwarm(subject.id) returns (SAITypes.Swarm memory sw) {
            if (uint8(sw.state) == T.ERC8447_STATE_NONE) revert SEF_SubjectUnverifiable(subject.registry, subject.id);
        } catch {
            revert SEF_SubjectUnverifiable(subject.registry, subject.id);
        }
    }

    /// @dev Role claims are checked against the ERC-8447 registry at the moment of submission. A read that
    ///      fails is a reason to refuse, never to fall back on an earlier answer.
    function _checkRole(T.Subject storage subject, T.IssuerRole role) internal view returns (uint256 seatEpoch, T.RuleBoundary ruleBoundary) {
        if (subject.kind == T.SubjectKind.EXTERNAL) {
            if (role != T.IssuerRole.EXTERNAL) revert SEF_BadInput(SEFInputCodes.ROLE_FOR_EXTERNAL);
            return (0, T.RuleBoundary.UNKNOWN);
        }
        ISwarmRegistry reg = ISwarmRegistry(subject.registry);
        bytes32 swarmId = subject.id;
        SAITypes.Swarm memory sw;
        try reg.getSwarm(swarmId) returns (SAITypes.Swarm memory got) {
            sw = got;
        } catch {
            revert SEF_IdentityUnverifiable(subject.registry, swarmId);
        }
        try reg.phaseSpecOf(swarmId, sw.phase) returns (SAITypes.PhaseSpec memory ps) {
            ruleBoundary = T.RuleBoundary(uint8(ps.boundary) + 1);
        } catch {
            ruleBoundary = T.RuleBoundary.UNKNOWN;
        }
        if (role == T.IssuerRole.EXTERNAL) return (0, ruleBoundary);
        if (role == T.IssuerRole.SWARM_ACCOUNT) {
            if (sw.account != msg.sender || uint8(sw.state) == T.ERC8447_STATE_DISSOLVED) revert SEF_RoleNotHeld(uint8(role), msg.sender);
            return (0, ruleBoundary);
        }
        if (role == T.IssuerRole.REPRESENTATIVE) {
            try reg.isAuthorized(swarmId, SAITypes.DecisionPoint(T.ERC8447_DP_REPRESENT), msg.sender) returns (bool ok) {
                if (!ok) revert SEF_RoleNotHeld(uint8(role), msg.sender);
            } catch {
                revert SEF_IdentityUnverifiable(subject.registry, swarmId);
            }
            return (0, ruleBoundary);
        }
        // MEMBER
        try reg.memberStatus(swarmId, msg.sender) returns (SAITypes.MemberStatus st, SAITypes.ExitReason) {
            if (uint8(st) != T.ERC8447_MEMBER_ACTIVE) revert SEF_RoleNotHeld(uint8(role), msg.sender);
        } catch {
            revert SEF_IdentityUnverifiable(subject.registry, swarmId);
        }
        try reg.seatEpochOf(swarmId, msg.sender) returns (uint256 epoch) {
            seatEpoch = epoch;
        } catch {
            revert SEF_IdentityUnverifiable(subject.registry, swarmId);
        }
    }

    /// @dev Values are aligned to the measure's metric order. A value is meaningful only when VALID; other
    ///      validities carry a zero value. PPM values are bounded by 1_000_000.
    function _checkValues(bytes32 measureId, T.MetricValue[] calldata values, bool /*observation*/) internal view {
        uint32 metricCount = _measures.metricCountOf(measureId);
        if (values.length != metricCount) revert SEF_BadMetrics(values.length, metricCount);
        for (uint256 i; i < values.length; ++i) {
            T.MetricValue calldata v = values[i];
            if (v.validity != T.Validity.VALID) {
                if (v.value != 0) revert SEF_BadValue(i);
                continue;
            }
            if (_measures.metricAt(measureId, uint32(i)).unit == T.UnitKind.PPM && v.value > T.PPM_ONE) revert SEF_BadInput(SEFInputCodes.PPM_RANGE);
        }
    }
}
