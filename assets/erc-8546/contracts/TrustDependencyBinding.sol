// SPDX-License-Identifier: BSD-3-Clause
pragma solidity 0.8.36;

import {ITrustBoundDependency, ITrustHolderJudgment, TrustKernelTypes} from "./generated/IERCTrustKernel.sol";
import {TrustNativeTypes} from "./TrustNativeTypes.sol";
import {TrustConsultationGasShortfall} from "./TrustErrors.sol";

/// @notice Read-only, fail-closed boundary between the native endpoint and its four bound dependencies.
/// @dev Reason codes follow reasonClasses: 100 to 103 for a completed denial, 200 to 204 for an
///      unavailable, changed, unreachable, malformed, or mismatched dependency.
///
///      Gas. Every call to a dependency (`configurationDigest`, `judgesHolders`, and `assess`) is a STATICCALL that
///      forwards exactly STATICCALL_GAS. Before the call the endpoint requires at least
///      CONSULTATION_GAS_FLOOR gas left, enough for the dependency to receive the full amount whatever
///      the call charges first; otherwise it reverts with TrustConsultationGasShortfall. A failure is
///      therefore reported in class 200 only when the dependency received its full gas. Return data
///      is copied only up to the expected length, so a long return cannot consume the caller's gas.
library TrustDependencyBinding {
    uint256 internal constant STATICCALL_GAS = 100_000;
    /// @dev Bound on what a consultation STATICCALL charges before it forwards gas, plus the stack work
    ///      between the floor check and the call. Account access under EIP-2929 costs 100 gas warm and
    ///      2,600 cold, and when the dependency is an EIP-7702 delegated account the call also accesses
    ///      the delegation target at the same rates, so the access charge is at most 5,200 gas. The call
    ///      expands no memory, because its input and output buffers are allocated before the check, and
    ///      the stack work is a few dozen gas. Every caller reads the dependency's code identifier first,
    ///      which leaves the address warm, but the bound does not rely on that.
    uint256 internal constant CALL_OVERHEAD_GAS = 8_000;
    /// @dev 109,588. Under the 63/64 rule of EIP-150 a call forwards at most all but one 64th of the gas
    ///      left after its own charges; with at least STATICCALL_GAS + STATICCALL_GAS / 63 + 1 left, that
    ///      is never less than STATICCALL_GAS. The floor adds CALL_OVERHEAD_GAS for the charges.
    uint256 internal constant CONSULTATION_GAS_FLOOR = STATICCALL_GAS + STATICCALL_GAS / 63 + 1 + CALL_OVERHEAD_GAS;
    uint16 internal constant REASON_DENIED_BASE = 100;
    uint16 internal constant REASON_CODE_MISMATCH = 200;
    uint16 internal constant REASON_CONFIGURATION_MISMATCH = 201;
    uint16 internal constant REASON_CALL_FAILED_OR_MALFORMED = 202;
    uint16 internal constant REASON_ECHO_MISMATCH = 203;
    uint16 internal constant REASON_REPORTED_FAILURE = 204;
    uint256 internal constant CONFIGURATION_RETURN_LENGTH = 32;
    uint256 internal constant ASSESSMENT_RETURN_LENGTH = 128;

    function codeId(address dependency) internal view returns (bytes32 result) {
        assembly ("memory-safe") {
            result := extcodehash(dependency)
        }
    }

    /// @dev hashes.bindingHash of the native profile.
    function compute(
        TrustKernelTypes.BindingKind kind,
        address dependency,
        bytes32 runtimeCodeId,
        bytes32 config,
        bytes32 schema,
        bool judgesHolders,
        uint64 epoch
    ) internal pure returns (bytes32) {
        return keccak256(
            abi.encode(
                TrustKernelTypes.DOMAIN, uint8(kind), dependency, runtimeCodeId, config, schema, judgesHolders, epoch
            )
        );
    }

    function readConfiguration(address dependency) internal view returns (bool ok, bytes32 config) {
        bytes memory output;
        (ok, output) = _consult(
            dependency, abi.encodeCall(ITrustBoundDependency.configurationDigest, ()), CONFIGURATION_RETURN_LENGTH
        );
        if (!ok) return (false, bytes32(0));
        config = abi.decode(output, (bytes32));
    }

    /// @dev The holder-judgment declaration of an IDENTITY dependency, read when it is bound. True only
    ///      for an exact 32-byte return equal to HOLDER_JUDGMENT_TAG; a missing function, a revert, a
    ///      return of another length, or another value is false. A read that cannot be given the
    ///      documented gas reverts with TrustConsultationGasShortfall, which reverts the bind.
    function readHolderJudgment(address dependency) internal view returns (bool) {
        (bool ok, bytes memory output) =
            _consult(dependency, abi.encodeCall(ITrustHolderJudgment.judgesHolders, ()), CONFIGURATION_RETURN_LENGTH);
        return ok && abi.decode(output, (bytes32)) == TrustKernelTypes.HOLDER_JUDGMENT_TAG;
    }

    /// @dev True while the bound dependency still has the bound runtime code and configuration.
    function live(TrustNativeTypes.Binding storage binding) internal view returns (bool) {
        if (binding.dependency == address(0) || codeId(binding.dependency) != binding.codeId) return false;
        (bool ok, bytes32 config) = readConfiguration(binding.dependency);
        return ok && config == binding.configurationDigest;
    }

    function assess(
        TrustNativeTypes.Binding storage binding,
        TrustKernelTypes.BindingKind kind,
        bytes32 commandHash,
        uint8 operation,
        address subject,
        address destination,
        uint256 amount
    ) internal view returns (TrustKernelTypes.AssessmentOutcome outcome, bytes32 evidenceHash, uint16 reason) {
        if (binding.dependency == address(0) || codeId(binding.dependency) != binding.codeId) {
            return (TrustKernelTypes.AssessmentOutcome.OPERATIONAL_FAILURE, bytes32(0), REASON_CODE_MISMATCH);
        }
        (bool configOk, bytes32 currentConfig) = readConfiguration(binding.dependency);
        if (!configOk || currentConfig != binding.configurationDigest) {
            return (TrustKernelTypes.AssessmentOutcome.OPERATIONAL_FAILURE, bytes32(0), REASON_CONFIGURATION_MISMATCH);
        }

        bytes memory input = abi.encodeCall(
            ITrustBoundDependency.assess,
            (commandHash, operation, subject, destination, amount, binding.bindingHash, binding.epoch)
        );
        (bool ok, bytes memory output) = _consult(binding.dependency, input, ASSESSMENT_RETURN_LENGTH);
        if (!ok) {
            return (TrustKernelTypes.AssessmentOutcome.OPERATIONAL_FAILURE, bytes32(0), REASON_CALL_FAILED_OR_MALFORMED);
        }
        uint256 rawWord;
        bytes32 commandEcho;
        bytes32 bindingEcho;
        bytes32 evidence;
        assembly ("memory-safe") {
            rawWord := mload(add(output, 0x20))
            commandEcho := mload(add(output, 0x40))
            bindingEcho := mload(add(output, 0x60))
            evidence := mload(add(output, 0x80))
        }
        if (rawWord > uint8(TrustKernelTypes.AssessmentOutcome.OPERATIONAL_FAILURE)) {
            return (TrustKernelTypes.AssessmentOutcome.OPERATIONAL_FAILURE, bytes32(0), REASON_CALL_FAILED_OR_MALFORMED);
        }
        if (commandEcho != commandHash || bindingEcho != binding.bindingHash) {
            return (TrustKernelTypes.AssessmentOutcome.OPERATIONAL_FAILURE, bytes32(0), REASON_ECHO_MISMATCH);
        }
        // rawWord was bounded above by the largest AssessmentOutcome value.
        // forge-lint: disable-next-line(unsafe-typecast)
        uint8 raw = uint8(rawWord);
        if (raw == uint8(TrustKernelTypes.AssessmentOutcome.REJECTED)) {
            return (TrustKernelTypes.AssessmentOutcome.REJECTED, evidence, REASON_DENIED_BASE + uint16(uint8(kind)));
        }
        if (raw == uint8(TrustKernelTypes.AssessmentOutcome.OPERATIONAL_FAILURE)) {
            return (TrustKernelTypes.AssessmentOutcome.OPERATIONAL_FAILURE, evidence, REASON_REPORTED_FAILURE);
        }
        return (TrustKernelTypes.AssessmentOutcome.APPLICABLE, evidence, 0);
    }

    /// @dev One STATICCALL with exactly STATICCALL_GAS. `ok` is true only when the call succeeded and
    ///      returned exactly `expectedLength` bytes; no more than that many bytes are copied to `output`.
    function _consult(address dependency, bytes memory input, uint256 expectedLength)
        private
        view
        returns (bool ok, bytes memory output)
    {
        output = new bytes(expectedLength);
        uint256 budget = STATICCALL_GAS;
        if (gasleft() < CONSULTATION_GAS_FLOOR) revert TrustConsultationGasShortfall(CONSULTATION_GAS_FLOOR);
        assembly ("memory-safe") {
            ok := staticcall(budget, dependency, add(input, 0x20), mload(input), add(output, 0x20), expectedLength)
            if iszero(eq(returndatasize(), expectedLength)) { ok := 0 }
        }
    }
}
