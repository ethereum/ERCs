// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.26;

import {InvoiceCommitmentTypes} from "./InvoiceCommitmentTypes.sol";

/// @title InvoiceHasher
/// @notice EIP-712 struct-hash computation for the Invoice typed data of ERC-8342.
/// @dev Type strings here MUST stay byte-identical to those used by off-chain signers,
///      otherwise computed digests will diverge. The registrar does not use this library:
///      sending an Invoice to a contract in a transaction would publish its content.
library InvoiceHasher {
    bytes32 internal constant TAX_IDENTITY_TYPEHASH = keccak256(
        "TaxIdentity(string scheme,string id)"
    );

    bytes32 internal constant TAX_ENTRY_TYPEHASH = keccak256(
        "TaxEntry(string taxType,string taxScheme,uint256 rateBps,uint256 baseAmountMilliUnits,uint256 taxAmountMilliUnits)"
    );

    bytes32 internal constant LINE_ITEM_TYPEHASH = keccak256(
        "LineItem(string description,uint256 quantityScaled,string unit,uint256 unitPriceMilliUnits,uint256 lineTotalMilliUnits,uint256[] taxRefIndexes)"
    );

    bytes32 internal constant ALLOWANCE_CHARGE_TYPEHASH = keccak256(
        "AllowanceCharge(bool isCharge,string reasonCode,string reason,uint256 amountMilliUnits,uint256[] taxRefIndexes)"
    );

    /// @dev Composite type string follows EIP-712 ordering: the primary type is
    ///      written first, then referenced types in alphabetical order.
    bytes32 internal constant INVOICE_TYPEHASH = keccak256(
        "Invoice(string invoiceId,uint256 issueDate,uint256 dueDate,string paymentTerms,string purchaseOrderRef,address issuer,TaxIdentity issuerTaxId,address recipient,TaxIdentity recipientTaxId,address paymentToken,uint256 paymentAmount,string fiatCurrency,uint256 fiatAmountMilliUnits,uint256 fxRateScaled,address fxOracle,uint256 fxTimestamp,TaxEntry[] taxes,LineItem[] lineItems,AllowanceCharge[] allowanceCharges,string jurisdiction,bytes regulatoryData,uint256 nonce)"
        "AllowanceCharge(bool isCharge,string reasonCode,string reason,uint256 amountMilliUnits,uint256[] taxRefIndexes)"
        "LineItem(string description,uint256 quantityScaled,string unit,uint256 unitPriceMilliUnits,uint256 lineTotalMilliUnits,uint256[] taxRefIndexes)"
        "TaxEntry(string taxType,string taxScheme,uint256 rateBps,uint256 baseAmountMilliUnits,uint256 taxAmountMilliUnits)"
        "TaxIdentity(string scheme,string id)"
    );

    function hashInvoiceStruct(InvoiceCommitmentTypes.Invoice calldata inv)
        internal
        pure
        returns (bytes32)
    {
        // Every encoded member is 32 bytes, so encoding in two halves and concatenating
        // equals a single abi.encode. The split avoids a stack-too-deep error.
        return keccak256(bytes.concat(_encodeHead(inv), _encodeTail(inv)));
    }

    function _encodeHead(InvoiceCommitmentTypes.Invoice calldata inv) private pure returns (bytes memory) {
        return abi.encode(
            INVOICE_TYPEHASH,
            keccak256(bytes(inv.invoiceId)),
            inv.issueDate,
            inv.dueDate,
            keccak256(bytes(inv.paymentTerms)),
            keccak256(bytes(inv.purchaseOrderRef)),
            inv.issuer,
            hashTaxIdentity(inv.issuerTaxId),
            inv.recipient,
            hashTaxIdentity(inv.recipientTaxId)
        );
    }

    function _encodeTail(InvoiceCommitmentTypes.Invoice calldata inv) private pure returns (bytes memory) {
        return abi.encode(
            inv.paymentToken,
            inv.paymentAmount,
            keccak256(bytes(inv.fiatCurrency)),
            inv.fiatAmountMilliUnits,
            inv.fxRateScaled,
            inv.fxOracle,
            inv.fxTimestamp,
            hashTaxArray(inv.taxes),
            hashLineItemArray(inv.lineItems),
            hashAllowanceChargeArray(inv.allowanceCharges),
            keccak256(bytes(inv.jurisdiction)),
            keccak256(inv.regulatoryData),
            inv.nonce
        );
    }

    function hashTaxIdentity(InvoiceCommitmentTypes.TaxIdentity calldata t)
        internal
        pure
        returns (bytes32)
    {
        return keccak256(abi.encode(
            TAX_IDENTITY_TYPEHASH,
            keccak256(bytes(t.scheme)),
            keccak256(bytes(t.id))
        ));
    }

    function hashTaxEntry(InvoiceCommitmentTypes.TaxEntry calldata t)
        internal
        pure
        returns (bytes32)
    {
        return keccak256(abi.encode(
            TAX_ENTRY_TYPEHASH,
            keccak256(bytes(t.taxType)),
            keccak256(bytes(t.taxScheme)),
            t.rateBps,
            t.baseAmountMilliUnits,
            t.taxAmountMilliUnits
        ));
    }

    function hashLineItem(InvoiceCommitmentTypes.LineItem calldata l)
        internal
        pure
        returns (bytes32)
    {
        return keccak256(abi.encode(
            LINE_ITEM_TYPEHASH,
            keccak256(bytes(l.description)),
            l.quantityScaled,
            keccak256(bytes(l.unit)),
            l.unitPriceMilliUnits,
            l.lineTotalMilliUnits,
            keccak256(abi.encodePacked(l.taxRefIndexes))
        ));
    }

    function hashAllowanceCharge(InvoiceCommitmentTypes.AllowanceCharge calldata a)
        internal
        pure
        returns (bytes32)
    {
        return keccak256(abi.encode(
            ALLOWANCE_CHARGE_TYPEHASH,
            a.isCharge,
            keccak256(bytes(a.reasonCode)),
            keccak256(bytes(a.reason)),
            a.amountMilliUnits,
            keccak256(abi.encodePacked(a.taxRefIndexes))
        ));
    }

    function hashTaxArray(InvoiceCommitmentTypes.TaxEntry[] calldata arr)
        internal
        pure
        returns (bytes32)
    {
        bytes32[] memory hashes = new bytes32[](arr.length);
        for (uint256 i = 0; i < arr.length; i++) {
            hashes[i] = hashTaxEntry(arr[i]);
        }
        return keccak256(abi.encodePacked(hashes));
    }

    function hashLineItemArray(InvoiceCommitmentTypes.LineItem[] calldata arr)
        internal
        pure
        returns (bytes32)
    {
        bytes32[] memory hashes = new bytes32[](arr.length);
        for (uint256 i = 0; i < arr.length; i++) {
            hashes[i] = hashLineItem(arr[i]);
        }
        return keccak256(abi.encodePacked(hashes));
    }

    function hashAllowanceChargeArray(InvoiceCommitmentTypes.AllowanceCharge[] calldata arr)
        internal
        pure
        returns (bytes32)
    {
        bytes32[] memory hashes = new bytes32[](arr.length);
        for (uint256 i = 0; i < arr.length; i++) {
            hashes[i] = hashAllowanceCharge(arr[i]);
        }
        return keccak256(abi.encodePacked(hashes));
    }
}
