// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

/**
 * @title IERCProtectedReceiveSignature
 * @notice Optional EIP-712 signature-based protection management extension for `IERCProtectedReceiveCore`.
 * @dev Enables 0-ETH accounts (such as recipient-derived one-off addresses, deployed smart contract wallets,
 *      or cold storage) to enable, update, or disable receive protection via a relayer or atomically
 *      within the same transaction as an initial deposit (`1. transfer` -> `2. setReceiveProtectionWithSignature`).
 */
interface IERCProtectedReceiveSignature {
    /**
     * @notice Reverted when `setReceiveProtectionWithSignature` is called after `submissionDeadline`.
     * @dev Checked against `block.timestamp > submissionDeadline`.
     * @param submissionDeadline The expired signature submission deadline timestamp.
     */
    error ExpiredReceiveProtectionSetupSignature(uint256 submissionDeadline);

    /**
     * @notice Reverted when a `setReceiveProtectionWithSignature` signature does not validate for `account`.
     * @dev Covers both invalid ECDSA recovery and failed ERC-1271 `isValidSignature` checks.
     * @param account The expected signer account.
     */
    error InvalidReceiveProtectionSetupSignature(address account);

    /**
     * @notice Returns the next sequential EIP-712 nonce for `setReceiveProtectionWithSignature` for `account`.
     * @dev Starts at `0` and increments by `1` on each successful `setReceiveProtectionWithSignature` call.
     * @param account The account to query.
     * @return The next expected sequential nonce.
     */
    function receiveProtectionSetupNonces(address account) external view returns (uint256);

    /**
     * @notice Sets `protectionLevel` for `account` using an EIP-712 signature.
     * @dev Verifies an EIP-712 signature from `account` (ECDSA or ERC-1271), consumes the sequential
     *      nonce returned by {receiveProtectionSetupNonces}, and updates `account`'s protection level.
     * @param account The account whose receive protection level is being updated.
     * @param protectionLevel The `bytes32` protection level (`bytes32(0)` disables protection).
     * @param submissionDeadline Unix timestamp after which the signature is invalid.
     * @param signature EIP-712 signature bytes (65-byte ECDSA or arbitrary-length ERC-1271).
     */
    function setReceiveProtectionWithSignature(
        address account,
        bytes32 protectionLevel,
        uint256 submissionDeadline,
        bytes calldata signature
    ) external;
}
