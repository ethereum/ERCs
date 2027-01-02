// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {IERC8516ExternalReceivePolicy} from "./interfaces/IERC8516ExternalReceivePolicy.sol";

/**
 * @title IERC8004IdentityRegistry
 * @notice Minimal ERC-8004 Identity Registry interface for resolving an agent's operational wallet.
 * @dev Returns `address(0)` if `agentId` has no assigned wallet or was cleared upon NFT transfer.
 */
interface IERC8004IdentityRegistry {
    /**
     * @notice Returns the designated operational/payment wallet for `agentId`.
     * @param agentId The ERC-721 agent token ID.
     * @return The verified `agentWallet` address, or `address(0)` if unset.
     */
    function getAgentWallet(uint256 agentId) external view returns (address);
}

/**
 * @title IERC8004ValidationRegistry
 * @notice Minimal ERC-8004 Validation Registry interface for querying aggregated validator attestations.
 * @dev Filters by `validatorAddresses` to prevent untrusted or Sybil validator noise.
 */
interface IERC8004ValidationRegistry {
    /**
     * @notice Returns aggregated validation count and average response score (`0..100`) for `agentId`.
     * @param agentId The ERC-8004 agent ID.
     * @param validatorAddresses Trusted validator addresses to filter by.
     * @param tag Optional task/category tag filter (`""` for all).
     * @return count Number of matching validation responses.
     * @return averageResponse Average validation score (`0..100`).
     */
    function getSummary(uint256 agentId, address[] calldata validatorAddresses, string calldata tag)
        external
        view
        returns (uint64 count, uint8 averageResponse);
}

/**
 * @title IERC8004ReputationRegistry
 * @notice Minimal ERC-8004 Reputation Registry interface for querying trusted-reviewer feedback.
 * @dev Filters by `clientAddresses` (`trustedReviewers`) so circular Sybil feedback clusters are ignored.
 */
interface IERC8004ReputationRegistry {
    /**
     * @notice Returns aggregated reputation count and summary value for `agentId`.
     * @param agentId The ERC-8004 agent ID.
     * @param clientAddresses Trusted reviewer addresses to filter by.
     * @param tag1 Optional primary tag filter (`""` for all).
     * @param tag2 Optional secondary tag filter (`""` for all).
     * @return count Number of matching feedback entries.
     * @return summaryValue Aggregated feedback value.
     * @return summaryValueDecimals Decimal precision of `summaryValue`.
     */
    function getSummary(uint256 agentId, address[] calldata clientAddresses, string calldata tag1, string calldata tag2)
        external
        view
        returns (uint64 count, int128 summaryValue, uint8 summaryValueDecimals);
}

/**
 * @title ERC8004ReceivePolicy
 * @notice Example `IERC8516ExternalReceivePolicy` adapter gating incoming ERC-8516 token transfers by
 *         ERC-8004 agent validation attestations and trusted-reviewer reputation thresholds.
 * @dev End-to-end setup & runtime flow:
 *      1. **Deploy**: Point `ERC8004ReceivePolicy` to the canonical ERC-8004 `IdentityRegistry`,
 *         `ValidationRegistry`, and `ReputationRegistry`.
 *      2. **Bind Sender Wallet (Permissionless)**: An agent (or relayer) calls
 *         `bindAgentWallet(agentId)`, which verifies `identityRegistry.getAgentWallet(agentId)`
 *         and indexes `agentWallet => agentId`.
 *      3. **Recipient Setup**: A protected recipient `to` calls `configurePolicy(...)` on this
 *         contract (setting trusted validators/reviewers and minimum thresholds), then enables
 *         protection on the ERC-8516 token via `token.setReceiveProtection(true)` and
 *         `token.setReceivePolicy(address(erc8004Policy))`.
 *      4. **Transfer Check (`staticcall`)**: On `token.transfer(to, amount)` / `transferFrom`,
 *         the token calls `validateERC8516ReceivePolicy(token, from, to, amount, "")`. This policy confirms `from`
 *         is still the live `getAgentWallet(agentId)` (preventing stale bindings after NFT
 *         transfers) and passes iff `from` satisfies either the Validation threshold or the
 *         trusted-reviewer Reputation threshold. Raw placeholder ERC-8004 NFTs without trusted
 *         validation or reputation fail closed (`false`).
 */
