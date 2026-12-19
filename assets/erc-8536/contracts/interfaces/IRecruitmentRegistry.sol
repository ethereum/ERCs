// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {STRTypes as T} from "../STRTypes.sol";

/// @title  IRecruitmentRegistry — the Swarm Task Recruitment kernel.
/// @notice The registry records calls, rounds and placements and executes only named transitions.
///         It never holds value (bonds live in an IBondModule) and never seats anyone itself (the
///         call's IPlacementSink does, and reports what the roster now says). Every delivered
///         placement is a receipt a third party can read back: for which task version, under
///         whose mandate, which account assented to which terms, who selected it under which rule,
///         and which seat — epoch, phase, method — it became.
interface IRecruitmentRegistry {
    // ------------------------------------------------------------------ events
    event MandateRegistered(bytes32 indexed mandateId, address indexed recruiter, address indexed target, uint256 id,
                            uint64 version, bytes32 taskHash, bytes32 scopeHash, uint64 until, address publisher);
    event MandateRevoked(bytes32 indexed mandateId, address by);
    event CallOpened(bytes32 indexed callId, address indexed recruiter, address indexed target, uint256 id, uint64 version,
                     bytes32 taskHash, T.Mandate mandate, bytes32 mandateId, address sink, bytes32 swarmId, bytes32 requirementHash);
    event CallRetired(bytes32 indexed callId, address by);
    event RoundOpened(bytes32 indexed roundId, bytes32 indexed callId, uint32 index, bytes32 policyHash, bytes32 termsHash,
                      T.Intake intake, T.SelectorKind selectorKind, address selector, uint32 phase);
    event Assented(bytes32 indexed placementId, bytes32 indexed roundId, address indexed account, bytes32 roleId,
                   bytes32 dataHash, bytes32 actionRoot, uint256 bid, bytes32 groupId, uint16 groupSize, uint64 expiresAt, bool signed);
    event Screened(bytes32 indexed placementId, T.Screen verdict, bytes32 reasonRef);
    event Withdrawn(bytes32 indexed placementId);
    event IntakeClosed(bytes32 indexed roundId, bytes32 poolRoot, uint32 poolSize, bytes32 inputsRoot);
    event Ranked(bytes32 indexed roundId, bytes32 rankRoot);
    event Selected(bytes32 indexed placementId, bytes32 indexed roundId, T.Selection selection, bytes32 ruleRef, address by);
    event SelectionClosed(bytes32 indexed roundId);
    event PlacementDelivered(bytes32 indexed placementId, bytes32 indexed callId, address indexed account, bytes32 roleId,
                             T.DeliveryKind kind, T.DeliveryMethod method, bytes32 swarmId, uint256 seatEpoch, uint32 phase,
                             bytes32 previous);
    event PlacementExpired(bytes32 indexed placementId);
    event TermsOffered(bytes32 indexed placementId, uint32 baseVersion, bytes32 termsHash, bytes32 actionRoot);
    event Reaffirmed(bytes32 indexed placementId, uint32 baseVersion, bytes32 previousTermsHash, bytes32 termsHash,
                     bytes32 actionRoot, uint32 termsVersion);
    event LapseReported(bytes32 indexed placementId, bytes32 dutyRef, bytes32 evidenceRef, address by);
    event LapseCured(bytes32 indexed placementId, bytes32 evidenceRef, address by);
    event RoundClosed(bytes32 indexed roundId, T.RoundOutcome outcome, uint32 delivered);

    // ------------------------------------------------------------------ mandate
    function mandateIdOf(T.TaskRef calldata task, address source, address recruiter, bytes32 scopeHash) external view returns (bytes32);
    function registerMandate(T.TaskRef calldata task, address source, address recruiter, bytes32 scopeHash, uint64 until)
        external returns (bytes32 mandateId);
    function revokeMandate(bytes32 mandateId) external;
    function getMandate(bytes32 mandateId) external view returns (T.Mandate_ memory);

