// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {ITokyoWork, ITokyoWorkAdmission} from "./ITokyoWork.sol";

interface IERC20Min { function transfer(address, uint256) external returns (bool); function approve(address, uint256) external returns (bool); function balanceOf(address) external view returns (uint256); }

/// @title SplitWorker: a team that works a TokyoWork job as one worker and splits what it earns by fixed shares.
/// @notice DRAFT, local, unaudited. An optional extension in the sense that the market knows nothing about it: to the market this is a plain worker address. No owner, no admin, shares are fixed at deployment.
///         The bond is funded by the member who calls `accept` (they approve this contract for the token and it is pulled from them). Do NOT send the bond to this address: anything the team holds is shared by `distribute`, so a bond sent here would be handed to the other members. Whatever the market pays this address (reward plus the returned bond) is divided by `distribute`, which anyone can call.
///         Each member then pulls their own part with `withdraw`, so one member who cannot receive the token cannot block the others.
///         Every token movement is judged by the balance change, never by the token's answer. Not offered: `postSub` (a team's helper jobs would be paid from money the team has already assigned to members), a way to recover ETH or NFTs sent here by mistake, and a replacement for a member who lost their key; plan the shares and the keys before deployment.
contract SplitWorker {
    ITokyoWork public immutable market;           // the only market this team works in; fixed at deployment so no member can point the team's money at a fake market
    address[] public members;
    uint16[] public shares;                       // basis points, sum = 10_000
    mapping(address => bool) public isMember;                         // true only after the listed person has called `join`: nobody becomes a member without consent
    mapping(address => bool) public isListed;                         // named at deployment
    mapping(address => mapping(address => bool)) private _rescueVote; // target => member => agreed
    mapping(address => uint256) public rescueVotes;
    mapping(address => mapping(address => uint256)) public pending;   // member => token => amount
    uint256 public joinedCount;                                       // members who have called `join`
    mapping(address => uint256) public accounted;                     // token => amount already assigned to members

    event Allocated(address indexed token, uint256 amount);           // an allocation to members by share, not a payout
    event MemberPaid(address indexed token, address indexed member, address to, uint256 amount);
    event Joined(address indexed member);
    event RescueApproved(address indexed target, address indexed member);

    error NotMember();
    error BadShares();
    error NothingPending();
    error Failed();
    error Reentrant();
    error NotAllJoined();

    uint256 private _lock = 1;
    modifier nonReentrant() { if (_lock != 1) revert Reentrant(); _lock = 2; _; _lock = 1; }   // a token with a send hook must not re-enter `distribute` while a withdrawal is in flight

    constructor(ITokyoWork market_, address[] memory members_, uint16[] memory shares_) {
        market = market_;
        if (members_.length == 0 || members_.length != shares_.length || members_.length > 32) revert BadShares();
        uint256 sum;
        for (uint256 i; i < members_.length; i++) {
            if (members_[i] == address(0) || isListed[members_[i]] || shares_[i] == 0) revert BadShares();
            isListed[members_[i]] = true; sum += shares_[i];
        }
        if (sum != 10_000) revert BadShares();
        members = members_; shares = shares_;
    }

    /// @notice A person named in the team accepts being a member. The team can accept a job only after every listed member has joined (`NotAllJoined`), so every person with a share is a member for the arbiters' conflict exclusions. Until then they are not a member: the jury and panel exclusions only ever reflect a conflict the person accepted.
    function join() external {
        if (!isListed[msg.sender]) revert NotMember();
        if (isMember[msg.sender]) return;
        isMember[msg.sender] = true; joinedCount += 1; emit Joined(msg.sender);
    }

    modifier onlyMember() { if (!isMember[msg.sender]) revert NotMember(); _; }

    // the team acts through any member; the market sees this contract as the worker
    /// @dev The bond is pulled from the calling member (who must have approved this contract), never from the team's balance, and the market is approved for exactly that bond and then for nothing. The bond comes back to the team with the reward and is split by share.
    function accept(bytes32 id, uint256 agentId) external onlyMember nonReentrant {
        (address token, uint256 bond) = _fund(id);
        market.accept(id, agentId);
        _unfund(token, bond);
    }

    /// @notice As `accept`, but reverts if the job's reward is below `minReward` when the call lands (sections 2 and 9.1).
    function acceptAt(bytes32 id, uint256 agentId, uint256 minReward) external onlyMember nonReentrant {
        (address token, uint256 bond) = _fund(id);
        market.acceptAt(id, agentId, minReward);
        _unfund(token, bond);
    }

    /// @notice As `accept`, for a job that names an admitter: the voucher must be one the admitter signed for THIS contract as the worker.
    function acceptWithAdmission(bytes32 id, uint256 agentId, uint64 voucherDeadline, bytes calldata signature) external onlyMember nonReentrant {
        (address token, uint256 bond) = _fund(id);
        ITokyoWorkAdmission(address(market)).acceptWithAdmission(id, agentId, voucherDeadline, signature);
        _unfund(token, bond);
    }

    /// @notice Point at the content behind a delivery (kind 2). Emit-only, as on the market.
    function annotate(bytes32 id, uint8 kind, string calldata uri) external onlyMember { market.annotate(id, kind, uri); }

    /// @dev Pull the bond from the calling member, judged by the balance, and approve the market for exactly that bond.
    function _fund(bytes32 id) internal returns (address token, uint256 bond) {
        if (joinedCount != members.length) revert NotAllJoined();       // v0.7.1 (V7-C1): everyone who is paid a share has consented, so the conflict exclusions (which read isMember) see every interested person
        ITokyoWork.Job memory j = market.getJob(id);
        token = j.terms.token; bond = j.terms.bond;
        if (bond > 0) {
            uint256 b0 = _balance(token);
            (bool ok, bytes memory r) = token.call(abi.encodeWithSelector(0x23b872dd, msg.sender, address(this), bond));
            if (!ok || (r.length != 0 && !(r.length == 32 && abi.decode(r, (uint256)) == 1))) revert Failed();
            uint256 b1 = _balance(token);
            if (b1 < b0 || b1 - b0 != bond) revert Failed();            // a token that says true and moves less, or more, is refused
            _approve(token, bond);
        }
    }

    function _unfund(address token, uint256 bond) internal { if (bond > 0) _approve(token, 0); }

    function _balance(address token) internal view returns (uint256) {
        (bool ok, bytes memory r) = token.staticcall(abi.encodeWithSelector(0x70a08231, address(this)));
        if (!ok || r.length != 32) revert Failed();
        return abi.decode(r, (uint256));
    }
    /// @dev Low-level, so a token whose `approve` returns nothing (USDT style) works; a returned `false` reverts.
    function _approve(address token, uint256 amount) internal {
        (bool ok, bytes memory r) = token.call(abi.encodeWithSelector(0x095ea7b3, address(market), amount));
        if (!ok || (r.length != 0 && !(r.length == 32 && abi.decode(r, (uint256)) == 1))) revert Failed();
    }
    function deliver(bytes32 id, bytes32 deliverable) external onlyMember { market.deliver(id, deliverable); }
    function dispute(bytes32 id) external onlyMember { market.dispute(id); }

    /// @notice Pull any credit the market holds for this team (a payout that could not be sent directly).
    ///         `to` is the team itself, unless every member has approved another address with `approveRescue` (the way out if the token blocks the team contract).
    function claimCredit(address token, address to) external nonReentrant {
        if (to != address(this) && rescueVotes[to] != members.length) revert NotMember();
        market.withdraw(token, to);
    }
    function claimCredit(address token) external nonReentrant { market.withdraw(token, address(this)); }
    function approveRescue(address target) external onlyMember {
        if (_rescueVote[target][msg.sender]) return;
        _rescueVote[target][msg.sender] = true; rescueVotes[target] += 1; emit RescueApproved(target, msg.sender);
    }

    /// @notice Anyone: assign everything the team holds in `token` and has not yet assigned, by share. The last member takes the rounding remainder.
    function distribute(address token) external nonReentrant {
        uint256 bal = IERC20Min(token).balanceOf(address(this));
        if (bal <= accounted[token]) revert NothingPending();          // nothing new, or the balance fell below what is owed: a named error, not a panic
        uint256 amount = bal - accounted[token];
        uint256 n = members.length; uint256 given;
        for (uint256 i; i < n; i++) {
            uint256 part = i == n - 1 ? amount - given : (amount * shares[i]) / 10_000;
            given += part; pending[members[i]][token] += part;
        }
        accounted[token] += amount;
        emit Allocated(token, amount);
    }

    function withdraw(address token, address to) external nonReentrant {
        uint256 a = pending[msg.sender][token];
        if (a == 0) revert NothingPending();
        pending[msg.sender][token] = 0; accounted[token] -= a;
        uint256 b0 = _balance(token);
        (bool ok, bytes memory r) = token.call(abi.encodeWithSelector(0xa9059cbb, to, a));
        if (!ok || (r.length != 0 && !(r.length == 32 && abi.decode(r, (uint256)) == 1))) revert Failed();
        uint256 b1 = _balance(token);
        if (b0 < b1 || b0 - b1 != a) revert Failed();                   // judged by the balance: a token that says true and sends less leaves the member's share pending (the call reverts)
        emit MemberPaid(token, msg.sender, to, a);
    }
}