contract ERC8004ReceivePolicy is IERC8516ExternalReceivePolicy {
    /**
     * @notice Per-recipient verification thresholds and trusted validator/reviewer sets.
     * @dev All four scalar fields (`4 + 1 + 4 + 16 = 25` bytes) pack into a single 32-byte slot.
     *      Either validation (`minValidationCount > 0`) or reputation (`minReputationCount > 0`)
     *      must be enabled and satisfied; if neither is configured, `validateERC8516ReceivePolicy` returns `false`.
     */
    struct RecipientPolicyConfig {
        uint32 minValidationCount;
        uint8 minValidationScore;
        uint32 minReputationCount;
        int128 minReputationValue;
        address[] trustedValidators;
        address[] trustedReviewers;
    }

    /**
     * @notice Emitted when an ERC-8004 `agentId`'s live `agentWallet` is bound in the reverse index.
     * @param agentId The ERC-8004 agent ID.
     * @param agentWallet The verified operational wallet address.
     */
    event AgentWalletBound(uint256 indexed agentId, address indexed agentWallet);

    /**
     * @notice Emitted when a recipient updates its ERC-8004 verification thresholds and trusted lists.
     * @param recipient The protected recipient address.
     * @param minValidationCount Minimum required validation count (`0` disables validation path).
     * @param minValidationScore Minimum average validation score (`0..100`).
     * @param minReputationCount Minimum required trusted-reviewer feedback count (`0` disables reputation path).
     * @param minReputationValue Minimum aggregated reputation value.
     */
    event RecipientPolicyConfigured(
        address indexed recipient,
        uint32 minValidationCount,
        uint8 minValidationScore,
        uint32 minReputationCount,
        int128 minReputationValue
    );

    /// @notice Reverted when a registry address passed to the constructor is `address(0)`.
    error ZeroAddress();

    /// @notice Reverted when `bindAgentWallet(agentId)` is called for an agent with `agentWallet == address(0)`.
    error UnboundAgentWallet(uint256 agentId);

    /// @notice Canonical ERC-8004 Identity Registry.
    IERC8004IdentityRegistry public immutable IDENTITY_REGISTRY;

    /// @notice Canonical ERC-8004 Validation Registry.
    IERC8004ValidationRegistry public immutable VALIDATION_REGISTRY;

    /// @notice Canonical ERC-8004 Reputation Registry.
    IERC8004ReputationRegistry public immutable REPUTATION_REGISTRY;

    /// @notice Reverse lookup from operational `agentWallet` to its latest bound `agentId`.
    mapping(address agentWallet => uint256 agentId) public agentIdOfWallet;

    mapping(address recipient => RecipientPolicyConfig) private _configs;

    /**
     * @notice Initializes the policy adapter with the ERC-8004 singleton registry addresses.
     * @param identityRegistry_ ERC-8004 Identity Registry address.
     * @param validationRegistry_ ERC-8004 Validation Registry address.
     * @param reputationRegistry_ ERC-8004 Reputation Registry address.
     */
    constructor(address identityRegistry_, address validationRegistry_, address reputationRegistry_) {
        if (identityRegistry_ == address(0) || validationRegistry_ == address(0) || reputationRegistry_ == address(0)) {
            revert ZeroAddress();
        }
        IDENTITY_REGISTRY = IERC8004IdentityRegistry(identityRegistry_);
        VALIDATION_REGISTRY = IERC8004ValidationRegistry(validationRegistry_);
        REPUTATION_REGISTRY = IERC8004ReputationRegistry(reputationRegistry_);
    }

    /**
     * @notice Permissionlessly binds `agentId`'s current `getAgentWallet(agentId)` for O(1) reverse lookup.
     * @dev Reverts with {UnboundAgentWallet} if the Identity Registry returns `address(0)`.
     * @param agentId The ERC-8004 agent ID to index.
     */
    function bindAgentWallet(uint256 agentId) external {
        address wallet = IDENTITY_REGISTRY.getAgentWallet(agentId);
        if (wallet == address(0)) revert UnboundAgentWallet(agentId);

        agentIdOfWallet[wallet] = agentId;
        emit AgentWalletBound(agentId, wallet);
    }

    /**
     * @notice Configures ERC-8004 validation and reputation requirements for `msg.sender`.
     * @dev Setting `minValidationCount == 0` disables the validation check; setting
     *      `minReputationCount == 0` disables the reputation check.
     * @param minValidationCount Minimum matching validation responses required.
     * @param minValidationScore Minimum average validation score (`0..100`).
     * @param trustedValidators Validator addresses accepted by `msg.sender`.
     * @param minReputationCount Minimum matching feedback entries from `trustedReviewers`.
     * @param minReputationValue Minimum aggregated reputation summary value.
     * @param trustedReviewers Reviewer addresses trusted by `msg.sender` (filters out Sybil clusters).
     */
    function configurePolicy(
        uint32 minValidationCount,
        uint8 minValidationScore,
        address[] calldata trustedValidators,
        uint32 minReputationCount,
        int128 minReputationValue,
        address[] calldata trustedReviewers
    ) external {
        RecipientPolicyConfig storage cfg = _configs[msg.sender];
        cfg.minValidationCount = minValidationCount;
        cfg.minValidationScore = minValidationScore;
        cfg.minReputationCount = minReputationCount;
        cfg.minReputationValue = minReputationValue;
        cfg.trustedValidators = trustedValidators;
        cfg.trustedReviewers = trustedReviewers;

        emit RecipientPolicyConfigured(
            msg.sender, minValidationCount, minValidationScore, minReputationCount, minReputationValue
        );
    }

    /**
     * @inheritdoc IERC8516ExternalReceivePolicy
     * @dev Verifies `from` is still the active `getAgentWallet(agentId)` and satisfies either the
     *      recipient's Validation Registry or trusted-reviewer Reputation Registry threshold.
     */
    function validateERC8516ReceivePolicy(address, address from, address to, uint256, bytes calldata)
        external
        view
        override
        returns (bool allowed)
    {
        uint256 agentId = agentIdOfWallet[from];
        if (agentId == 0 || IDENTITY_REGISTRY.getAgentWallet(agentId) != from) {
            return false;
        }

        RecipientPolicyConfig storage cfg = _configs[to];
        if (cfg.minValidationCount > 0) {
            (uint64 valCount, uint8 avgScore) = VALIDATION_REGISTRY.getSummary(agentId, cfg.trustedValidators, "");
            if (valCount >= cfg.minValidationCount && avgScore >= cfg.minValidationScore) {
                return true;
            }
        }

        if (cfg.minReputationCount > 0) {
            (uint64 repCount, int128 summaryValue,) =
                REPUTATION_REGISTRY.getSummary(agentId, cfg.trustedReviewers, "", "");
            if (repCount >= cfg.minReputationCount && summaryValue >= cfg.minReputationValue) {
                return true;
            }
        }

        return false;
    }

    /**
     * @notice Returns the ERC-8004 policy thresholds and trusted lists configured for `recipient`.
     * @param recipient The protected recipient address.
     * @return minValidationCount Minimum validation response count.
     * @return minValidationScore Minimum average validation score.
     * @return minReputationCount Minimum trusted-reviewer feedback count.
     * @return minReputationValue Minimum aggregated reputation value.
     * @return trustedValidators Trusted validator addresses.
     * @return trustedReviewers Trusted reviewer addresses.
     */
    function policyConfig(address recipient)
        external
        view
        returns (
            uint32 minValidationCount,
            uint8 minValidationScore,
            uint32 minReputationCount,
            int128 minReputationValue,
            address[] memory trustedValidators,
            address[] memory trustedReviewers
        )
    {
        RecipientPolicyConfig storage cfg = _configs[recipient];
        return (
            cfg.minValidationCount,
            cfg.minValidationScore,
            cfg.minReputationCount,
            cfg.minReputationValue,
            cfg.trustedValidators,
            cfg.trustedReviewers
        );
    }
}
