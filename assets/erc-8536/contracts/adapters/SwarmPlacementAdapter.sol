// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {STRTypes as T} from "../STRTypes.sol";
import {IPlacementSink} from "../interfaces/IPlacementSink.sol";
import {ISwarmKernel as K} from "../vendored/ISwarmKernel.sol";

/// @title  SwarmPlacementAdapter — IPlacementSink over a swarm registry.
/// @notice The adapter is the ADMIT authority of the swarms it serves and delivers placements for
///         the recruitment registry it was deployed for. One adapter may serve many swarms and many
///         public calls, so a swarm authorizes it per (call, phase, role): a call that merely names
///         a swarm as its sink gets no seat in it. Authorization is given by the swarm's AMEND
///         authority, or by its initiator while it is still forming.
///
///         A delivery is complete only when the registry reports the account ACTIVE in the role:
///         the adapter performs the authority side (`admit` or `substitute`) and, when the assent
///         carried the account's signed charter acceptance, the member side (`joinBySig`) in the
///         same transaction; otherwise the account must have applied already. An account that
///         already holds the seat is reported as an incumbent and nothing is admitted.
contract SwarmPlacementAdapter is IPlacementSink {
    error SPA_NotKernel();
    error SPA_NotSwarmAuthority();
    error SPA_NotAuthorizedForCall();
    error SPA_WrongPhase();
    error SPA_SwarmNotOpen();
    error SPA_RoleMismatch();
    error SPA_NotActiveAfter();
    error SPA_Suspended();
    error SPA_PreviousNotSeated();

    event CallAuthorized(bytes32 indexed swarmId, bytes32 indexed callId, uint32 phase, bytes32 roleId, bool authorized, address by);

    address public immutable kernel;   // the recruitment registry
    K public immutable swarms;

    /// swarmId => callId => phase => roleId => authorized
    mapping(bytes32 => mapping(bytes32 => mapping(uint32 => mapping(bytes32 => bool)))) public authorized;

    constructor(address kernel_, K swarms_) {
        kernel = kernel_;
        swarms = swarms_;
    }

    // ------------------------------------------------------------------ authorization

    function setCallAuthorization(bytes32 swarmId, bytes32 callId, uint32 phase, bytes32[] calldata roleIds, bool on) external {
        K.Swarm memory s = swarms.getSwarm(swarmId);
        bool ok = swarms.isAuthorized(swarmId, K.DecisionPoint.AMEND, msg.sender)
            || (s.state == K.LifecycleState.FORMING && s.initiator == msg.sender);
        if (!ok) revert SPA_NotSwarmAuthority();
        for (uint256 i = 0; i < roleIds.length; i++) {
            authorized[swarmId][callId][phase][roleIds[i]] = on;
            emit CallAuthorized(swarmId, callId, phase, roleIds[i], on, msg.sender);
        }
    }

    // ------------------------------------------------------------------ sink

    function place(Placing calldata p) external returns (T.DeliveryKind kind, uint256 seatEpoch) {
        _gate(p);
        (K.MemberStatus st,) = swarms.memberStatus(p.swarmId, p.account);
        if (st == K.MemberStatus.ACTIVE) {
            K.Member memory m = swarms.getMember(p.swarmId, p.account);
            if (m.roleId != p.roleId) revert SPA_RoleMismatch();
            return (T.DeliveryKind.INCUMBENT, swarms.seatEpochOf(p.swarmId, p.account));
        }
        if (st == K.MemberStatus.SUSPENDED) revert SPA_Suspended();
        swarms.admit(p.swarmId, p.account, p.roleId);
        if (p.charterHash != bytes32(0)) {
            swarms.joinBySig(p.swarmId, p.account, p.roleId, p.charterHash, p.charterDeadline, p.charterSig);
        }
        _requireActive(p.swarmId, p.account, p.roleId);
        return (T.DeliveryKind.SEATED, swarms.seatEpochOf(p.swarmId, p.account));
    }

    function substitute(Placing calldata p) external returns (uint256 seatEpoch) {
        _gate(p);
        (K.MemberStatus st,) = swarms.memberStatus(p.swarmId, p.previous);
        if (st != K.MemberStatus.ACTIVE && st != K.MemberStatus.SUSPENDED) revert SPA_PreviousNotSeated();
        swarms.substitute(p.swarmId, p.previous, p.account);
        if (p.charterHash != bytes32(0)) {
            swarms.joinBySig(p.swarmId, p.account, p.roleId, p.charterHash, p.charterDeadline, p.charterSig);
        }
        _requireActive(p.swarmId, p.account, p.roleId);
        return swarms.seatEpochOf(p.swarmId, p.account);
    }

    function seatHeld(bytes32 swarmId, address account, bytes32 roleId, uint256 seatEpoch) external view returns (bool) {
        (K.MemberStatus st,) = swarms.memberStatus(swarmId, account);
        if (st != K.MemberStatus.ACTIVE) return false;
        K.Member memory m = swarms.getMember(swarmId, account);
        return m.roleId == roleId && swarms.seatEpochOf(swarmId, account) == seatEpoch;
    }

    function acceptanceCurrent(bytes32 swarmId, address account) external view returns (bool) {
        (K.MemberStatus st,) = swarms.memberStatus(swarmId, account);
        if (st != K.MemberStatus.ACTIVE) return false;
        (,, uint32 commitment) = swarms.acceptedCharterOf(swarmId, account);
        return commitment == swarms.getSwarm(swarmId).commitmentVersion;
    }

    function rosterGone(bytes32 swarmId) external view returns (bool) {
        return swarms.getSwarm(swarmId).state == K.LifecycleState.DISSOLVED;
    }

    function supportsInterface(bytes4 id) external pure returns (bool) {
        return id == type(IPlacementSink).interfaceId || id == 0x01ffc9a7;
    }

    // ------------------------------------------------------------------ internals

    function _gate(Placing calldata p) private view {
        if (msg.sender != kernel) revert SPA_NotKernel();
        if (!authorized[p.swarmId][p.callId][p.phase][p.roleId]) revert SPA_NotAuthorizedForCall();
        K.Swarm memory s = swarms.getSwarm(p.swarmId);
        if (s.state != K.LifecycleState.FORMING && s.state != K.LifecycleState.ACTIVE) revert SPA_SwarmNotOpen();
        if (s.phase != p.phase) revert SPA_WrongPhase();
    }

    function _requireActive(bytes32 swarmId, address account, bytes32 roleId) private view {
        (K.MemberStatus st,) = swarms.memberStatus(swarmId, account);
        if (st != K.MemberStatus.ACTIVE) revert SPA_NotActiveAfter();
        if (swarms.getMember(swarmId, account).roleId != roleId) revert SPA_RoleMismatch();
    }
}
