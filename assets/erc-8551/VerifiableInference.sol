// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

/// @title IERC165
/// @notice Minimal interface detection per ERC-165.
interface IERC165 {
    /// @notice Returns true if this contract implements `interfaceId` per ERC-165.
    function supportsInterface(bytes4 interfaceId) external view returns (bool);
}

/// @notice Machine-readable verification assurance class established for an inference claim.
enum AssuranceClass {
    Unverified, // 0: No guarantee; unset record or local development mock.
    ValidityProof, // 1: Direct mathematical validity proof of model evaluation.
    WrappedValidityProof, // 2: Validity proof of an outer zkVM or recursion circuit running an inner verifier.
    Optimistic, // 3: Bonded assertion finalized after an unchallenged dispute window.
    TeeAttested, // 4: Hardware enclave signature backed by a verified measurement quote.
    SignerAttested // 5: Signature from an authorized EOA, multisig, or operator committee.
}

/// @notice Lifecycle states for asynchronous or multi-transaction claim settlement.
enum SettlementStatus {
    None, // 0: Unknown claim.
    Pending, // 1: Staged or inside an active challenge or aggregation window.
    Disputed, // 2: Invalidated by a fraud proof or verification failure.
    Settled // 3: Finalized and accepted by `verifyInference`.
}

/// @notice Lifecycle states for a proof-gated contract action.
enum ActionStatus {
    None, // 0: Unknown action identifier.
    Pending, // 1: Queued and awaiting a verified inference claim before `deadline`.
    SettledByProof, // 2: Resolved before `deadline` via a verified `InferenceClaim`.
    FallbackTriggered, // 3: Transitioned via permissionless timeout fallback after `deadline`.
    Cancelled // 4: Cancelled under application-defined governance rules.
}

/// @notice Canonical model-agnostic and proving-system-agnostic inference statement.
struct InferenceClaim {
    bytes32 modelCommitment;
    bytes32 inputCommitment;
    bytes32 outputCommitment;
    bytes32 policyCommitment;
    bytes32 context;
}

/// @title InferenceClaims
/// @notice Canonical EIP-712 struct hashing, action context derivation, and scalar field limb helpers.
library InferenceClaims {
    /// @notice EIP-712 typehash for `InferenceClaim`.
    bytes32 internal constant INFERENCE_CLAIM_TYPEHASH = keccak256(
        "InferenceClaim(bytes32 modelCommitment,bytes32 inputCommitment,bytes32 outputCommitment,bytes32 policyCommitment,bytes32 context)"
    );

    /// @notice Domain-separating typehash for single-use action-bound `context` values.
    bytes32 internal constant ACTION_CONTEXT_TYPEHASH =
        keccak256("InferenceActionContext(uint256 chainId,address consumer,bytes32 actionId)");

    /// @notice Computes the canonical 32-byte digest (`hashStruct`) of `claim`.
    function hashClaim(InferenceClaim memory claim) internal pure returns (bytes32) {
        return keccak256(
            abi.encode(
                INFERENCE_CLAIM_TYPEHASH,
                claim.modelCommitment,
                claim.inputCommitment,
                claim.outputCommitment,
                claim.policyCommitment,
                claim.context
            )
        );
    }

    /// @notice Derives the canonical single-use `context` binding `block.chainid`, `consumer`, and `actionId`.
    function actionContext(address consumer, bytes32 actionId) internal view returns (bytes32) {
        return keccak256(abi.encode(ACTION_CONTEXT_TYPEHASH, block.chainid, consumer, actionId));
    }

    /// @notice Splits a 256-bit digest into two big-endian 128-bit limbs (`< 2^128`) safe for BN254 and BLS12-381 scalar fields.
    function toFieldLimbs128(bytes32 digest) internal pure returns (uint256 hi, uint256 lo) {
        uint256 raw = uint256(digest);
        hi = raw >> 128;
        lo = raw & type(uint128).max;
    }
}

/// @title IInferenceVerifier
/// @notice Core synchronous verification interface for offchain model inference claims (`0x3479cc03`).
interface IInferenceVerifier is IERC165 {
    /// @notice Verifies `evidence` for `claimDigest` and returns the assurance class established.
    /// @dev Invoked via STATICCALL. If verification fails, MUST return `(false, AssuranceClass.Unverified)` or revert.
    ///      MUST NOT return `valid == true` with `AssuranceClass.Unverified`.
    /// @param claimDigest Canonical `InferenceClaims.hashClaim` digest.
    /// @param evidence Proof payload, attestation signature, or batch inclusion witness.
    /// @return valid True if and only if `claimDigest` is verified under `assurance`.
    /// @return assurance Machine-readable assurance class established by `evidence`.
    function verifyInference(bytes32 claimDigest, bytes calldata evidence)
        external
        view
        returns (bool valid, AssuranceClass assurance);

    /// @notice Returns the bitmask of `AssuranceClass` values this verifier can return when `valid == true`.
    /// @dev Bit `uint8(c)` is 1 if `AssuranceClass(c)` is supported. Bit 0 (`Unverified`) MUST be 0.
    function supportedAssuranceClasses() external view returns (uint8 mask);
}

