// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {IATBJournal} from "../interfaces/IATBJournal.sol";
import {IAUFUnitRegistry} from "../interfaces/IAUFUnitRegistry.sol";
import {IERC165} from "../interfaces/IERC165.sol";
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
} from "../ATBTypes.sol";
import "../ATBErrors.sol";

/// @notice Storage of the ATB registry. Kept in one struct so that the state-changing logic can live in an
///         external library: the registry's runtime code then stays within the per-transaction gas limit of
///         networks that price code deposit high.
struct RegistryState {
    uint256 streamCount;
    mapping(uint256 => Stream) streams;
    // unitRegistry => unitId => controller that made the grant => account => reporting grant (Section 4.2)
    mapping(address => mapping(uint256 => mapping(address => mapping(address => bool)))) reportingDelegate;
    mapping(bytes32 => Close) closes;
    // streamId => periodIndex => version => closeHash (versions are 1-based)
    mapping(uint256 => mapping(uint32 => mapping(uint32 => bytes32))) closeAt;
    mapping(uint256 => mapping(uint32 => uint32)) versionCount;
    mapping(bytes32 => Review) reviews;
    mapping(bytes32 => bytes32[]) reviewsOf;
}

/// @title ATB registry logic (external library of the Tier A reference implementation)
/// @notice The rules of Sections 3, 4, 5.5 and 7 of the ERC. Called by delegatecall from ATBRegistry, so the
///         events below are emitted by the registry's address; they repeat the declarations of IATBRegistry.
library ATBRegistryLogic {
    bytes4 internal constant AUF_UNIT_REGISTRY_ID = 0x7128ef29;

    event StreamOpened(
        uint256 indexed streamId,
        address indexed unitRegistry,
        uint256 indexed unitId,
        address issuer,
        uint8 basis,
        uint8 measurement,
        uint8 authorizationKind,
        bool authorizationVerified,
        bytes32 policyId
    );
    event PeriodClosed(
        uint256 indexed streamId,
        uint32 indexed periodIndex,
        uint32 version,
        bytes32 closeHash,
        bytes32 prevCloseHash,
        bytes32 revises,
        address issuer
    );
    event Reviewed(
        bytes32 indexed reviewId, bytes32 indexed closeHash, address indexed reviewer, uint8 kind, uint8 conclusion
    );

    // ---------------------------------------------------------------------------------------------
    // Streams
    // ---------------------------------------------------------------------------------------------

    function openStream(RegistryState storage s, StreamInput calldata input, address registry)
        external
        returns (uint256 streamId)
    {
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

        checkUnitBinding(input.unit.unitRegistry, input.unit.unitId, input.unit.unitVersion, input.unit.boundaryHash);

        bool verified;
        if (input.basis == uint8(StreamBasis.Self)) {
            if (input.authorizationKind == uint8(AuthorizationKind.None)) revert InvalidAuthorizationKind(0);
            if (input.authorizationHash == bytes32(0)) revert AuthorizationRequired();
            if (input.authorizationKind == uint8(AuthorizationKind.DefinitionController)) {
                address controller = IAUFUnitRegistry(input.unit.unitRegistry).controllerOf(input.unit.unitId);
                if (controller == address(0) || controller != msg.sender) revert NotDefinitionController(msg.sender);
                verified = true;
            } else if (input.authorizationKind == uint8(AuthorizationKind.DelegatedByController)) {
                if (!isDelegateOfController(s, input.unit.unitRegistry, input.unit.unitId, msg.sender)) {
                    revert NotReportingDelegate(msg.sender);
                }
                verified = true;
            }
        } else if (input.authorizationKind != uint8(AuthorizationKind.None) || input.authorizationHash != bytes32(0)) {
            revert AuthorizationNotForObserver();
        }

        if (input.journal != address(0) && IATBJournal(input.journal).registry() != registry) {
            revert JournalRegistryMismatch(input.journal);
        }

        streamId = ++s.streamCount;
        Stream storage st = s.streams[streamId];
        st.unit = input.unit;
        st.issuer = msg.sender;
        st.basis = input.basis;
        st.measurement = input.measurement;
        st.authorizationKind = input.authorizationKind;
        st.authorizationVerified = verified;
        st.openedFrom = input.openedFrom;
        st.openedAt = uint64(block.timestamp);
        st.policyId = input.policyId;
        st.unitOfAccount = input.unitOfAccount;
        st.authorizationHash = input.authorizationHash;
        st.authorizationURI = input.authorizationURI;
        st.descriptorURI = input.descriptorURI;
        st.journal = input.journal;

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

    // ---------------------------------------------------------------------------------------------
    // Closes
    // ---------------------------------------------------------------------------------------------

    function closePeriod(RegistryState storage s, CloseInput calldata input) external returns (bytes32 closeHash) {
        Stream storage st = s.streams[input.streamId];
        if (st.issuer == address(0)) revert UnknownStream(input.streamId);
        if (msg.sender != st.issuer) revert NotIssuer(msg.sender);
        if (input.activity == 0 || input.activity > uint8(Activity.DataMissing)) revert InvalidActivity(input.activity);
        if (input.documentHash == bytes32(0)) revert DocumentHashRequired();
        if (input.periodIndex == 0) revert PeriodOutOfSequence(1, 0);

        checkUnitBinding(st.unit.unitRegistry, st.unit.unitId, input.unitVersion, input.boundaryHash);

        if (st.measurement == uint8(Measurement.Financial)) {
            if (input.debitTotal != input.creditTotal) revert UnbalancedTotals(input.debitTotal, input.creditTotal);
        } else if (input.debitTotal != 0 || input.creditTotal != 0 || input.trialBalanceRoot != bytes32(0)) {
            revert AmountsNotAllowed();
        }

        uint32 version = _checkSuccession(s, st, input);

        if (st.journal != address(0)) {
            Seal memory seal = IATBJournal(st.journal).sealPeriod(input.streamId, input.periodIndex);
            if (
                seal.journalRoot != input.journalRoot || seal.postingCount != input.postingCount
                    || seal.trialBalanceRoot != input.trialBalanceRoot || seal.quantityRoot != input.quantityRoot
                    || seal.debitTotal != input.debitTotal || seal.creditTotal != input.creditTotal
            ) revert SealMismatch();
        }
        if (input.revises == bytes32(0)) st.periodCount = input.periodIndex;

        closeHash = computeCloseHash(input, version);
        if (s.closes[closeHash].issuer != address(0)) revert DuplicateClose(closeHash);
        _store(s.closes[closeHash], input, version, _authorizedAtClose(s, st));
        s.closeAt[input.streamId][input.periodIndex][version] = closeHash;
        s.versionCount[input.streamId][input.periodIndex] = version;

        emit PeriodClosed(
            input.streamId, input.periodIndex, version, closeHash, input.prevCloseHash, input.revises, msg.sender
        );
    }

    /// @dev Section 5.5: a first version is the single normal successor of the latest close of the previous
    ///      period; a revision extends the linear chain of versions of its period. Returns the version.
    function _checkSuccession(RegistryState storage s, Stream storage st, CloseInput calldata input)
        private
        view
        returns (uint32 version)
    {
        uint32 n = input.periodIndex;
        if (input.revises == bytes32(0)) {
            if (n != st.periodCount + 1) revert PeriodOutOfSequence(st.periodCount + 1, n);
            uint64 expectedStart = n == 1 ? st.openedFrom : s.closes[latest(s, input.streamId, n - 1)].periodEnd;
            if (input.periodStart != expectedStart) revert PeriodStartMismatch(expectedStart, input.periodStart);
            if (input.periodEnd <= input.periodStart) revert PeriodEmpty();
            if (input.periodEnd > block.timestamp) revert PeriodNotElapsed(input.periodEnd, uint64(block.timestamp));
            if (n == 1) {
                if (input.prevCloseHash != bytes32(0)) revert PrevCloseNotAllowed();
            } else {
                bytes32 prevLatest = latest(s, input.streamId, n - 1);
                if (input.prevCloseHash != prevLatest) revert PrevCloseNotLatest(input.prevCloseHash, prevLatest);
            }
            return 1;
        }
        bytes32 current = latest(s, input.streamId, n);
        if (current == bytes32(0) || input.revises != current) revert RevisesNotLatest(input.revises, current);
        Close storage prior = s.closes[current];
        if (input.periodStart != prior.periodStart) revert PeriodStartMismatch(prior.periodStart, input.periodStart);
        if (input.periodEnd != prior.periodEnd) revert PeriodEndMismatch(prior.periodEnd, input.periodEnd);
        if (n == 1) {
            if (input.prevCloseHash != bytes32(0)) revert PrevCloseNotAllowed();
        } else {
            if (input.prevCloseHash == bytes32(0)) revert PrevCloseRequired();
            Close storage prev = s.closes[input.prevCloseHash];
            if (prev.streamId != input.streamId || prev.periodIndex != n - 1) {
                revert PrevCloseNotOfPreviousPeriod(input.prevCloseHash);
            }
        }
        version = prior.version + 1;
    }

    /// @dev Section 4.2: kinds 1 and 2 are re-checked at every close against the issuer recording it. A close whose
    ///      issuer no longer holds the authorization (rotation by `setIssuer`, revocation by `grantReporting`, change of
    ///      controller) is recorded, not rejected, with `authorizationVerified = false`.
    function _authorizedAtClose(RegistryState storage s, Stream storage st) private view returns (bool) {
        uint8 kind = st.authorizationKind;
        if (kind == uint8(AuthorizationKind.DelegatedByController)) {
            return isDelegateOfController(s, st.unit.unitRegistry, st.unit.unitId, msg.sender);
        }
        if (kind != uint8(AuthorizationKind.DefinitionController)) return false;
        try IAUFUnitRegistry(st.unit.unitRegistry).controllerOf(st.unit.unitId) returns (address controller) {
            return controller != address(0) && controller == msg.sender;
        } catch {
            return false;
        }
    }

    function _store(Close storage c, CloseInput calldata input, uint32 version, bool authorizationVerified) private {
        c.streamId = input.streamId;
        c.periodIndex = input.periodIndex;
        c.version = version;
        c.unitVersion = input.unitVersion;
        c.postingCount = input.postingCount;
        c.activity = input.activity;
        c.periodStart = input.periodStart;
        c.periodEnd = input.periodEnd;
        c.closedAt = uint64(block.timestamp);
        c.issuer = msg.sender;
        c.authorizationVerified = authorizationVerified;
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

    function review(RegistryState storage s, ReviewInput calldata input) external returns (bytes32 reviewId) {
        if (s.closes[input.closeHash].issuer == address(0)) revert UnknownClose(input.closeHash);
        if (input.kind == 0 || input.kind > uint8(ReviewKind.Dissent)) revert InvalidReviewKind(input.kind);
        if (input.conclusion == 0 || input.conclusion > uint8(ReviewConclusion.UnableToConclude)) {
            revert InvalidReviewConclusion(input.conclusion);
        }
        if (input.reportHash == bytes32(0)) revert ReportHashRequired();
        reviewId = keccak256(
            abi.encode(input.closeHash, msg.sender, input.kind, input.conclusion, input.scopeHash, input.reportHash)
        );
        if (s.reviews[reviewId].reviewer != address(0)) revert DuplicateReview(reviewId);
        s.reviews[reviewId] = Review({
            closeHash: input.closeHash,
            reviewer: msg.sender,
            kind: input.kind,
            conclusion: input.conclusion,
            reviewedAt: uint64(block.timestamp),
            scopeHash: input.scopeHash,
            reportHash: input.reportHash,
            reportURI: input.reportURI
        });
        s.reviewsOf[input.closeHash].push(reviewId);
        emit Reviewed(reviewId, input.closeHash, msg.sender, input.kind, input.conclusion);
    }

    // ---------------------------------------------------------------------------------------------
    // Shared
    // ---------------------------------------------------------------------------------------------

    /// @dev Section 4.2: a reporting grant is recorded under the controller that made it and counts only while that
    ///      account is the Unit's Definition Controller. A grant made by an earlier controller does not verify.
    function isDelegateOfController(RegistryState storage s, address unitRegistry, uint256 unitId, address account)
        internal
        view
        returns (bool)
    {
        try IAUFUnitRegistry(unitRegistry).controllerOf(unitId) returns (address controller) {
            return controller != address(0) && s.reportingDelegate[unitRegistry][unitId][controller][account];
        } catch {
            return false;
        }
    }

    function latest(RegistryState storage s, uint256 streamId, uint32 periodIndex) internal view returns (bytes32) {
        uint32 v = s.versionCount[streamId][periodIndex];
        return v == 0 ? bytes32(0) : s.closeAt[streamId][periodIndex][v];
    }

    /// @notice The Unit Registry must support ERC-8454 and the pinned version must carry the given boundary hash.
    function checkUnitBinding(address unitRegistry, uint256 unitId, uint32 version, bytes32 boundaryHash)
        public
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
