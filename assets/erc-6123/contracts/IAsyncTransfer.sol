// SPDX-License-Identifier: CC0-1.0
pragma solidity >=0.7.0;

import "./IAsyncTransferCallback.sol";

/**
 * @title ERC6123 - Settlement Token Interface.
 * @dev A positive value debits `from` and credits `to`.
 *      A negative value reverses the payment and zero succeeds without moving funds.
 *      Authorize the caller for each actual debit and report one result per request
 *      through IAsyncTransferCallback.afterTransfer with the original transactionID.
 */
interface IAsyncTransfer {

    /**
     * @dev Emitted when a transfer gets requested
     * @param from first endpoint, debited for positive values
     * @param to second endpoint, debited for negative values
     * @param value the signed value as requested
     * @param transactionID a transaction ID that may serve as correlation ID, will be passed to the callback.
     * @param callbackContract a contract implementing afterTransfer
     */
    event TransferRequested(address indexed from, address indexed to, int256 value, uint256 indexed transactionID, IAsyncTransferCallback callbackContract);

    /**
     * @dev Emitted when a batch transfer gets requested
     * @param from first endpoints in request order
     * @param to second endpoints in request order
     * @param values signed values in request order
     * @param transactionID a transaction ID that may serve as correlation ID, will be passed to the callback.
     * @param callbackContract a contract implementing afterTransfer
     */
    event TransferBatchRequested(address[] from, address[] to, int256[] values, uint256 indexed transactionID, IAsyncTransferCallback indexed callbackContract);

    /// @dev Shorthand for transferFromAndCallback with the registered SDC as `from`.
    function transferAndCallback(address to, int256 value, uint256 transactionID, IAsyncTransferCallback callbackContract) external;

    /**
     * @dev Request a transfer between two distinct, nonzero addresses.
     *      The sign determines the payer independently of msg.sender.
     */
    function transferFromAndCallback(address from, address to, int256 value, uint256 transactionID, IAsyncTransferCallback callbackContract) external;

    /// @dev Shorthand for transferBatchFromAndCallback with the registered SDC as `from` for every leg.
    function transferBatchAndCallback(address[] calldata to, int256[] calldata values, uint256 transactionID, IAsyncTransferCallback callbackContract) external;

    /**
     * @dev Request an atomic batch. Each index of the equal-length, nonempty
     *      arrays specifies one signed transfer under the same rules.
     */
    function transferBatchFromAndCallback(address[] calldata from, address[] calldata to, int256[] calldata values, uint256 transactionID, IAsyncTransferCallback callbackContract) external;
}