/// @title IAsyncInferenceVerifier
/// @notice Optional extension for staged, blob-backed, batch-aggregated, or optimistic inference verification (`0x5f497785`).
interface IAsyncInferenceVerifier is IInferenceVerifier {
    /// @notice Thrown when a batch-only verifier does not accept per-claim onchain initiation.
    error DirectInitiationUnsupported();

    /// @notice Emitted when asynchronous verification or a challenge window begins for `claimDigest`.
    event InferenceSettlementInitiated(
        bytes32 indexed claimDigest, AssuranceClass indexed targetAssurance, uint64 resolvesAt, bytes32 settlementRef
    );

    /// @notice Emitted when `claimDigest` (or a batch root `settlementRef` when `claimDigest == bytes32(0)`) finalizes.
    event InferenceClaimSettled(
        bytes32 indexed claimDigest, AssuranceClass indexed assurance, bytes32 indexed settlementRef
    );

    /// @notice Emitted when a pending claim settlement is invalidated by challenge or verification failure.
    event InferenceClaimDisputed(bytes32 indexed claimDigest, address indexed challenger, bytes32 reasonRef);

    /// @notice Initiates asynchronous settlement or an optimistic assertion for `claimDigest`.
    /// @param claimDigest Canonical `InferenceClaims.hashClaim` digest.
    /// @param payload Proof transcript metadata, blob index data, or assertion parameters.
    /// @return settlementRef Implementation-defined handle (such as `claimDigest` or a blob versioned hash).
    /// @return resolvesAt Earliest timestamp at which settlement can finalize (`0` if batch-driven).
    function initiateSettlement(bytes32 claimDigest, bytes calldata payload)
        external
        payable
        returns (bytes32 settlementRef, uint64 resolvesAt);

    /// @notice Queries current settlement state for `claimDigest`.
    /// @param claimDigest Canonical `InferenceClaims.hashClaim` digest.
    /// @param evidence Optional witness (such as `(batchId, merkleProof)` for batch verifiers, or empty bytes).
    /// @return status Lifecycle status (`None`, `Pending`, `Disputed`, `Settled`).
    /// @return assurance Assurance class established when `status == SettlementStatus.Settled` (`Unverified` otherwise).
    /// @return finalizedAt Timestamp at which settlement finalized or will finalize if unchallenged.
    function getSettlementStatus(bytes32 claimDigest, bytes calldata evidence)
        external
        view
        returns (SettlementStatus status, AssuranceClass assurance, uint64 finalizedAt);
}

/// @title IInferenceActionGate
/// @notice Optional consumer interface for contracts that gate state transitions on verified inference claims (`0x3aa454ab`).
interface IInferenceActionGate is IERC165 {
    error ActionNotFound(bytes32 actionId);
    error ActionNotPending(bytes32 actionId, ActionStatus currentStatus);
    error ProofWindowExpired(bytes32 actionId, uint64 deadline, uint64 currentTimestamp);
    error ProofWindowNotExpired(bytes32 actionId, uint64 deadline, uint64 currentTimestamp);
    error InvalidInferenceVerification(bytes32 claimDigest);
    error DisallowedAssuranceClass(AssuranceClass actual, uint8 allowedMask);
    error InvalidAssuranceMask(uint8 mask);
    error InvalidVerifierContract(address verifier);
    error ConfigTimelockNotElapsed(uint64 activatesAt, uint64 currentTimestamp);

    event InferenceActionQueued(
        bytes32 indexed actionId, uint32 indexed configEpoch, bytes32 inputCommitment, uint64 deadline
    );

    event InferenceActionSettled(
        bytes32 indexed actionId, bytes32 indexed claimDigest, bytes32 outputCommitment, AssuranceClass assurance
    );

    event InferenceActionFallback(bytes32 indexed actionId, uint64 triggeredAt);

    event InferenceGateConfigProposed(
        uint32 indexed nextEpoch,
        address indexed verifier,
        bytes32 modelCommitment,
        bytes32 policyCommitment,
        uint8 allowedAssuranceMask,
        uint64 gracePeriod,
        uint64 activatesAt
    );

    event InferenceGateConfigApplied(
        uint32 indexed epoch,
        address indexed verifier,
        bytes32 modelCommitment,
        bytes32 policyCommitment,
        uint8 allowedAssuranceMask,
        uint64 gracePeriod
    );

    /// @notice Settles a pending `actionId` using candidate `output` and verification `evidence`.
    /// @dev MUST be permissionless (`msg.sender` unrestricted).
    function settleAction(bytes32 actionId, bytes calldata output, bytes calldata evidence) external;

    /// @notice Executes the deterministic liveness fallback once `deadline` has passed without proof settlement.
    /// @dev MUST be permissionless (`msg.sender` unrestricted) once `block.timestamp > deadline`.
    function triggerFallback(bytes32 actionId) external;

    /// @notice Computes the canonical `claimDigest` expected for `actionId` and candidate `output`.
    function claimDigestOf(bytes32 actionId, bytes calldata output) external view returns (bytes32);

    /// @notice Returns stored lifecycle state and snapshotted verification parameters for `actionId`.
    function getActionState(bytes32 actionId)
        external
        view
        returns (ActionStatus status, uint32 configEpoch, bytes32 inputCommitment, uint64 deadline);
}