    // ------------------------------------------------------------------ call
    function openCall(T.CallInput calldata input) external returns (bytes32 callId);
    function retireCall(bytes32 callId) external;
    function getCall(bytes32 callId) external view returns (T.Call memory);
    function requirementOf(bytes32 callId) external view returns (T.RoleQuota[] memory);
    /// Composition condition: for every requirement role, at least `min` delivered, not superseded
    /// placements of this call whose seat the sink still reports as held.
    function coverageMet(bytes32 callId) external view returns (bool met, bytes32[] memory missing);

    // ------------------------------------------------------------------ round
    function openRound(bytes32 callId, T.RoundInput calldata input) external returns (bytes32 roundId);
    function closeIntake(bytes32 roundId) external;      // BATCH: recruiter any time, anyone after assentUntil
    function closeSelection(bytes32 roundId) external;   // BATCH, ADDRESS selector: the selector
    function closeRound(bytes32 roundId) external;       // recruiter any time, anyone after deliverUntil
    function getRound(bytes32 roundId) external view returns (T.Round memory);
    function roleQuotasOf(bytes32 roundId) external view returns (T.RoleQuota[] memory);
    function placementsOf(bytes32 roundId) external view returns (bytes32[] memory);
    function deliveredOf(bytes32 callId) external view returns (bytes32[] memory);
    function deliveredInRole(bytes32 roundId, bytes32 roleId) external view returns (uint32);

    // ------------------------------------------------------------------ assent
    function placementIdOf(bytes32 roundId, address account) external pure returns (bytes32);
    function assent(T.AssentInput calldata input) external returns (bytes32 placementId);
    function assentBySig(T.AssentInput calldata input, address account, uint256 deadline, bytes calldata signature)
        external returns (bytes32 placementId);
    function assentDigest(T.AssentInput calldata input, address account, uint256 deadline) external view returns (bytes32);
    function nonces(address account) external view returns (uint256);
    function poolOf(bytes32 roundId) external view returns (bytes32[] memory);  // once frozen, the pool frozen at closeIntake
    function rescreen(bytes32 placementId) external;     // anyone: re-runs a DEFERRED screen
    function withdraw(bytes32 placementId) external;     // the account, before delivery, when revocable or after expiry
    function expire(bytes32 placementId) external;       // anyone, after the assent or the round's delivery window ran out

    // ------------------------------------------------------------------ selection
    function select(bytes32 roundId, bytes32[] calldata placementIds, T.Selection[] calldata selections, bytes32 ruleRef) external;
    function selectByModule(bytes32 roundId) external;   // BATCH + MODULE: anyone, once the pool is frozen

    // ------------------------------------------------------------------ delivery
    function deliver(bytes32 placementId) external;
    function deliverGroup(bytes32[] calldata placementIds) external;
    function deliverSubstitute(bytes32 placementId, bytes32 previousPlacementId) external;

    // ------------------------------------------------------------------ receipt
    function getPlacement(bytes32 placementId) external view returns (T.Placement memory);
    function charterSigOf(bytes32 placementId) external view returns (bytes32 charterHash, uint256 deadline, bytes memory sig);
    /// Whether `actionRef` is covered by the placement's current terms AND the sink still reports
    /// the seat as held by the account. `charterCurrent` is the sink's own acceptance signal.
    function authorizedFor(bytes32 placementId, bytes32 actionRef, bytes32[] calldata proof)
        external view returns (bool authorized, uint32 termsVersion, bool charterCurrent);
    function seatHeld(bytes32 placementId) external view returns (bool);
    function offerTerms(bytes32 placementId, uint32 baseVersion, bytes32 termsHash, bytes32 actionRoot) external; // recruiter
    function reaffirm(bytes32 placementId, uint32 baseVersion, bytes32 termsHash, bytes32 actionRoot) external;   // account
    function termsOfferOf(bytes32 placementId) external view returns (T.TermsOffer memory);

    // ------------------------------------------------------------------ response duty
    function reportLapse(bytes32 placementId, bytes32 dutyRef, bytes32 evidenceRef) external;
    function cureLapse(bytes32 placementId, bytes32 evidenceRef) external;
    function lapseStanding(bytes32 placementId) external view returns (bool);

    // ------------------------------------------------------------------ clock
    function clock() external view returns (uint48);
    function CLOCK_MODE() external view returns (string memory);
}
