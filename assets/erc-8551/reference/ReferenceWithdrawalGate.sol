// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {
    IERC165,
    AssuranceClass,
    ActionStatus,
    InferenceClaim,
    InferenceClaims,
    IInferenceVerifier,
    IInferenceActionGate
} from "../VerifiableInference.sol";

/// @title ReferenceWithdrawalGate
/// @notice Proof-gated native ETH withdrawal gate demonstrating snapshot binding, assurance bitmasks,
///         bounded proof windows, liveness fallback, reserved solvency accounting, and epoch-isolated configuration.
contract ReferenceWithdrawalGate is IInferenceActionGate {
    /// @notice 1-byte output tag indicating a clean withdrawal eligible for immediate release.
    bytes1 public constant VERDICT_CLEAN = 0x01;
    /// @notice 1-byte output tag indicating a suspicious withdrawal routed to the review lock.
    bytes1 public constant VERDICT_SUSPICIOUS = 0x02;

    struct GateConfig {
        address verifier;
        bytes32 modelCommitment;
        bytes32 policyCommitment;
        uint8 allowedAssuranceMask;
        uint64 gracePeriod;
    }

    struct PendingConfig {
        GateConfig config;
        uint64 activatesAt;
    }

    struct WithdrawalAction {
        address recipient;
        uint96 amount;
        uint64 queuedAt;
        uint64 deadline;
        uint64 unlockAt;
        uint32 configEpoch;
        ActionStatus status;
        bool released;
        bytes32 inputCommitment;
    }

    /// @notice Bridge contract authorized to queue withdrawals.
    address public immutable bridge;
    /// @notice Security council authorized to cancel locked withdrawals and propose config updates.
    address public immutable council;
    /// @notice Review lock duration in seconds applied on `VERDICT_SUSPICIOUS` or timeout fallback.
    uint64 public immutable lockPeriod;
    /// @notice Minimum review window in seconds preserved after a late `triggerFallback` call.
    uint64 public immutable minReviewPeriod;
    /// @notice Mandatory timelock in seconds (`> 0`) between `proposeConfig` and `applyConfig`.
    uint64 public immutable configDelay;

    /// @notice Active configuration epoch counter.
    uint32 public currentEpoch;
    /// @notice Monotonic withdrawal counter used to derive `actionId`.
    uint256 public nextWithdrawalNonce;
    /// @notice Total wei reserved by pending and locked withdrawals not yet paid or cancelled.
    uint256 public reservedBalance;

    /// @notice Historical and active configurations keyed by `configEpoch`.
    mapping(uint32 => GateConfig) public configs;
    /// @notice Proposed configuration awaiting `configDelay`.
    PendingConfig public pendingConfig;
    /// @notice Queued withdrawal records keyed by `actionId`.
    mapping(bytes32 => WithdrawalAction) public actions;
    /// @notice Tracks whether a recipient address had a prior queued withdrawal.
    mapping(address => bool) public knownRecipient;

    error ZeroAddress();
    error OnlyBridge();
    error OnlyCouncil();
    error InvalidGracePeriod();
    error InvalidConfigDelay();
    error NoPendingConfig();
    error UnsupportedVerdict(bytes output);
    error WithdrawalNotUnlockable(bytes32 actionId, uint64 unlockAt, uint64 currentTimestamp);
    error WithdrawalNotLocked(bytes32 actionId);
    error InsufficientVaultBalance(uint256 requested, uint256 available);
    error TransferFailed();

    event WithdrawalLocked(bytes32 indexed actionId, uint64 unlockAt, bool flaggedSuspicious);
    event WithdrawalReleased(bytes32 indexed actionId, address indexed recipient, uint256 amount);
    event WithdrawalCancelled(bytes32 indexed actionId);

    constructor(
        address bridge_,
        address council_,
        uint64 lockPeriod_,
        uint64 minReviewPeriod_,
        uint64 configDelay_,
        GateConfig memory initialConfig
    ) payable {
        if (bridge_ == address(0) || council_ == address(0)) revert ZeroAddress();
        if (configDelay_ == 0) revert InvalidConfigDelay();
        bridge = bridge_;
        council = council_;
        lockPeriod = lockPeriod_;
        minReviewPeriod = minReviewPeriod_;
        configDelay = configDelay_;

        _validateConfig(initialConfig);
        currentEpoch = 1;
        configs[1] = initialConfig;

        emit InferenceGateConfigApplied(
            1,
            initialConfig.verifier,
            initialConfig.modelCommitment,
            initialConfig.policyCommitment,
            initialConfig.allowedAssuranceMask,
            initialConfig.gracePeriod
        );
    }

    /// @notice Accepts native ETH deposits into the withdrawal vault.
    receive() external payable {}

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId) external pure override returns (bool) {
        return interfaceId == type(IERC165).interfaceId || interfaceId == type(IInferenceActionGate).interfaceId;
    }

    /// @notice Queues a withdrawal, reserves `amount`, and snapshots onchain state features into `inputCommitment`.
    function queueWithdrawal(address recipient, uint96 amount) external returns (bytes32 actionId) {
        if (msg.sender != bridge) revert OnlyBridge();
        if (recipient == address(0)) revert ZeroAddress();

        uint256 availableBalance = address(this).balance - reservedBalance;
        if (amount > availableBalance) revert InsufficientVaultBalance(amount, availableBalance);
        reservedBalance += amount;

        uint256 nonce = ++nextWithdrawalNonce;
        actionId = bytes32(nonce);

        uint32 epoch = currentEpoch;
        GateConfig storage cfg = configs[epoch];

        bool isNewRecipient = !knownRecipient[recipient];
        knownRecipient[recipient] = true;

        uint256 amountBps = availableBalance == 0 ? 10_000 : (uint256(amount) * 10_000) / availableBalance;

        bytes32 inputCommitment = keccak256(abi.encode(recipient, amount, availableBalance, amountBps, isNewRecipient));
        uint64 queuedAt = uint64(block.timestamp);
        uint64 deadline = queuedAt + cfg.gracePeriod;

        actions[actionId] = WithdrawalAction({
            recipient: recipient,
            amount: amount,
            queuedAt: queuedAt,
            deadline: deadline,
            unlockAt: 0,
            configEpoch: epoch,
            status: ActionStatus.Pending,
            released: false,
            inputCommitment: inputCommitment
        });

        emit InferenceActionQueued(actionId, epoch, inputCommitment, deadline);
    }

    /// @inheritdoc IInferenceActionGate
    function claimDigestOf(bytes32 actionId, bytes calldata output) public view override returns (bytes32) {
        WithdrawalAction storage a = actions[actionId];
        if (a.status == ActionStatus.None) revert ActionNotFound(actionId);

        GateConfig storage cfg = configs[a.configEpoch];
        InferenceClaim memory claim = InferenceClaim({
            modelCommitment: cfg.modelCommitment,
            inputCommitment: a.inputCommitment,
            outputCommitment: keccak256(output),
            policyCommitment: cfg.policyCommitment,
            context: InferenceClaims.actionContext(address(this), actionId)
        });
        return InferenceClaims.hashClaim(claim);
    }

    /// @inheritdoc IInferenceActionGate
    function getActionState(bytes32 actionId)
        external
        view
        override
        returns (ActionStatus status, uint32 configEpoch, bytes32 inputCommitment, uint64 deadline)
    {
        WithdrawalAction storage a = actions[actionId];
        return (a.status, a.configEpoch, a.inputCommitment, a.deadline);
    }

    /// @inheritdoc IInferenceActionGate
    function settleAction(bytes32 actionId, bytes calldata output, bytes calldata evidence) external override {
        WithdrawalAction storage a = actions[actionId];
        if (a.status == ActionStatus.None) revert ActionNotFound(actionId);
        if (a.status != ActionStatus.Pending) revert ActionNotPending(actionId, a.status);
        if (block.timestamp > a.deadline) {
            revert ProofWindowExpired(actionId, a.deadline, uint64(block.timestamp));
        }
        if (output.length != 1 || (output[0] != VERDICT_CLEAN && output[0] != VERDICT_SUSPICIOUS)) {
            revert UnsupportedVerdict(output);
        }

        GateConfig storage cfg = configs[a.configEpoch];
        bytes32 digest = claimDigestOf(actionId, output);

        (bool valid, AssuranceClass assurance) = IInferenceVerifier(cfg.verifier).verifyInference(digest, evidence);
        if (!valid) revert InvalidInferenceVerification(digest);

        uint8 safeMask = cfg.allowedAssuranceMask & ~uint8(1);
        if (assurance == AssuranceClass.Unverified || (safeMask & (uint8(1) << uint8(assurance))) == 0) {
            revert DisallowedAssuranceClass(assurance, safeMask);
        }

        a.status = ActionStatus.SettledByProof;
        emit InferenceActionSettled(actionId, digest, keccak256(output), assurance);

        if (output[0] == VERDICT_CLEAN) {
            a.released = true;
            _payout(actionId, a.recipient, a.amount);
        } else {
            uint64 unlockAt = uint64(block.timestamp) + lockPeriod;
            a.unlockAt = unlockAt;
            emit WithdrawalLocked(actionId, unlockAt, true);
        }
    }

    /// @inheritdoc IInferenceActionGate
    function triggerFallback(bytes32 actionId) external override {
        WithdrawalAction storage a = actions[actionId];
        if (a.status == ActionStatus.None) revert ActionNotFound(actionId);
        if (a.status != ActionStatus.Pending) revert ActionNotPending(actionId, a.status);
        if (block.timestamp <= a.deadline) {
            revert ProofWindowNotExpired(actionId, a.deadline, uint64(block.timestamp));
        }

        a.status = ActionStatus.FallbackTriggered;
        uint64 fromQueue = a.queuedAt + lockPeriod;
        uint64 fromNow = uint64(block.timestamp) + minReviewPeriod;
        uint64 unlockAt = fromQueue > fromNow ? fromQueue : fromNow;
        a.unlockAt = unlockAt;

        emit InferenceActionFallback(actionId, uint64(block.timestamp));
        emit WithdrawalLocked(actionId, unlockAt, false);
    }

    /// @notice Releases a locked withdrawal after `unlockAt` has elapsed without cancellation.
    function releaseUnlocked(bytes32 actionId) external {
        WithdrawalAction storage a = actions[actionId];
        if (a.unlockAt == 0 || a.released || a.status == ActionStatus.Cancelled) {
            revert WithdrawalNotLocked(actionId);
        }
        if (block.timestamp < a.unlockAt) {
            revert WithdrawalNotUnlockable(actionId, a.unlockAt, uint64(block.timestamp));
        }

        a.released = true;
        _payout(actionId, a.recipient, a.amount);
    }

    /// @notice Cancels a pending or locked withdrawal, releasing its reservation back to the gate.
    function cancelWithdrawal(bytes32 actionId) external {
        if (msg.sender != council) revert OnlyCouncil();
        WithdrawalAction storage a = actions[actionId];
        if (a.status == ActionStatus.None || a.released || a.status == ActionStatus.Cancelled) {
            revert WithdrawalNotLocked(actionId);
        }

        a.status = ActionStatus.Cancelled;
        a.unlockAt = 0;
        reservedBalance -= a.amount;
        emit WithdrawalCancelled(actionId);
    }

    /// @notice Proposes a new configuration subject to `configDelay`.
    function proposeConfig(GateConfig calldata nextConfig) external {
        if (msg.sender != council) revert OnlyCouncil();
        _validateConfig(nextConfig);

        uint64 activatesAt = uint64(block.timestamp) + configDelay;
        pendingConfig = PendingConfig({config: nextConfig, activatesAt: activatesAt});

        emit InferenceGateConfigProposed(
            currentEpoch + 1,
            nextConfig.verifier,
            nextConfig.modelCommitment,
            nextConfig.policyCommitment,
            nextConfig.allowedAssuranceMask,
            nextConfig.gracePeriod,
            activatesAt
        );
    }

    /// @notice Activates a proposed configuration once `configDelay` has elapsed.
    function applyConfig() external {
        uint64 activatesAt = pendingConfig.activatesAt;
        if (activatesAt == 0) revert NoPendingConfig();
        if (block.timestamp < activatesAt) {
            revert ConfigTimelockNotElapsed(activatesAt, uint64(block.timestamp));
        }

        GateConfig memory cfg = pendingConfig.config;
        delete pendingConfig;

        uint32 newEpoch = ++currentEpoch;
        configs[newEpoch] = cfg;

        emit InferenceGateConfigApplied(
            newEpoch, cfg.verifier, cfg.modelCommitment, cfg.policyCommitment, cfg.allowedAssuranceMask, cfg.gracePeriod
        );
    }

    function _validateConfig(GateConfig memory cfg) private view {
        if (cfg.gracePeriod == 0) revert InvalidGracePeriod();
        if (cfg.allowedAssuranceMask == 0 || (cfg.allowedAssuranceMask & uint8(1)) != 0) {
            revert InvalidAssuranceMask(cfg.allowedAssuranceMask);
        }
        if (cfg.verifier.code.length == 0) revert InvalidVerifierContract(cfg.verifier);
        try IERC165(cfg.verifier).supportsInterface(type(IInferenceVerifier).interfaceId) returns (bool supported) {
            if (!supported) revert InvalidVerifierContract(cfg.verifier);
        } catch {
            revert InvalidVerifierContract(cfg.verifier);
        }

        uint8 verifierMask = IInferenceVerifier(cfg.verifier).supportedAssuranceClasses();
        if ((verifierMask & uint8(1)) != 0 || (verifierMask & cfg.allowedAssuranceMask) == 0) {
            revert InvalidVerifierContract(cfg.verifier);
        }
    }

    function _payout(bytes32 actionId, address recipient, uint96 amount) private {
        reservedBalance -= amount;
        emit WithdrawalReleased(actionId, recipient, amount);
        (bool ok,) = recipient.call{value: amount}("");
        if (!ok) revert TransferFailed();
    }
}
