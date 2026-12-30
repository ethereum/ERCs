// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {ADRFTypes as T} from "../ADRFTypes.sol";

/// @title  IADRFEvidenceRule — method for EVIDENCED sub-questions
/// @notice Evaluates a proposition about an external fact against material supplied under the rule.
///         The rule decides what it accepts (attestations, signed statements, cross-checks) and reports
///         the support kinds of its finding; the registry records the finding and the rule that accepted it.
///         TRUE or FALSE is recorded at once and is final for the round, so a rule MUST NOT return either while
///         material it would still accept could change it. UNDETERMINED is recorded only once the current round's
///         evidence window has closed: before that the registry reverts the attempt, rolling back any change the
///         rule made in it, and a later call may resolve. A rule that cannot answer yet may return UNDETERMINED
///         or revert. If nobody resolves an evidenced decisive question by the decision deadline, the registry
///         reads the rule once itself, with an empty bundle and a fixed gas allowance (the reference registry:
///         1,000,000): a rule SHOULD answer from the material it already holds, within the allowance even with
///         every account and storage slot it reads cold (a caller can warm state before the call, never cool it),
///         at a cost that does not grow with the statements it counts; its UNDETERMINED is recorded with
///         METHOD_UNDETERMINED, and a revert, an exhausted allowance or a malformed answer with TIMEOUT. At
///         resolution and at expiry alike, a rule that calls back into the registry and changes the case it was
///         asked about (its state, its round or the sub-question's finding) has the call refused.
interface IADRFEvidenceRule {
    /// ERC-165: implementers MUST report `type(IADRFEvidenceRule).interfaceId`.
    function supportsInterface(bytes4 interfaceId) external view returns (bool);

    function evaluate(bytes32 caseId, uint32 subQuestion, bytes32 proposition, bytes32 params, bytes calldata bundle)
        external returns (T.Value value, bytes32 resultHash, uint8 supportKinds);
}
