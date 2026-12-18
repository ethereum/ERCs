// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {StreamInput, Stream, CloseInput, Close, ReviewInput, Review} from "../ATBTypes.sol";

/// @title Agent Trial Balance registry interface (Tier A, Section 9)
/// @notice Keeps reporting streams bound to ERC-8454 Units, their period closes (one normal successor per
///         period, ordered revisions, originals retained) and third-party reviews of closes.
interface IATBRegistry {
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
    event IssuerChanged(uint256 indexed streamId, address indexed previousIssuer, address indexed newIssuer);
    /// @notice `controller` is the Definition Controller that made or withdrew the grant (Section 4.2).
    event ReportingGranted(address indexed unitRegistry, uint256 indexed unitId, address indexed account, address controller, bool allowed);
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

    /// @notice Opens a reporting stream for one version of a Unit. msg.sender becomes the issuer.
    function openStream(StreamInput calldata input) external returns (uint256 streamId);

    /// @notice Rotates the issuer. Closes already published keep the issuer that published them.
    function setIssuer(uint256 streamId, address newIssuer) external;

    /// @notice Grants or withdraws a reporting authorization for `account`. Only the Unit's Definition Controller.
    ///         The grant is recorded under the controller that makes it and counts only while that account controls
    ///         the Unit.
    function grantReporting(address unitRegistry, uint256 unitId, address account, bool allowed) external;

    /// @notice Publishes a close of a period, or a revision of an earlier close of the same period.
    function closePeriod(CloseInput calldata input) external returns (bytes32 closeHash);

    /// @notice Records a review of a close by msg.sender.
    function review(ReviewInput calldata input) external returns (bytes32 reviewId);

    function streamCount() external view returns (uint256);
    function streamOf(uint256 streamId) external view returns (Stream memory);
    /// @notice True when the Unit's current Definition Controller has granted `account` a reporting authorization.
    function isReportingDelegate(address unitRegistry, uint256 unitId, address account) external view returns (bool);
    function closeOf(bytes32 closeHash) external view returns (Close memory);
    /// @notice Close hash of the latest version of a period; zero when the period has no close.
    function latestClose(uint256 streamId, uint32 periodIndex) external view returns (bytes32);
    /// @notice Close hash of a given version of a period; zero when it does not exist.
    function closeAt(uint256 streamId, uint32 periodIndex, uint32 version) external view returns (bytes32);
    function versionCount(uint256 streamId, uint32 periodIndex) external view returns (uint32);
    /// @notice True when the close carries forward from a close that is no longer the latest version of its period.
    function isAffected(bytes32 closeHash) external view returns (bool);
    function reviewCount(bytes32 closeHash) external view returns (uint256);
    function reviewAt(bytes32 closeHash, uint256 index) external view returns (bytes32);
    function reviewOf(bytes32 reviewId) external view returns (Review memory);
}
