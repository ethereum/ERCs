// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

/**
 * @title IERC8516ReceivePolicyDelegation
 * @notice Optional external `IERC8516ExternalReceivePolicy` delegation extension for `IERC8516`.
 * @dev Allows accounts to delegate incoming transfer checks to a shared registry or smart-account module.
 */
interface IERC8516ReceivePolicyDelegation {
    /**
     * @notice Emitted when an account sets or clears its external `IERC8516ExternalReceivePolicy` contract.
     * @dev Setting `policy` to `address(0)` disables external policy delegation.
     * @param account The account updating its policy.
     * @param policy The new `IERC8516ExternalReceivePolicy` address, or `address(0)` if cleared.
     */
    event ReceivePolicyUpdated(address indexed account, address indexed policy);

    /**
     * @notice Returns the external `IERC8516ExternalReceivePolicy` contract configured for `account`.
     * @dev Returns `address(0)` if no external policy is configured.
     * @param account The account to query.
     * @return The configured `IERC8516ExternalReceivePolicy` address.
     */
    function receivePolicy(address account) external view returns (address);

    /**
     * @notice Sets or clears the external `IERC8516ExternalReceivePolicy` contract for `msg.sender`.
     * @dev Emits {ReceivePolicyUpdated}. Pass `address(0)` to clear.
     * @param policy The `IERC8516ExternalReceivePolicy` contract address.
     */
    function setReceivePolicy(address policy) external;
}

