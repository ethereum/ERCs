// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

/// @title Registry of meeting methods and reported meeting outcomes
/// @notice Two kinds of fact are registered: how meetings are held (methods, meetings, terms) and what was
///         reported about them afterwards (reports, follow-ups). The registry holds no opinion about whether a
///         reported record is complete, whether minutes are accurate or whether anything was agreed.
/// @dev    All off-chain identifiers (methodId, meetingId, recordId, minutesId) are SHA-256 values. Keys are the
///         32-byte x-only public keys that sign meeting events; they are not Ethereum addresses.
interface ISwarmMeetingRegistry {
    /// What `standingUnder` does when standing reports under the same terms differ.
    enum Conflict {
        REFUSE, // name no report
        EARLIEST // name the earliest standing report
    }

    enum Standing {
        NONE, // no report stands under the terms
        ONE, // every standing report names the same meeting, record and minutes
        SEVERAL // standing reports differ
    }

    /// Facts read from a signed Notice.
    struct Meeting {
        bytes32 methodId;
        bytes32 convener; // key that signed the Notice
        uint64 claimedAt; // created_at of the Notice, as written by the convener
        uint64 registeredAt; // block time of registerMeeting; 0 = not registered
    }

    /// What a relying party states, before the fact, that it will take into account for one matter.
    struct Terms {
        bytes32 matter; // opaque; chosen by the relying party
        uint32 round;
        bytes32 methodId; // the only method accepted; must be registered
        bytes32[] conveners; // keys whose meetings are accepted
        uint32 maxMeetings; // how many meetings may be nominated
        uint64 nominateBy; // last block time for a nomination
        address[] reporters; // accounts whose reports are accepted
        uint64 reportBy; // last block time for a report
        Conflict onConflict;
    }

    /// What a reporter claims about a meeting.
    struct Report {
        bytes32 meetingId;
        bytes32 termsId; // 0 = not made under any terms
        bytes32 recordId; // the Record event
        bytes32 contentRoot; // from the Record
        bytes32 evidenceRoot; // from the Record
        uint32 listed; // number of events in the Record
        bytes32 minutesId; // 0 = none
        bytes32 corrects; // 0, or an earlier report of the same reporter on the same meeting and terms
        string uri; // where the bundle was available when the report was made
    }

    event MethodRegistered(bytes32 indexed methodId, address indexed by, bytes descriptor, string uri);
    event MeetingRegistered(
        bytes32 indexed meetingId, bytes32 indexed methodId, bytes32 indexed convener, uint64 claimedAt
    );
    event TermsDeclared(bytes32 indexed termsId, address indexed relyingParty, bytes32 indexed matter, Terms terms);
    event MeetingNominated(bytes32 indexed termsId, bytes32 indexed meetingId, uint256 position);
    event OutcomeReported(bytes32 indexed reportId, bytes32 indexed meetingId, address indexed reporter, Report report);
    event FollowUpLinked(
        bytes32 indexed reportId, bytes32 indexed subject, address indexed by, bytes32 relation, string target
    );

    // ----- how meetings are held -----

    /// @notice Registers a method. The descriptor is emitted, so that anyone can recover it by its identifier.
    /// @return methodId SHA-256 of `descriptor`.
    function registerMethod(bytes calldata descriptor, string calldata uri) external returns (bytes32 methodId);

    /// @notice Registers who convened a meeting under which method, after checking the Notice and its signature.
    /// @param notice the serialized Notice, that is the bytes whose SHA-256 is the meeting identifier
    /// @param r first half of the signature
    /// @param s second half of the signature
    function registerMeeting(bytes calldata notice, bytes32 r, bytes32 s) external returns (bytes32 meetingId);

    /// @notice Declares terms on behalf of the caller. Terms cannot be changed.
    function declareTerms(Terms calldata terms) external returns (bytes32 termsId);

    /// @notice Nominates a registered meeting whose Notice names the terms. Callable by anyone.
    /// @param tagOffset position of the `reliance` tag in `notice`
    function nominate(bytes32 termsId, bytes calldata notice, uint256 tagOffset) external;

    // ----- what was reported about them -----

    /// @notice Files a report in the name of the caller.
    function report(Report calldata r) external returns (bytes32 reportId);

    /// @notice States that `target` follows from `subject`, an event of the reported meeting. Emits an event only.
    function linkFollowUp(bytes32 reportId, bytes32 subject, bytes32 relation, string calldata target) external;

    // ----- reads -----

    /// @return block time of the first registration, 0 if there is none
    function methodRegisteredAt(bytes32 methodId) external view returns (uint64);

    function meetingOf(bytes32 meetingId) external view returns (Meeting memory);

    function termsOf(bytes32 termsId) external view returns (address relyingParty, Terms memory terms);

    function nominationsOf(bytes32 termsId) external view returns (bytes32[] memory meetingIds);

    function reportOf(bytes32 reportId)
        external
        view
        returns (address reporter, uint64 reportedAt, bytes32 correctedBy, Report memory r);

    /// @notice Which report stands under the terms. Says nothing about the content of the report.
    function standingUnder(bytes32 termsId) external view returns (Standing standing, bytes32 reportId);
}
