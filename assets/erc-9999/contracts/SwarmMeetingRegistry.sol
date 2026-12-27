// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {ISwarmMeetingRegistry} from "./ISwarmMeetingRegistry.sol";
import {SwarmMeetingEvents} from "./SwarmMeetingEvents.sol";

/// @title Reference implementation of ISwarmMeetingRegistry
/// @notice Has no owner, no upgrade path and no fee. Any number of registries can exist side by side: meetings and
///         methods keep the same identifiers in all of them.
contract SwarmMeetingRegistry is ISwarmMeetingRegistry {
    using SwarmMeetingEvents for bytes;

    uint256 public constant MAX_CONVENERS = 16;
    uint256 public constant MAX_REPORTERS = 8;
    uint256 public constant MAX_MEETINGS = 8;
    uint32 private constant NOTICE = 9910;

    error EmptyDescriptor();
    error NotANotice();
    error BadSignature();
    error UnknownMethod(bytes32 methodId);
    error UnknownMeeting(bytes32 meetingId);
    error UnknownTerms(bytes32 termsId);
    error UnknownReport(bytes32 reportId);
    error InvalidTerms();
    error TermsNotNamed();
    error OutsideTerms();
    error IncompleteReport();
    error CannotCorrect(bytes32 reportId);
    error MustCorrect(bytes32 reportId);

    struct TermsEntry {
        address relyingParty;
        Terms terms;
        bytes32[] nominated;
        bytes32[] standing;
    }

    struct ReportEntry {
        address reporter;
        uint64 reportedAt;
        bytes32 correctedBy;
        Report report;
    }

    mapping(bytes32 => uint64) private _methods;
    mapping(bytes32 => Meeting) private _meetings;
    mapping(bytes32 => TermsEntry) private _terms;
    mapping(bytes32 => ReportEntry) private _reports;
    mapping(address => uint256) private _nonces;

    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == type(ISwarmMeetingRegistry).interfaceId || interfaceId == 0x01ffc9a7;
    }

    // ----- how meetings are held -----

    function registerMethod(bytes calldata descriptor, string calldata uri) external returns (bytes32 methodId) {
        if (descriptor.length == 0) revert EmptyDescriptor();
        methodId = sha256(descriptor);
        if (_methods[methodId] == 0) _methods[methodId] = uint64(block.timestamp);
        emit MethodRegistered(methodId, msg.sender, descriptor, uri);
    }

    function registerMeeting(bytes calldata notice, bytes32 r, bytes32 s) external returns (bytes32 meetingId) {
        SwarmMeetingEvents.Header memory h = notice.header();
        meetingId = h.id;
        if (_meetings[meetingId].registeredAt != 0) return meetingId;
        // the tag list begins with ["swarm-meeting","1","<methodId>"]
        uint256 at = h.tagsAt + 1;
        if (h.kind != NOTICE || notice.length < at + 88 || bytes22(notice[at:at + 22]) != '["swarm-meeting","1","') {
            revert NotANotice();
        }
        if (bytes2(notice[at + 86:at + 88]) != '"]') revert NotANotice();
        bytes32 methodId = notice.hex32(at + 22);
        if (!SwarmMeetingEvents.isSigned(h.key, meetingId, r, s)) revert BadSignature();
        _meetings[meetingId] = Meeting(methodId, h.key, h.createdAt, uint64(block.timestamp));
        emit MeetingRegistered(meetingId, methodId, h.key, h.createdAt);
    }

    function declareTerms(Terms calldata t) external returns (bytes32 termsId) {
        if (_methods[t.methodId] == 0) revert UnknownMethod(t.methodId);
        if (
            t.conveners.length == 0 || t.conveners.length > MAX_CONVENERS || t.reporters.length == 0
                || t.reporters.length > MAX_REPORTERS || t.maxMeetings == 0 || t.maxMeetings > MAX_MEETINGS
                || t.nominateBy < block.timestamp || t.reportBy < t.nominateBy
        ) revert InvalidTerms();
        termsId = _nextId();
        TermsEntry storage e = _terms[termsId];
        e.relyingParty = msg.sender;
        e.terms = t;
        emit TermsDeclared(termsId, msg.sender, t.matter, t);
    }

    function nominate(bytes32 termsId, bytes calldata notice, uint256 tagOffset) external {
        TermsEntry storage e = _existing(termsId);
        SwarmMeetingEvents.Header memory h = notice.header();
        Meeting storage m = _meetings[h.id];
        if (m.registeredAt == 0) revert UnknownMeeting(h.id);
        if (!notice.hasTag(h.tagsAt, tagOffset, relianceTag(termsId))) revert TermsNotNamed();
        if (
            block.timestamp > e.terms.nominateBy || m.methodId != e.terms.methodId
                || e.nominated.length >= e.terms.maxMeetings || _has(e.nominated, h.id)
                || !_has(e.terms.conveners, m.convener)
        ) revert OutsideTerms();
        e.nominated.push(h.id);
        emit MeetingNominated(termsId, h.id, e.nominated.length - 1);
    }

    /// @notice The tag by which a Notice names terms of this registry.
    function relianceTag(bytes32 termsId) public view returns (bytes memory) {
        return abi.encodePacked(
            '["reliance","eip155:',
            _decimal(block.chainid),
            ":0x",
            SwarmMeetingEvents.toHex(bytes20(address(this)), 20),
            '","',
            SwarmMeetingEvents.toHex(termsId, 32),
            '"]'
        );
    }

    // ----- what was reported about them -----

    function report(Report calldata r) external returns (bytes32 reportId) {
        if (
            r.meetingId == 0 || r.recordId == 0 || r.contentRoot == 0 || r.evidenceRoot == 0 || r.listed == 0
        ) revert IncompleteReport();

        if (r.termsId != 0) {
            TermsEntry storage e = _existing(r.termsId);
            bool accepted;
            for (uint256 i = 0; i < e.terms.reporters.length; ++i) {
                if (e.terms.reporters[i] == msg.sender) accepted = true;
            }
            if (!accepted || block.timestamp > e.terms.reportBy || !_has(e.nominated, r.meetingId)) {
                revert OutsideTerms();
            }
            for (uint256 i = 0; i < e.standing.length; ++i) {
                bytes32 id = e.standing[i];
                ReportEntry storage other = _reports[id];
                if (other.reporter == msg.sender && other.report.meetingId == r.meetingId && id != r.corrects) {
                    revert MustCorrect(id);
                }
            }
        }

        reportId = _nextId();
        if (r.corrects != 0) {
            ReportEntry storage old = _reports[r.corrects];
            if (
                old.reporter != msg.sender || old.correctedBy != 0 || old.report.meetingId != r.meetingId
                    || old.report.termsId != r.termsId
            ) revert CannotCorrect(r.corrects);
            old.correctedBy = reportId;
            if (r.termsId != 0) _remove(_terms[r.termsId].standing, r.corrects);
        }
        ReportEntry storage n = _reports[reportId];
        n.reporter = msg.sender;
        n.reportedAt = uint64(block.timestamp);
        n.report = r;
        if (r.termsId != 0) _terms[r.termsId].standing.push(reportId);
        emit OutcomeReported(reportId, r.meetingId, msg.sender, r);
    }

    function linkFollowUp(bytes32 reportId, bytes32 subject, bytes32 relation, string calldata target) external {
        if (_reports[reportId].reporter == address(0)) revert UnknownReport(reportId);
        emit FollowUpLinked(reportId, subject, msg.sender, relation, target);
    }

    // ----- reads -----

    function methodRegisteredAt(bytes32 methodId) external view returns (uint64) {
        return _methods[methodId];
    }

    function meetingOf(bytes32 meetingId) external view returns (Meeting memory) {
        return _meetings[meetingId];
    }

    function termsOf(bytes32 termsId) external view returns (address relyingParty, Terms memory terms) {
        TermsEntry storage e = _existing(termsId);
        return (e.relyingParty, e.terms);
    }

    function nominationsOf(bytes32 termsId) external view returns (bytes32[] memory) {
        return _existing(termsId).nominated;
    }

    function reportOf(bytes32 reportId) external view returns (address, uint64, bytes32, Report memory) {
        ReportEntry storage e = _reports[reportId];
        if (e.reporter == address(0)) revert UnknownReport(reportId);
        return (e.reporter, e.reportedAt, e.correctedBy, e.report);
    }

    function standingUnder(bytes32 termsId) external view returns (Standing, bytes32) {
        TermsEntry storage e = _existing(termsId);
        uint256 n = e.standing.length;
        if (n == 0) return (Standing.NONE, 0);
        // reports are appended in order of filing and removal keeps the order, so the first one is the earliest
        bytes32 first = e.standing[0];
        for (uint256 i = 1; i < n; ++i) {
            if (!_same(_reports[first].report, _reports[e.standing[i]].report)) {
                return (Standing.SEVERAL, e.terms.onConflict == Conflict.EARLIEST ? first : bytes32(0));
            }
        }
        return (Standing.ONE, first);
    }

    // ----- helpers -----

    function _existing(bytes32 termsId) private view returns (TermsEntry storage e) {
        e = _terms[termsId];
        if (e.relyingParty == address(0)) revert UnknownTerms(termsId);
    }

    function _nextId() private returns (bytes32) {
        return keccak256(abi.encode(block.chainid, address(this), msg.sender, _nonces[msg.sender]++));
    }

    function _same(Report storage a, Report storage b) private view returns (bool) {
        return a.meetingId == b.meetingId && a.recordId == b.recordId && a.contentRoot == b.contentRoot
            && a.evidenceRoot == b.evidenceRoot && a.listed == b.listed && a.minutesId == b.minutesId;
    }

    function _has(bytes32[] storage list, bytes32 x) private view returns (bool) {
        for (uint256 i = 0; i < list.length; ++i) {
            if (list[i] == x) return true;
        }
        return false;
    }

    function _remove(bytes32[] storage list, bytes32 x) private {
        uint256 kept;
        uint256 n = list.length;
        for (uint256 i = 0; i < n; ++i) {
            if (list[i] == x) continue;
            if (kept != i) list[kept] = list[i];
            ++kept;
        }
        while (list.length > kept) list.pop();
    }

    function _decimal(uint256 v) private pure returns (bytes memory out) {
        uint256 digits = 1;
        for (uint256 x = v; x >= 10; x /= 10) ++digits;
        out = new bytes(digits);
        while (digits > 0) {
            out[--digits] = bytes1(uint8(48 + v % 10));
            v /= 10;
        }
    }
}
