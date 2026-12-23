// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.26;

import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {ECDSA}  from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";

import {InvoiceCommitmentTypes} from "./InvoiceCommitmentTypes.sol";

/// @title InvoiceCommitmentRegistry
/// @notice Registrar that commits EIP-712-signed invoices to on-chain payments.
/// @dev Reference implementation of ERC-8342 (Verifiable Invoice Commitment).
///      The registrar never receives the invoice, only its EIP-712 struct hash, because
///      calldata is public.
contract InvoiceCommitmentRegistry is EIP712 {
    struct CommitmentRecord {
        address issuer;
        bytes32 paymentTxRef;
        uint256 paymentLogIndex;
    }

    /// @dev Keyed by recipient as well: the registrar cannot check that `recipient` is the
    ///      one in the invoice, so a commitment under a wrong recipient must not block the
    ///      one under the right recipient.
    mapping(bytes32 invoiceHash => mapping(address recipient => CommitmentRecord)) private _commitments;

    event InvoiceCommitted(
        bytes32 indexed invoiceHash,
        address indexed issuer,
        address indexed recipient,
        bytes32 paymentTxRef,
        uint256 paymentLogIndex,
        InvoiceCommitmentTypes.PayloadMode payloadMode,
        string  uri,
        bytes   encryptedPayload,
        bytes   issuerSignature
    );

    error InvalidSignature();
    error UnauthorizedCaller(address caller);
    error InvoiceAlreadyCommitted(bytes32 invoiceHash, address recipient);
    error EncryptedPayloadRequired();
    error EncryptedPayloadForbidden();

    constructor() EIP712("VerifiableInvoiceCommitment", "1") {}

    /// @notice Commits an invoice after validating the issuer's EIP-712 signature.
    /// @param structHash EIP-712 struct hash of the Invoice, computed off-chain.
    /// @dev Only the issuer or the recipient may commit: the signature does not cover the
    ///      payment reference, payloadMode, uri or encryptedPayload.
    function commitInvoice(
        bytes32 structHash,
        address issuer,
        address recipient,
        bytes32 paymentTxRef,
        uint256 paymentLogIndex,
        InvoiceCommitmentTypes.PayloadMode payloadMode,
        string calldata uri,
        bytes calldata encryptedPayload,
        bytes calldata issuerSignature
    ) external returns (bytes32 invoiceHash) {
        if (msg.sender != issuer && msg.sender != recipient) {
            revert UnauthorizedCaller(msg.sender);
        }

        invoiceHash = _hashTypedDataV4(structHash);

        CommitmentRecord storage rec = _commitments[invoiceHash][recipient];
        if (rec.issuer != address(0)) {
            revert InvoiceAlreadyCommitted(invoiceHash, recipient);
        }
        if (payloadMode == InvoiceCommitmentTypes.PayloadMode.EncryptedOnChain) {
            if (encryptedPayload.length == 0) revert EncryptedPayloadRequired();
        } else if (encryptedPayload.length != 0) {
            revert EncryptedPayloadForbidden();
        }
        if (ECDSA.recover(invoiceHash, issuerSignature) != issuer) {
            revert InvalidSignature();
        }

        rec.issuer = issuer;
        rec.paymentTxRef = paymentTxRef;
        rec.paymentLogIndex = paymentLogIndex;

        emit InvoiceCommitted(
            invoiceHash,
            issuer,
            recipient,
            paymentTxRef,
            paymentLogIndex,
            payloadMode,
            uri,
            encryptedPayload,
            issuerSignature
        );
    }

    function getCommitment(bytes32 invoiceHash, address recipient) external view returns (
        address issuer,
        bytes32 paymentTxRef,
        uint256 paymentLogIndex
    ) {
        CommitmentRecord storage rec = _commitments[invoiceHash][recipient];
        return (rec.issuer, rec.paymentTxRef, rec.paymentLogIndex);
    }

    /// @notice Exposes the EIP-712 domain separator for off-chain signers.
    function domainSeparator() external view returns (bytes32) {
        return _domainSeparatorV4();
    }
}
