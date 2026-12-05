// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

/**
 * @title IERCProtectedReceivePermitSignerDelegate
 * @notice Optional pure-EOA signer delegation extension for `IERCProtectedReceivePermit`.
 * @dev Allows EOAs without EIP-7702 delegation or MPC policy signing to authorize a hot/ops
 *      signer key for `permitReceive` without modifying `IERCProtectedReceivePermit`.
 */
interface IERCProtectedReceivePermitSignerDelegate {
    /**
     * @notice Emitted when an account sets or clears its delegated `permitReceive` signer.
     * @dev Setting `signer` to `address(0)` disables delegation (only `account` may sign).
     * @param account The recipient account configuring its delegated signer.
     * @param signer The delegated signer address, or `address(0)` if cleared.
     */
    event ReceivePermitSignerUpdated(address indexed account, address indexed signer);

    /**
     * @notice Returns the delegated `permitReceive` signer configured for `account`.
     * @dev Returns `address(0)` if no delegated signer is configured.
     * @param account The recipient account to query.
     * @return The delegated signer address.
     */
    function receivePermitSigner(address account) external view returns (address);

    /**
     * @notice Sets or clears the delegated `permitReceive` signer for `msg.sender`.
     * @dev Emits {ReceivePermitSignerUpdated}. Even when a non-zero `signer` is set,
     *      `msg.sender` may still sign `permitReceive` directly.
     * @param signer The delegated signer address, or `address(0)` to disable delegation.
     */
    function setReceivePermitSigner(address signer) external;
}
