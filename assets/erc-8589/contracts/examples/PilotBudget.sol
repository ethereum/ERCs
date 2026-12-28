// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {ISwarmMeetingRegistry} from "../ISwarmMeetingRegistry.sol";
import {SwarmMeetingEvents} from "../SwarmMeetingEvents.sol";

/// @title Example of a contract that relies on a meeting
/// @notice A budget pays for proposals that enough of its advisors support: what the proposal says, to whom it says,
///         and once. The contract states in advance which meetings it takes into account and whose report it accepts.
///         It does not take the report for a result: anyone shows it the signed answers of the advisors, and it checks
///         each of them. What support means for the budget is the rule of this contract. The meeting itself authorizes
///         nothing.
/// @dev    An example, not audited. Support counts only if the reported Record lists it. Any other answer needs no
///         report: its signature is enough, so nobody can keep it out by leaving it out of the Record, and an advisor
///         can change its mind until the money is spent. This is stricter than a method under which positions are
///         final: a Reading can still count support that this contract no longer counts. Nobody can show a contract
///         that there is no contrary answer. It therefore waits, so that others have time to show one.
contract PilotBudget {
    using SwarmMeetingEvents for bytes;

    uint32 private constant RESPONSE = 9914;

    ISwarmMeetingRegistry public immutable registry;
    address public immutable owner;
    uint256 public immutable quorum;
    uint256 public immutable window; // seconds between the report and the earliest payment
    bytes32 public immutable termsId;

    /// A Response, its signature, where the position stands in it, and the proof that the reported Record lists it.
    /// The last two are read for support only.
    struct Answer {
        bytes response;
        bytes32 r;
        bytes32 s;
        uint256 tagOffset;
        uint256 index;
        bytes32[] path;
    }

    bytes32[] private _advisors;
    mapping(bytes32 => bool) public isAdvisor;
    mapping(bytes32 => mapping(bytes32 => bool)) private _support; // report, proposal and scope => advisor
    mapping(bytes32 => mapping(bytes32 => bool)) private _otherwise; // proposal and scope => advisor
    mapping(bytes32 => bool) public isPaid; // proposal

    event AnswerShown(
        bytes32 indexed proposal, bytes32 indexed scope, bytes32 indexed advisor, SwarmMeetingEvents.Position position
    );
    event Paid(bytes32 indexed proposal, address indexed to, uint256 amount);

    error NoSingleReport();
    error NotAnAnswer();
    error BadSignature();
    error NotListed();
    error NotInTheProposal();
    error AlreadyPaid();
    error NotYet();
    error NotTheOwner();
    error TransferFailed();

    constructor(
        ISwarmMeetingRegistry registry_,
        bytes32[] memory advisors,
        uint256 quorum_,
        uint256 window_,
        ISwarmMeetingRegistry.Terms memory terms
    ) payable {
        registry = registry_;
        owner = msg.sender;
        quorum = quorum_;
        window = window_;
        for (uint256 i = 0; i < advisors.length; ++i) {
            if (isAdvisor[advisors[i]]) continue; // whoever is named twice still counts once
            isAdvisor[advisors[i]] = true;
            _advisors.push(advisors[i]);
        }
        termsId = registry_.declareTerms(terms);
    }

    /// @notice Shows the contract an answer of an advisor. Support belongs to the report whose Record lists it, and has
    ///         to be shown again if that report is corrected. Any other answer stays, whatever is reported.
    function show(bytes32 proposal, bytes32 scope, SwarmMeetingEvents.Position position, Answer calldata a) external {
        SwarmMeetingEvents.Header memory h = a.response.header();
        if (
            h.kind != RESPONSE || !isAdvisor[h.key]
                || !a.response.hasTag(h.tagsAt, a.tagOffset, SwarmMeetingEvents.positionTag(proposal, position, scope))
        ) revert NotAnAnswer();
        if (!SwarmMeetingEvents.isSigned(h.key, h.id, a.r, a.s)) revert BadSignature();
        if (position == SwarmMeetingEvents.Position.SUPPORT) {
            (bytes32 reportId, ISwarmMeetingRegistry.Report memory r,) = _standing();
            bytes memory leaf = abi.encodePacked(h.id, a.r, a.s);
            if (!SwarmMeetingEvents.isListed(r.evidenceRoot, leaf, a.index, r.listed, a.path)) revert NotListed();
            _support[keccak256(abi.encode(reportId, proposal, scope))][h.key] = true;
        } else {
            _otherwise[keccak256(abi.encode(proposal, scope))][h.key] = true;
        }
        emit AnswerShown(proposal, scope, h.key, position);
    }

    /// @notice How many advisors have been shown to support the proposal under this report, and to have given no other
    ///         answer on it.
    function supporters(bytes32 reportId, bytes32 proposal, bytes32 scope) public view returns (uint256 n) {
        bytes32 reported = keccak256(abi.encode(reportId, proposal, scope));
        bytes32 asked = keccak256(abi.encode(proposal, scope));
        for (uint256 i = 0; i < _advisors.length; ++i) {
            if (_support[reported][_advisors[i]] && !_otherwise[asked][_advisors[i]]) ++n;
        }
    }

    /// @notice The tag by which a proposal asks this budget for a payment, with addresses in lowercase digits.
    function payTag(address to, uint256 amount) public view returns (bytes memory) {
        return abi.encodePacked(
            '["pay","eip155:',
            SwarmMeetingEvents.toDecimal(block.chainid),
            ":0x",
            SwarmMeetingEvents.toHex(bytes20(address(this)), 20),
            '","0x',
            SwarmMeetingEvents.toHex(bytes20(to), 20),
            '","',
            SwarmMeetingEvents.toDecimal(amount),
            '"]'
        );
    }

    /// @notice Pays for a proposal with enough support. `proposal` is the serialized event that the advisors answered.
    function spend(bytes calldata proposal, uint256 tagOffset, bytes32 scope, address payable to, uint256 amount)
        external
    {
        if (msg.sender != owner) revert NotTheOwner();
        SwarmMeetingEvents.Header memory h = proposal.header();
        if (!proposal.hasTag(h.tagsAt, tagOffset, payTag(to, amount))) revert NotInTheProposal();
        if (isPaid[h.id]) revert AlreadyPaid();
        (bytes32 reportId,, uint64 reportedAt) = _standing();
        if (supporters(reportId, h.id, scope) < quorum || block.timestamp <= reportedAt + window) revert NotYet();
        isPaid[h.id] = true;
        emit Paid(h.id, to, amount);
        (bool ok,) = to.call{value: amount}("");
        if (!ok) revert TransferFailed();
    }

    function _standing()
        private
        view
        returns (bytes32 reportId, ISwarmMeetingRegistry.Report memory r, uint64 reportedAt)
    {
        (, reportId) = registry.standingUnder(termsId);
        if (reportId == 0) revert NoSingleReport();
        (, reportedAt,, r) = registry.reportOf(reportId);
    }
}
