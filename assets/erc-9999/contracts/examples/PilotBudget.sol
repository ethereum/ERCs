// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {ISwarmMeetingRegistry} from "../ISwarmMeetingRegistry.sol";
import {SwarmMeetingEvents} from "../SwarmMeetingEvents.sol";

/// @title Example of a contract that relies on a meeting
/// @notice The owner of a budget spends it only on proposals that enough of its advisors support. The contract states
///         in advance which meetings it takes into account and whose report it accepts. It does not take the report
///         for a result: anyone shows it the signed answers of the advisors, and it checks each of them. What support
///         means for the budget is the rule of this contract. The meeting itself authorizes nothing.
/// @dev    An example, not audited. Nobody can show a contract that there is no contrary answer. It therefore waits,
///         so that others have time to show one.
contract PilotBudget {
    using SwarmMeetingEvents for bytes;

    uint256 public constant WINDOW = 1 days;
    uint32 private constant RESPONSE = 9914;

    ISwarmMeetingRegistry public immutable registry;
    address public immutable owner;
    uint256 public immutable quorum;
    bytes32 public immutable termsId;

    enum Shown {
        NOTHING,
        SUPPORT,
        OTHERWISE
    }

    /// A Response, its signature, where the position stands in it, and the proof that the reported Record lists it.
    struct Answer {
        bytes response;
        bytes32 r;
        bytes32 s;
        uint256 tagOffset;
        uint256 index;
        bytes32[] path;
    }

    mapping(bytes32 => bool) public isAdvisor;
    mapping(bytes32 => mapping(bytes32 => Shown)) public shown; // question => advisor
    mapping(bytes32 => uint256) public supporters; // question

    event AnswerShown(bytes32 indexed question, bytes32 indexed advisor, SwarmMeetingEvents.Position position);
    event Spent(bytes32 indexed question, address indexed to, uint256 amount);

    error NoSingleReport();
    error NotAnAnswer();
    error BadSignature();
    error NotListed();
    error NotYet();
    error NotTheOwner();
    error TransferFailed();

    constructor(
        ISwarmMeetingRegistry registry_,
        bytes32[] memory advisors,
        uint256 quorum_,
        ISwarmMeetingRegistry.Terms memory terms
    ) payable {
        registry = registry_;
        owner = msg.sender;
        quorum = quorum_;
        for (uint256 i = 0; i < advisors.length; ++i) {
            isAdvisor[advisors[i]] = true;
        }
        termsId = registry_.declareTerms(terms);
    }

    /// @notice One text, one scope and one report make one question. If the report is corrected, it starts anew.
    function questionOf(bytes32 reportId, bytes32 item, bytes32 scope) public pure returns (bytes32) {
        return keccak256(abi.encode(reportId, item, scope));
    }

    /// @notice Shows the contract an answer of an advisor. An advisor with two different answers does not count.
    function show(bytes32 item, bytes32 scope, SwarmMeetingEvents.Position position, Answer calldata a) external {
        (bytes32 reportId, ISwarmMeetingRegistry.Report memory r,) = _standing();
        SwarmMeetingEvents.Header memory h = a.response.header();
        if (
            h.kind != RESPONSE || !isAdvisor[h.key]
                || !a.response.hasTag(h.tagsAt, a.tagOffset, SwarmMeetingEvents.positionTag(item, position, scope))
        ) revert NotAnAnswer();
        if (!SwarmMeetingEvents.isSigned(h.key, h.id, a.r, a.s)) revert BadSignature();
        if (!SwarmMeetingEvents.isListed(r.evidenceRoot, abi.encodePacked(h.id, a.r, a.s), a.index, r.listed, a.path)) {
            revert NotListed();
        }

        bytes32 question = questionOf(reportId, item, scope);
        Shown before = shown[question][h.key];
        if (position != SwarmMeetingEvents.Position.SUPPORT) {
            if (before == Shown.SUPPORT) --supporters[question];
            shown[question][h.key] = Shown.OTHERWISE;
        } else if (before == Shown.NOTHING) {
            shown[question][h.key] = Shown.SUPPORT;
            ++supporters[question];
        }
        emit AnswerShown(question, h.key, position);
    }

    /// @notice Spends from the budget on a proposal with enough support.
    function spend(bytes32 item, bytes32 scope, address payable to, uint256 amount) external {
        if (msg.sender != owner) revert NotTheOwner();
        (bytes32 reportId,, uint64 reportedAt) = _standing();
        bytes32 question = questionOf(reportId, item, scope);
        if (supporters[question] < quorum || block.timestamp <= reportedAt + WINDOW) revert NotYet();
        emit Spent(question, to, amount);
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
