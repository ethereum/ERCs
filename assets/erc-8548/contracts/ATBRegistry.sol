// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {IATBRegistry} from "./interfaces/IATBRegistry.sol";
import {IAUFUnitRegistry} from "./interfaces/IAUFUnitRegistry.sol";
import {IERC165} from "./interfaces/IERC165.sol";
import {StreamInput, Stream, CloseInput, Close, ReviewInput, Review} from "./ATBTypes.sol";
import {ATBRegistryLogic, RegistryState} from "./libraries/ATBRegistryLogic.sol";
import "./ATBErrors.sol";

/// @title Agent Trial Balance registry (Tier A reference implementation)
/// @notice Authoritative record of reporting streams and their period closes. The registry enforces the
///         issuance authorization of each stream, the single normal successor of each period, the order of
///         revisions, the elapsed-period rule and the balance of the declared totals. It never rewrites a close.
///         The state-changing rules live in the linked library ATBRegistryLogic.
contract ATBRegistry is IATBRegistry, IERC165 {
    RegistryState private _s;

    function supportsInterface(bytes4 interfaceId) external pure override returns (bool) {
        return interfaceId == type(IATBRegistry).interfaceId || interfaceId == type(IERC165).interfaceId;
    }

    // ---------------------------------------------------------------------------------------------
    // State-changing functions
    // ---------------------------------------------------------------------------------------------

    function openStream(StreamInput calldata input) external override returns (uint256 streamId) {
        return ATBRegistryLogic.openStream(_s, input, address(this));
    }

    function setIssuer(uint256 streamId, address newIssuer) external override {
        Stream storage st = _stream(streamId);
        if (msg.sender != st.issuer) revert NotIssuer(msg.sender);
        if (newIssuer == address(0)) revert ZeroAddress();
        emit IssuerChanged(streamId, st.issuer, newIssuer);
        st.issuer = newIssuer;
    }

    function grantReporting(address unitRegistry, uint256 unitId, address account, bool allowed) external override {
        address controller = IAUFUnitRegistry(unitRegistry).controllerOf(unitId);
        if (controller == address(0) || controller != msg.sender) revert NotDefinitionController(msg.sender);
        _s.reportingDelegate[unitRegistry][unitId][controller][account] = allowed;
        emit ReportingGranted(unitRegistry, unitId, account, controller, allowed);
    }

    function closePeriod(CloseInput calldata input) external override returns (bytes32 closeHash) {
        return ATBRegistryLogic.closePeriod(_s, input);
    }

    function review(ReviewInput calldata input) external override returns (bytes32 reviewId) {
        return ATBRegistryLogic.review(_s, input);
    }

    /// @notice The close hash of Section 5.5 for the given input and version.
    function computeCloseHash(CloseInput calldata input, uint32 version) external pure returns (bytes32) {
        return ATBRegistryLogic.computeCloseHash(input, version);
    }

    // ---------------------------------------------------------------------------------------------
    // Views
    // ---------------------------------------------------------------------------------------------

    function streamCount() external view override returns (uint256) {
        return _s.streamCount;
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
        return ATBRegistryLogic.isDelegateOfController(_s, unitRegistry, unitId, account);
    }

    function closeOf(bytes32 closeHash) external view override returns (Close memory) {
        return _s.closes[closeHash];
    }

    function latestClose(uint256 streamId, uint32 periodIndex) public view override returns (bytes32) {
        return ATBRegistryLogic.latest(_s, streamId, periodIndex);
    }

    function closeAt(uint256 streamId, uint32 periodIndex, uint32 version) external view override returns (bytes32) {
        return _s.closeAt[streamId][periodIndex][version];
    }

    function versionCount(uint256 streamId, uint32 periodIndex) external view override returns (uint32) {
        return _s.versionCount[streamId][periodIndex];
    }

    function isAffected(bytes32 closeHash) external view override returns (bool) {
        Close storage c = _s.closes[closeHash];
        if (c.issuer == address(0)) revert UnknownClose(closeHash);
        if (c.periodIndex == 1) return false;
        return c.prevCloseHash != latestClose(c.streamId, c.periodIndex - 1);
    }

    function reviewCount(bytes32 closeHash) external view override returns (uint256) {
        return _s.reviewsOf[closeHash].length;
    }

    function reviewAt(bytes32 closeHash, uint256 index) external view override returns (bytes32) {
        return _s.reviewsOf[closeHash][index];
    }

    function reviewOf(bytes32 reviewId) external view override returns (Review memory) {
        return _s.reviews[reviewId];
    }

    function _stream(uint256 streamId) internal view returns (Stream storage st) {
        st = _s.streams[streamId];
        if (st.issuer == address(0)) revert UnknownStream(streamId);
    }
}
