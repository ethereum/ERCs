// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {IATBRegistry} from "./interfaces/IATBRegistry.sol";
import {IATBJournal} from "./interfaces/IATBJournal.sol";
import {IAUFUnitRegistry} from "./interfaces/IAUFUnitRegistry.sol";
import {
    StreamInput,
    Stream,
    StreamBasis,
    Measurement,
    AuthorizationKind,
    Activity,
    CloseInput,
    Close,
    ReviewInput,
    Review,
    ReviewKind,
    ReviewConclusion,
    Seal
} from "./ATBTypes.sol";
import {IERC165} from "./interfaces/IERC165.sol";
import "./ATBErrors.sol";

/// @title Agent Trial Balance registry (Tier A reference implementation)
/// @notice Authoritative record of reporting streams and their period closes. The registry enforces the
///         issuance authorization of each stream, the single normal successor of each period, the order of
///         revisions, the elapsed-period rule and the balance of the declared totals. It never rewrites a close.
contract ATBRegistry is IATBRegistry, IERC165 {
    bytes4 internal constant AUF_UNIT_REGISTRY_ID = 0x7128ef29;

    uint256 private _streamCount;
    mapping(uint256 => Stream) private _streams;
    // unitRegistry => unitId => account => reporting grant
    mapping(address => mapping(uint256 => mapping(address => bool))) private _reportingDelegate;

    mapping(bytes32 => Close) private _closes;
    // streamId => periodIndex => version => closeHash (versions are 1-based)
    mapping(uint256 => mapping(uint32 => mapping(uint32 => bytes32))) private _closeAt;
    mapping(uint256 => mapping(uint32 => uint32)) private _versionCount;

    mapping(bytes32 => Review) private _reviews;
    mapping(bytes32 => bytes32[]) private _reviewsOf;

    // ---------------------------------------------------------------------------------------------
    // ERC-165
    // ---------------------------------------------------------------------------------------------

    function supportsInterface(bytes4 interfaceId) external pure override returns (bool) {
        return interfaceId == type(IATBRegistry).interfaceId || interfaceId == type(IERC165).interfaceId;
    }

    // ---------------------------------------------------------------------------------------------
    // Streams
    // ---------------------------------------------------------------------------------------------

    function openStream(StreamInput calldata input) external override returns (uint256 streamId) {
        if (input.basis != uint8(StreamBasis.Self) && input.basis != uint8(StreamBasis.Observer)) {
            revert InvalidBasis(input.basis);
        }
        if (input.measurement != uint8(Measurement.QuantityOnly) && input.measurement != uint8(Measurement.Financial)) {
            revert InvalidMeasurement(input.measurement);
        }
        if (input.authorizationKind > uint8(AuthorizationKind.ExternalDocument)) {
            revert InvalidAuthorizationKind(input.authorizationKind);
        }
        if (input.measurement == uint8(Measurement.Financial)) {
            if (input.unitOfAccount == bytes32(0)) revert UnitOfAccountRequired();
        } else if (input.unitOfAccount != bytes32(0)) {
            revert UnitOfAccountNotAllowed();
        }

        _checkUnitBinding(input.unit.unitRegistry, input.unit.unitId, input.unit.unitVersion, input.unit.boundaryHash);

        bool verified;
        if (input.basis == uint8(StreamBasis.Self)) {
            if (input.authorizationKind == uint8(AuthorizationKind.None)) revert InvalidAuthorizationKind(0);
            if (input.authorizationHash == bytes32(0)) revert AuthorizationRequired();
            if (input.authorizationKind == uint8(AuthorizationKind.DefinitionController)) {
                address controller = IAUFUnitRegistry(input.unit.unitRegistry).controllerOf(input.unit.unitId);
                if (controller == address(0) || controller != msg.sender) revert NotDefinitionController(msg.sender);
                verified = true;
            } else if (input.authorizationKind == uint8(AuthorizationKind.DelegatedByController)) {
                if (!_reportingDelegate[input.unit.unitRegistry][input.unit.unitId][msg.sender]) {
                    revert NotReportingDelegate(msg.sender);
                }
                verified = true;
            }
        } else if (input.authorizationKind != uint8(AuthorizationKind.None) || input.authorizationHash != bytes32(0)) {
            revert AuthorizationNotForObserver();
        }

        if (input.journal != address(0) && IATBJournal(input.journal).registry() != address(this)) {
            revert JournalRegistryMismatch(input.journal);
        }

        streamId = ++_streamCount;
        Stream storage s = _streams[streamId];
        s.unit = input.unit;
        s.issuer = msg.sender;
        s.basis = input.basis;
        s.measurement = input.measurement;
        s.authorizationKind = input.authorizationKind;
        s.authorizationVerified = verified;
        s.openedFrom = input.openedFrom;
        s.openedAt = uint64(block.timestamp);
        s.policyId = input.policyId;
        s.unitOfAccount = input.unitOfAccount;
        s.authorizationHash = input.authorizationHash;
        s.authorizationURI = input.authorizationURI;
        s.descriptorURI = input.descriptorURI;
        s.journal = input.journal;

        emit StreamOpened(
            streamId,
            input.unit.unitRegistry,
            input.unit.unitId,
            msg.sender,
            input.basis,
            input.measurement,
            input.authorizationKind,
            verified,
            input.policyId
        );
    }

    function setIssuer(uint256 streamId, address newIssuer) external override {
        Stream storage s = _stream(streamId);
        if (msg.sender != s.issuer) revert NotIssuer(msg.sender);
        if (newIssuer == address(0)) revert ZeroAddress();
        emit IssuerChanged(streamId, s.issuer, newIssuer);
        s.issuer = newIssuer;
    }

    function grantReporting(address unitRegistry, uint256 unitId, address account, bool allowed) external override {
        address controller = IAUFUnitRegistry(unitRegistry).controllerOf(unitId);
        if (controller == address(0) || controller != msg.sender) revert NotDefinitionController(msg.sender);
        _reportingDelegate[unitRegistry][unitId][account] = allowed;
        emit ReportingGranted(unitRegistry, unitId, account, allowed);
    }

    // ---------------------------------------------------------------------------------------------
    // Closes
    // ---------------------------------------------------------------------------------------------

    function closePeriod(CloseInput calldata input) external override returns (bytes32 closeHash) {
        Stream storage s = _stream(input.streamId);
        if (msg.sender != s.issuer) revert NotIssuer(msg.sender);
        if (input.activity == 0 || input.activity > uint8(Activity.DataMissing)) revert InvalidActivity(input.activity);
        if (input.documentHash == bytes32(0)) revert DocumentHashRequired();
        if (input.periodIndex == 0) revert PeriodOutOfSequence(1, 0);

        _checkUnitBinding(s.unit.unitRegistry, s.unit.unitId, input.unitVersion, input.boundaryHash);

        if (s.measurement == uint8(Measurement.Financial)) {
            if (input.debitTotal != input.creditTotal) revert UnbalancedTotals(input.debitTotal, input.creditTotal);
        } else if (input.debitTotal != 0 || input.creditTotal != 0 || input.trialBalanceRoot != bytes32(0)) {
            revert AmountsNotAllowed();
        }

        uint32 version;
        uint32 n = input.periodIndex;
        if (input.revises == bytes32(0)) {
            // a new period: the single normal successor of the latest close of the previous period
            if (n != s.periodCount + 1) revert PeriodOutOfSequence(s.periodCount + 1, n);
            uint64 expectedStart = n == 1 ? s.openedFrom : _closes[latestClose(input.streamId, n - 1)].periodEnd;
            if (input.periodStart != expectedStart) revert PeriodStartMismatch(expectedStart, input.periodStart);
            if (input.periodEnd <= input.periodStart) revert PeriodEmpty();
            if (input.periodEnd > block.timestamp) revert PeriodNotElapsed(input.periodEnd, uint64(block.timestamp));
            if (n == 1) {
                if (input.prevCloseHash != bytes32(0)) revert PrevCloseNotAllowed();
            } else {
                bytes32 latest = latestClose(input.streamId, n - 1);
                if (input.prevCloseHash != latest) revert PrevCloseNotLatest(input.prevCloseHash, latest);
            }
            version = 1;
        } else {
            // a revision: linear chain of versions of one period, same bounds, prev of the previous period
            bytes32 latest = latestClose(input.streamId, n);
            if (latest == bytes32(0) || input.revises != latest) revert RevisesNotLatest(input.revises, latest);
            Close storage prior = _closes[latest];
            if (input.periodStart != prior.periodStart) revert PeriodStartMismatch(prior.periodStart, input.periodStart);
            if (input.periodEnd != prior.periodEnd) revert PeriodEndMismatch(prior.periodEnd, input.periodEnd);
            if (n == 1) {
                if (input.prevCloseHash != bytes32(0)) revert PrevCloseNotAllowed();
            } else {
                if (input.prevCloseHash == bytes32(0)) revert PrevCloseRequired();
                Close storage prev = _closes[input.prevCloseHash];
                if (prev.streamId != input.streamId || prev.periodIndex != n - 1) {
                    revert PrevCloseNotOfPreviousPeriod(input.prevCloseHash);
                }
            }
            version = prior.version + 1;
        }

        if (s.journal != address(0)) {
            Seal memory seal = IATBJournal(s.journal).sealPeriod(input.streamId, n);
            if (
                seal.journalRoot != input.journalRoot || seal.postingCount != input.postingCount
                    || seal.trialBalanceRoot != input.trialBalanceRoot || seal.quantityRoot != input.quantityRoot
                    || seal.debitTotal != input.debitTotal || seal.creditTotal != input.creditTotal
            ) revert SealMismatch();
        }
        if (input.revises == bytes32(0)) s.periodCount = n;

        closeHash = computeCloseHash(input, version);
        if (_closes[closeHash].issuer != address(0)) revert DuplicateClose(closeHash);

        Close storage c = _closes[closeHash];
        c.streamId = input.streamId;
        c.periodIndex = n;
        c.version = version;
        c.unitVersion = input.unitVersion;
        c.postingCount = input.postingCount;
        c.activity = input.activity;
        c.periodStart = input.periodStart;
        c.periodEnd = input.periodEnd;
        c.closedAt = uint64(block.timestamp);
        c.issuer = msg.sender;
        c.prevCloseHash = input.prevCloseHash;
        c.revises = input.revises;
        c.boundaryHash = input.boundaryHash;
        c.policyId = input.policyId;
        c.journalRoot = input.journalRoot;
        c.trialBalanceRoot = input.trialBalanceRoot;
        c.quantityRoot = input.quantityRoot;
        c.debitTotal = input.debitTotal;
        c.creditTotal = input.creditTotal;
        c.documentHash = input.documentHash;
        c.closeURI = input.closeURI;

        _closeAt[input.streamId][n][version] = closeHash;
        _versionCount[input.streamId][n] = version;

        emit PeriodClosed(input.streamId, n, version, closeHash, input.prevCloseHash, input.revises, msg.sender);
    }

    /// @notice The close hash (Section 5.5): keccak256(abi.encode(headHash, bodyHash)), where headHash commits to
    ///         the identity and succession fields and bodyHash to the roots, totals, activity and document.
    function computeCloseHash(CloseInput calldata input, uint32 version) public pure returns (bytes32) {
        bytes32 headHash = keccak256(
            abi.encode(
                input.streamId,
                input.periodIndex,
                version,
                input.periodStart,
                input.periodEnd,
                input.prevCloseHash,
                input.revises,
                input.unitVersion,
                input.boundaryHash,
                input.policyId
            )
        );
        bytes32 bodyHash = keccak256(
            abi.encode(
                input.journalRoot,
                input.postingCount,
                input.trialBalanceRoot,
                input.quantityRoot,
                input.debitTotal,
                input.creditTotal,
                input.activity,
                input.documentHash
            )
        );
        return keccak256(abi.encode(headHash, bodyHash));
    }

    // ---------------------------------------------------------------------------------------------
    // Reviews
    // ---------------------------------------------------------------------------------------------

    function review(ReviewInput calldata input) external override returns (bytes32 reviewId) {
        if (_closes[input.closeHash].issuer == address(0)) revert UnknownClose(input.closeHash);
        if (input.kind == 0 || input.kind > uint8(ReviewKind.Dissent)) revert InvalidReviewKind(input.kind);
        if (input.conclusion == 0 || input.conclusion > uint8(ReviewConclusion.UnableToConclude)) {
            revert InvalidReviewConclusion(input.conclusion);
        }
        if (input.reportHash == bytes32(0)) revert ReportHashRequired();
        reviewId = keccak256(
            abi.encode(input.closeHash, msg.sender, input.kind, input.conclusion, input.scopeHash, input.reportHash)
        );
        if (_reviews[reviewId].reviewer != address(0)) revert DuplicateReview(reviewId);
        _reviews[reviewId] = Review({
            closeHash: input.closeHash,
            reviewer: msg.sender,
            kind: input.kind,
            conclusion: input.conclusion,
            reviewedAt: uint64(block.timestamp),
            scopeHash: input.scopeHash,
            reportHash: input.reportHash,
            reportURI: input.reportURI
        });
        _reviewsOf[input.closeHash].push(reviewId);
        emit Reviewed(reviewId, input.closeHash, msg.sender, input.kind, input.conclusion);
    }

    // ---------------------------------------------------------------------------------------------
    // Views
    // ---------------------------------------------------------------------------------------------

    function streamCount() external view override returns (uint256) {
        return _streamCount;
    }

    function streamOf(uint256 streamId) external view override returns (Stream memory) {
        return _stream(streamId);
    }

    function isReportingDelegate(address unitRegistry, uint256 unitId, address account)
        external
        view
        override
        returns (bool)
    {
        return _reportingDelegate[unitRegistry][unitId][account];
    }

    function closeOf(bytes32 closeHash) external view override returns (Close memory) {
        return _closes[closeHash];
    }

    function latestClose(uint256 streamId, uint32 periodIndex) public view override returns (bytes32) {
        uint32 v = _versionCount[streamId][periodIndex];
        return v == 0 ? bytes32(0) : _closeAt[streamId][periodIndex][v];
    }

    function closeAt(uint256 streamId, uint32 periodIndex, uint32 version) external view override returns (bytes32) {
        return _closeAt[streamId][periodIndex][version];
    }

    function versionCount(uint256 streamId, uint32 periodIndex) external view override returns (uint32) {
        return _versionCount[streamId][periodIndex];
    }

    function isAffected(bytes32 closeHash) external view override returns (bool) {
        Close storage c = _closes[closeHash];
        if (c.issuer == address(0)) revert UnknownClose(closeHash);
        if (c.periodIndex == 1) return false;
        return c.prevCloseHash != latestClose(c.streamId, c.periodIndex - 1);
    }

    function reviewCount(bytes32 closeHash) external view override returns (uint256) {
        return _reviewsOf[closeHash].length;
    }

    function reviewAt(bytes32 closeHash, uint256 index) external view override returns (bytes32) {
        return _reviewsOf[closeHash][index];
    }

    function reviewOf(bytes32 reviewId) external view override returns (Review memory) {
        return _reviews[reviewId];
    }

    // ---------------------------------------------------------------------------------------------
    // Internal
    // ---------------------------------------------------------------------------------------------

    function _stream(uint256 streamId) internal view returns (Stream storage s) {
        s = _streams[streamId];
        if (s.issuer == address(0)) revert UnknownStream(streamId);
    }

    /// @dev The Unit Registry must support ERC-8454 and the pinned version must carry the given boundary hash.
    function _checkUnitBinding(address unitRegistry, uint256 unitId, uint32 version, bytes32 boundaryHash)
        internal
        view
    {
        bool ok;
        if (unitRegistry.code.length == 0) revert UnitRegistryNotSupported(unitRegistry);
        try IERC165(unitRegistry).supportsInterface(AUF_UNIT_REGISTRY_ID) returns (bool supported) {
            ok = supported;
        } catch {
            ok = false;
        }
        if (!ok) revert UnitRegistryNotSupported(unitRegistry);
        bytes32 actual;
        try IAUFUnitRegistry(unitRegistry).versionOf(unitId, version) returns (bytes32 hash, string memory, uint64, uint256) {
            actual = hash;
        } catch {
            actual = bytes32(0);
        }
        if (actual == bytes32(0) || actual != boundaryHash) {
            revert UnitVersionMismatch(unitId, version, boundaryHash, actual);
        }
    }
}
