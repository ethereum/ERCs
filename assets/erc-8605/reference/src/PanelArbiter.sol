// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {ITokyoWork, ITokyoWorkPanel} from "./ITokyoWork.sol";

/// @title PanelArbiter: a BINDING panel. A fixed set of members vote on a disputed job; when `threshold` agree the panel calls `resolve` on the market.
/// @notice Threshold rule: strictly more than half of the members (`threshold > members/2`), so 1-of-3 and 2-of-4 cannot be deployed. Members are listed on chain (`members()`), so anyone can read who sits on the panel. A vote after the ruling window is refused, so the tally can never end up with votes the market would not accept. Reference only. An ADVISORY panel is the same thing with a single arbiter address that merely reads the panel's votes (see PanelVote events) before it rules.
contract PanelArbiter is ITokyoWorkPanel {
    ITokyoWork public immutable market;
    uint256 public immutable threshold;
    mapping(address => bool) public isMember;
    address[] private _members;
    mapping(bytes32 => mapping(address => bool)) public voted;
    mapping(bytes32 => uint256) public yes;
    mapping(bytes32 => uint256) public no;

    error NotMember(); error AlreadyVoted(); error NotMyDispute(); error Closed();
    error BadThreshold(); error BadMembers();

    constructor(ITokyoWork market_, address[] memory members, uint256 threshold_) {
        if (threshold_ <= members.length / 2 || threshold_ > members.length) revert BadThreshold();
        market = market_; threshold = threshold_;
        for (uint256 i; i < members.length; i++) {
            address m = members[i];
            if (isMember[m] || m == address(0) || m == address(market_) || m == address(this)) revert BadMembers();   // a member that can never vote would make the threshold harder to reach
            isMember[m] = true; _members.push(m);
        }
    }

    /// @notice Everyone who sits on the panel, in the order given at deployment.
    function members() external view returns (address[] memory) { return _members; }

    /// @dev Optional convention shared with the market: a worker that is a team contract exposes `isMember(address)`. Gas-capped, never reverts.
    function _isMemberOf(address group, address who) internal view returns (bool yes) {
        if (group.code.length == 0) return false;
        (bool sOk, bytes memory sR) = group.staticcall{gas: 30_000}(abi.encodeWithSelector(0xa230c524, address(uint160(uint256(keccak256("TWP.sentinel"))))));
        if (sOk && sR.length == 32 && abi.decode(sR, (uint256)) == 1) return false;   // a contract that claims everyone is a member is not a team: its claim is ignored, so it cannot lock the panel out
        (bool ok, bytes memory r) = group.staticcall{gas: 30_000}(abi.encodeWithSelector(0xa230c524, who));
        return ok && r.length == 32 && abi.decode(r, (uint256)) == 1;
    }

    function vote(bytes32 id, bool workerWins) external {
        if (!isMember[msg.sender]) revert NotMember();
        ITokyoWork.Job memory j = market.getJob(id);
        if (j.terms.arbiter != address(this) || msg.sender == j.poster || msg.sender == j.worker) revert NotMyDispute();
        if (j.status != ITokyoWork.Status.Disputed) revert Closed();
        if (block.timestamp >= uint256(j.stateAt) + j.terms.rulingWindow) revert Closed();   // after the window the market only accepts the lapse rule, so a late vote would be recorded but could never count
        if (_isMemberOf(j.worker, msg.sender) || _isMemberOf(j.poster, msg.sender)) revert NotMyDispute();   // a member of a team on either side may not rule on their own team
        if (voted[id][msg.sender]) revert AlreadyVoted();
        voted[id][msg.sender] = true;
        emit PanelVote(id, msg.sender, workerWins);
        if (workerWins) { if (++yes[id] >= threshold) { emit PanelAdvice(id, 10_000, bytes32(0)); market.resolve(id, 10_000); } }
        else { if (++no[id] >= threshold) { emit PanelAdvice(id, 0, bytes32(0)); market.resolve(id, 0); } }
    }
}
