// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {ADRFTypes as T} from "../ADRFTypes.sol";
import {IADRFEvidenceRule} from "../interfaces/IADRFEvidenceRule.sol";
import {IADRFDisputeRegistry} from "../interfaces/IADRFDisputeRegistry.sol";

/// @title  AttestorQuorumRule — EVIDENCED method: an external fact accepted on k-of-n attestations
/// @notice A panel of attestors (registered with its threshold; the panel id is the method parameter) attests
///         TRUE or FALSE to a sub-question of a case of the dispute registry the rule is built for. The fact is
///         accepted when k attestors agree; the finding carries SUPPORT_SIGNED | SUPPORT_EVIDENCED: the fact was
///         accepted on the stated attestations and the trust assumption that the panel is honest, nothing more.
///         Evidence integrity (what was attested) and availability (what the attestors saw) are the panel's
///         business, not the kernel's.
///
///         The answer does not depend on who asks for it or when. A panel is a strict majority (2k > n, no
///         attestor twice), so a quorum for one value excludes a quorum for the other. Attestations are counted
///         per round of the case and accepted only while that round's evidence window is open; an attestor may
///         revise its attestation until a quorum forms, after which the round takes no further attestation. The
///         answer of a round is therefore the first quorum the panel forms inside the window, final as soon as it
///         exists, or UNDETERMINED, which the registry records only once the window has closed. A review opens a
///         new round with a fresh tally.
///
///         The counts of a round are kept as attestations arrive, so an evaluation reads the same few storage
///         slots whatever the size of the panel: its cost with every slot cold stays far below the gas allowance
///         of the registry's read at expiry, and a caller who warms state before an expiry cannot change the
///         answer.
contract AttestorQuorumRule is IADRFEvidenceRule {
    struct Panel { address[] attestors; uint32 k; }
    struct Tally { uint32 yes; uint32 no; }

    IADRFDisputeRegistry public immutable registry;
    mapping(bytes32 => Panel) private _panels;
    mapping(bytes32 => mapping(address => bool)) private _members;          // panelId => attestor => member
    mapping(bytes32 => mapping(address => T.Value)) private _attestations; // keccak(caseId, sq, round) => attestor => value
    mapping(bytes32 => Tally) private _tallies;                            // keccak(panelId, caseId, sq, round) => counts

    event PanelRegistered(bytes32 indexed panelId, uint32 k, address[] attestors);
    event Attested(bytes32 indexed caseId, uint32 indexed subQuestion, address indexed attestor, uint32 round, T.Value value);

    error Rule_BadPanel();
    error Rule_NotAttestor(address account);
    error Rule_BadValue();
    error Rule_NotBound(bytes32 caseId, uint32 subQuestion);
    error Rule_WindowClosed(bytes32 caseId, uint64 evidenceCloseAt);
    error Rule_QuorumReached(bytes32 caseId, uint32 subQuestion, uint32 round);

    constructor(IADRFDisputeRegistry registry_) {
        registry = registry_;
    }

    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == 0x01ffc9a7 || interfaceId == type(IADRFEvidenceRule).interfaceId;
    }

    /// A panel must be a strict majority of distinct, non-zero attestors.
    function registerPanel(address[] calldata attestors, uint32 k) external returns (bytes32 panelId) {
        uint256 n = attestors.length;
        if (n == 0 || k == 0 || k > n || 2 * uint256(k) <= n) revert Rule_BadPanel();
        panelId = keccak256(abi.encode(attestors, k));
        if (_panels[panelId].k != 0) return panelId;
        for (uint256 i = 0; i < n; i++) {
            address a = attestors[i];
            if (a == address(0) || _members[panelId][a]) revert Rule_BadPanel();
            _members[panelId][a] = true;
            _panels[panelId].attestors.push(a);
        }
        _panels[panelId].k = k;
        emit PanelRegistered(panelId, k, attestors);
    }

    function panelOf(bytes32 panelId) external view returns (address[] memory attestors, uint32 k) {
        return (_panels[panelId].attestors, _panels[panelId].k);
    }

    /// An attestor states what it accepts as true for a sub-question bound to this rule and to its panel, in the
    /// case's current round and while that round's evidence window is open. It may revise its attestation until a
    /// quorum forms; after that the round takes no further attestation.
    function attest(bytes32 panelId, bytes32 caseId, uint32 subQuestion, T.Value value) external {
        if (value == T.Value.UNDETERMINED) revert Rule_BadValue();
        if (!_members[panelId][msg.sender]) revert Rule_NotAttestor(msg.sender);
        T.SubQuestion memory q = registry.getSubQuestion(caseId, subQuestion);
        if (q.qType != T.QuestionType.EVIDENCED || q.method != address(this) || q.params != panelId) {
            revert Rule_NotBound(caseId, subQuestion);
        }
        T.CaseClock memory clock = registry.getClock(caseId);
        if (clock.admittedAt == 0 || block.timestamp > clock.evidenceCloseAt) revert Rule_WindowClosed(caseId, clock.evidenceCloseAt);
        bytes32 key = _key(caseId, subQuestion, clock.roundCount);
        uint32 k = _panels[panelId].k;
        Tally storage t = _tallies[_tallyKey(panelId, caseId, subQuestion, clock.roundCount)];
        if (t.yes >= k || t.no >= k) revert Rule_QuorumReached(caseId, subQuestion, clock.roundCount);
        T.Value previous = _attestations[key][msg.sender];
        if (previous != value) {
            if (previous == T.Value.TRUE) t.yes -= 1;
            else if (previous == T.Value.FALSE) t.no -= 1;
            if (value == T.Value.TRUE) t.yes += 1;
            else t.no += 1;
            _attestations[key][msg.sender] = value;
        }
        emit Attested(caseId, subQuestion, msg.sender, clock.roundCount, value);
    }

    /// The answer for the case's current round: TRUE or FALSE once k attestors agree (final from then on),
    /// UNDETERMINED otherwise.
    function evaluate(bytes32 caseId, uint32 subQuestion, bytes32, bytes32 params, bytes calldata)
        external view returns (T.Value value, bytes32 resultHash, uint8 supportKinds)
    {
        uint32 k = _panels[params].k;
        if (k == 0) return (T.Value.UNDETERMINED, bytes32(0), 0);
        uint32 round = registry.getClock(caseId).roundCount;
        Tally memory t = _tallies[_tallyKey(params, caseId, subQuestion, round)];
        if (t.yes >= k) value = T.Value.TRUE;
        else if (t.no >= k) value = T.Value.FALSE;
        else value = T.Value.UNDETERMINED;
        resultHash = keccak256(abi.encode(params, caseId, subQuestion, round, t.yes, t.no));
        supportKinds = T.SUPPORT_SIGNED | T.SUPPORT_EVIDENCED;
    }

    /// The attestations counted so far for a sub-question in a round.
    function tallyOf(bytes32 panelId, bytes32 caseId, uint32 subQuestion, uint32 round) external view returns (uint32 yes, uint32 no) {
        Tally memory t = _tallies[_tallyKey(panelId, caseId, subQuestion, round)];
        return (t.yes, t.no);
    }

    function attestationOf(bytes32 caseId, uint32 subQuestion, uint32 round, address attestor) external view returns (T.Value) {
        return _attestations[_key(caseId, subQuestion, round)][attestor];
    }

    function _key(bytes32 caseId, uint32 subQuestion, uint32 round) private pure returns (bytes32) {
        return keccak256(abi.encode(caseId, subQuestion, round));
    }

    function _tallyKey(bytes32 panelId, bytes32 caseId, uint32 subQuestion, uint32 round) private pure returns (bytes32) {
        return keccak256(abi.encode(panelId, caseId, subQuestion, round));
    }
}
