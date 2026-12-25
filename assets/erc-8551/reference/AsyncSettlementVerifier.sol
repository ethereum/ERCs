// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {
    IERC165,
    AssuranceClass,
    SettlementStatus,
    IInferenceVerifier,
    IAsyncInferenceVerifier
} from "../VerifiableInference.sol";

/// @title AsyncSettlementVerifier
/// @notice Reference `IAsyncInferenceVerifier` supporting bonded assertions and Merkle-batched validity proofs.
/// @dev A designated `challengerAuthority` decides disputes, so bonded assertions report `SignerAttested`, not
/// `Optimistic`. Reporting `Optimistic` needs a permissionless fraud proof.
contract AsyncSettlementVerifier is IAsyncInferenceVerifier {
    struct OptimisticAssertion {
        address asserter;
        SettlementStatus status;
        uint64 resolvesAt;
        uint256 bond;
        bytes32 dataCommitment;
    }

    struct SettledBatch {
        bytes32 merkleRoot;
        AssuranceClass assurance;
        uint64 settledAt;
    }

    /// @notice Minimum bond in wei required to initiate an optimistic assertion.
    uint256 public immutable minBond;
    /// @notice Dispute window duration in seconds (`> 0`).
    uint64 public immutable challengePeriod;
    /// @notice Address authorized to slash invalid optimistic assertions in this reference contract.
    address public immutable challengerAuthority;
    /// @notice Address authorized to post verified batch Merkle roots in this reference contract.
    address public immutable batchAggregator;

    /// @notice Optimistic assertion records keyed by `claimDigest`.
    mapping(bytes32 => OptimisticAssertion) public assertions;
    /// @notice Verified batch settlement records keyed by `batchId`.
    mapping(bytes32 => SettledBatch) public batches;

    error ZeroAddress();
    error InvalidChallengePeriod();
    error InsufficientBond(uint256 provided, uint256 required);
    error SettlementAlreadyExists(bytes32 id);
    error NotChallenger();
    error NotAggregator();
    error DisputeWindowClosed(bytes32 claimDigest, uint64 resolvesAt);
    error InvalidBatchAssurance(AssuranceClass assurance);
    error SettlementNotFinalized(bytes32 claimDigest);
    error BondTransferFailed();

    constructor(uint256 minBond_, uint64 challengePeriod_, address challengerAuthority_, address batchAggregator_) {
        if (challengerAuthority_ == address(0) || batchAggregator_ == address(0)) revert ZeroAddress();
        if (challengePeriod_ == 0) revert InvalidChallengePeriod();
        minBond = minBond_;
        challengePeriod = challengePeriod_;
        challengerAuthority = challengerAuthority_;
        batchAggregator = batchAggregator_;
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId) external pure override returns (bool) {
        return interfaceId == type(IERC165).interfaceId || interfaceId == type(IInferenceVerifier).interfaceId
            || interfaceId == type(IAsyncInferenceVerifier).interfaceId;
    }

    /// @inheritdoc IInferenceVerifier
    function supportedAssuranceClasses() external pure override returns (uint8) {
        uint8 validity = uint8(1) << uint8(AssuranceClass.ValidityProof);
        uint8 wrapped = uint8(1) << uint8(AssuranceClass.WrappedValidityProof);
        return validity | wrapped | (uint8(1) << uint8(AssuranceClass.SignerAttested));
    }

    /// @inheritdoc IAsyncInferenceVerifier
    function initiateSettlement(bytes32 claimDigest, bytes calldata payload)
        external
        payable
        override
        returns (bytes32 settlementRef, uint64 resolvesAt)
    {
        if (msg.value < minBond) revert InsufficientBond(msg.value, minBond);
        if (assertions[claimDigest].status != SettlementStatus.None) {
            revert SettlementAlreadyExists(claimDigest);
        }

        bytes32 dataCommitment = payload.length >= 32 ? abi.decode(payload, (bytes32)) : bytes32(0);
        resolvesAt = uint64(block.timestamp) + challengePeriod;
        assertions[claimDigest] = OptimisticAssertion({
            asserter: msg.sender,
            status: SettlementStatus.Pending,
            resolvesAt: resolvesAt,
            bond: msg.value,
            dataCommitment: dataCommitment
        });

        settlementRef = dataCommitment == bytes32(0) ? claimDigest : dataCommitment;
        emit InferenceSettlementInitiated(claimDigest, AssuranceClass.SignerAttested, resolvesAt, settlementRef);
    }

    /// @notice Finalizes an unchallenged optimistic assertion after `resolvesAt` and refunds the bond.
    function finalizeOptimistic(bytes32 claimDigest) external {
        OptimisticAssertion storage a = assertions[claimDigest];
        if (a.status != SettlementStatus.Pending || block.timestamp < a.resolvesAt) {
            revert SettlementNotFinalized(claimDigest);
        }
        a.status = SettlementStatus.Settled;
        uint256 bondAmount = a.bond;
        a.bond = 0;

        bytes32 ref = a.dataCommitment == bytes32(0) ? claimDigest : a.dataCommitment;
        emit InferenceClaimSettled(claimDigest, AssuranceClass.SignerAttested, ref);

        (bool ok,) = a.asserter.call{value: bondAmount}("");
        if (!ok) revert BondTransferFailed();
    }

    /// @notice Invalidates a pending assertion within its challenge window and awards the bond to `challenger`.
    function disputeOptimistic(bytes32 claimDigest, bytes32 reasonRef) external {
        if (msg.sender != challengerAuthority) revert NotChallenger();
        OptimisticAssertion storage a = assertions[claimDigest];
        if (a.status != SettlementStatus.Pending) revert SettlementNotFinalized(claimDigest);
        if (block.timestamp >= a.resolvesAt) revert DisputeWindowClosed(claimDigest, a.resolvesAt);

        a.status = SettlementStatus.Disputed;
        uint256 bondAmount = a.bond;
        a.bond = 0;

        emit InferenceClaimDisputed(claimDigest, msg.sender, reasonRef);

        (bool ok,) = msg.sender.call{value: bondAmount}("");
        if (!ok) revert BondTransferFailed();
    }

    /// @notice Records a verified batch Merkle root covering multiple inference claims.
    function recordVerifiedBatch(bytes32 batchId, bytes32 merkleRoot, AssuranceClass assurance) external {
        if (msg.sender != batchAggregator) revert NotAggregator();
        if (batches[batchId].settledAt != 0) revert SettlementAlreadyExists(batchId);
        if (assurance != AssuranceClass.ValidityProof && assurance != AssuranceClass.WrappedValidityProof) {
            revert InvalidBatchAssurance(assurance);
        }

        batches[batchId] =
            SettledBatch({merkleRoot: merkleRoot, assurance: assurance, settledAt: uint64(block.timestamp)});

        emit InferenceClaimSettled(bytes32(0), assurance, merkleRoot);
    }

    /// @inheritdoc IAsyncInferenceVerifier
    function getSettlementStatus(bytes32 claimDigest, bytes calldata evidence)
        public
        view
        override
        returns (SettlementStatus status, AssuranceClass assurance, uint64 finalizedAt)
    {
        if (evidence.length > 0) {
            (bytes32 batchId, bytes32[] memory proof) = abi.decode(evidence, (bytes32, bytes32[]));
            SettledBatch storage b = batches[batchId];
            if (b.settledAt != 0 && _verifyMerkleLeaf(b.merkleRoot, claimDigest, proof)) {
                return (SettlementStatus.Settled, b.assurance, b.settledAt);
            }
            return (SettlementStatus.None, AssuranceClass.Unverified, 0);
        }

        OptimisticAssertion storage a = assertions[claimDigest];
        if (a.status == SettlementStatus.None) {
            return (SettlementStatus.None, AssuranceClass.Unverified, 0);
        }
        if (a.status == SettlementStatus.Disputed) {
            return (SettlementStatus.Disputed, AssuranceClass.Unverified, 0);
        }
        if (a.status == SettlementStatus.Settled || block.timestamp >= a.resolvesAt) {
            return (SettlementStatus.Settled, AssuranceClass.SignerAttested, a.resolvesAt);
        }
        return (SettlementStatus.Pending, AssuranceClass.Unverified, a.resolvesAt);
    }

    /// @inheritdoc IInferenceVerifier
    function verifyInference(bytes32 claimDigest, bytes calldata evidence)
        external
        view
        override
        returns (bool valid, AssuranceClass assurance)
    {
        (SettlementStatus status, AssuranceClass settledAssurance,) = getSettlementStatus(claimDigest, evidence);
        if (status == SettlementStatus.Settled) {
            return (true, settledAssurance);
        }
        return (false, AssuranceClass.Unverified);
    }

    function _verifyMerkleLeaf(bytes32 root, bytes32 leaf, bytes32[] memory proof) private pure returns (bool) {
        bytes32 computed = keccak256(bytes.concat(leaf));
        for (uint256 i = 0; i < proof.length; ++i) {
            bytes32 sibling = proof[i];
            computed = computed < sibling
                ? keccak256(abi.encodePacked(computed, sibling))
                : keccak256(abi.encodePacked(sibling, computed));
        }
        return computed == root;
    }
}
