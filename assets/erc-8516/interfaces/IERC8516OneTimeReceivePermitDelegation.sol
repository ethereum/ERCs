// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

/**
 * @title IERC8516OneTimeReceivePermitDelegation
 * @notice Optional pure-EOA signer delegation extension for `IERC8516OneTimeReceivePermit`.
 * @dev Allows EOAs without EIP-7702 delegation or MPC policy signing to authorize a hot/ops
 *      signer key for `permitReceive` without modifying `IERC8516OneTimeReceivePermit`.
 */
interface IERC8516OneTimeReceivePermitDelegation {
    /**
     * @notice Emitted when an account sets, updates, or clears its delegated `permitReceive` signer.
     * @dev Setting `signer` to `address(0)` or `expiry <= block.timestamp` disables delegation
     *      (only `account` may sign).
     * @param account The recipient account configuring its delegated signer.
     * @param signer The delegated signer address, or `address(0)` if cleared.
     * @param expiry Unix timestamp until which `signer` is authorized.
     */
    event ReceivePermitSignerUpdated(address indexed account, address indexed signer, uint256 expiry);

    /**
     * @notice Returns the delegated `permitReceive` signer and expiration timestamp for `account`.
     * @dev Delegation is active only when `signer != address(0)` and `expiry > block.timestamp`.
     * @param account The recipient account to query.
     * @return signer The delegated signer address.
     * @return expiry Unix timestamp until which `signer` is authorized.
     */
    function receivePermitSigner(address account) external view returns (address signer, uint256 expiry);

    /**
     * @notice Sets, updates, or clears the delegated `permitReceive` signer and expiration for `msg.sender`.
     * @dev Emits {ReceivePermitSignerUpdated}. Even when an active `signer` is set,
     *      `msg.sender` may still sign `permitReceive` directly. Implementations MAY clamp or pack
     *      `expiry` internally (for example, to `uint40`).
     * @param signer The delegated signer address, or `address(0)` to disable delegation.
     * @param expiry Unix timestamp until which `signer` is authorized (`0` to disable).
     */
    function setReceivePermitSigner(address signer, uint256 expiry) external;
}
