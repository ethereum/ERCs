// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {STRTypes as T} from "../STRTypes.sol";

/// @title  IPlacementSink — the roster side of a delivery.
/// @notice A sink turns a deliverable placement into a seat in an organization it is authorized
///         to act on, and answers, afterwards, whether that seat is still held. The reference sink
///         is an adapter holding the ADMIT authority of a swarm registry; another sink may front a
///         multisig or a membership contract, provided it can prove the same four things: the
///         account's own acceptance, the role, the seat's epoch and the current hold.
interface IPlacementSink {
    struct Placing {
        bytes32 callId;
        bytes32 placementId;
        bytes32 swarmId;
        address account;
        bytes32 roleId;
        uint32  phase;           // the phase the round seats into; the sink MUST refuse another phase
        address previous;        // SUBSTITUTE: the account being replaced; otherwise zero
        bytes32 charterHash;     // the account's sink-side acceptance carried with the assent (zero = none carried)
        uint256 charterDeadline;
        bytes   charterSig;
    }

    /// Seats the account (or recognizes it as an incumbent of the same role) and returns what the
    /// roster now says. MUST revert unless the account holds an active seat in `roleId` afterwards.
    /// MUST revert when the sink is not authorized for (`callId`, `swarmId`, `phase`, `roleId`).
    function place(Placing calldata p) external returns (T.DeliveryKind kind, uint256 seatEpoch);

    /// Replaces `previous` by the account in the same seat and role; same post-condition as `place`.
    function substitute(Placing calldata p) external returns (uint256 seatEpoch);

    /// Whether `account` holds an active seat in `roleId` of `swarmId` with the given epoch.
    function seatHeld(bytes32 swarmId, address account, bytes32 roleId, uint256 seatEpoch) external view returns (bool);

    /// The sink's own acceptance signal for the account (for a swarm: accepted the current commitment version).
    function acceptanceCurrent(bytes32 swarmId, address account) external view returns (bool);

    /// Whether the roster is gone for good (a dissolved swarm); lets anyone retire the call.
    function rosterGone(bytes32 swarmId) external view returns (bool);

    function supportsInterface(bytes4 interfaceId) external view returns (bool);
}
