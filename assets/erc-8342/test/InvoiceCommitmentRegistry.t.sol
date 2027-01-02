// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";

import {InvoiceCommitmentRegistry} from "../InvoiceCommitmentRegistry.sol";
import {InvoiceCommitmentTypes} from "../InvoiceCommitmentTypes.sol";
import {InvoiceHasher} from "../InvoiceHasher.sol";

contract HasherHarness {
    function hashInvoiceStruct(InvoiceCommitmentTypes.Invoice calldata inv) external pure returns (bytes32) {
        return InvoiceHasher.hashInvoiceStruct(inv);
    }

    function invoiceTypeHash() external pure returns (bytes32) {
        return InvoiceHasher.INVOICE_TYPEHASH;
    }
}

/// @dev Compile with the optimizer enabled; without it, passing Invoice from memory is stack too deep.
contract InvoiceCommitmentRegistryTest is Test {
    InvoiceCommitmentTypes.PayloadMode constant OFF = InvoiceCommitmentTypes.PayloadMode.OffChain;
    InvoiceCommitmentTypes.PayloadMode constant ENC = InvoiceCommitmentTypes.PayloadMode.EncryptedOnChain;

    // Values from ../test-vector.json
    address constant VECTOR_REGISTRAR = 0xCcCCccccCCCCcCCCCCCcCcCccCcCCCcCcccccccC;
    bytes32 constant VECTOR_TYPE_HASH = 0xfdae289aa527d226e64a4e0d1bedc00808883b8c2556d63832880eefd418d3fd;
    bytes32 constant VECTOR_DOMAIN_SEPARATOR = 0x467bfe7d9ceda2584b60ada7083e181963441ad6470f336ed6aa8d83bf42d10d;
    bytes32 constant VECTOR_STRUCT_HASH = 0x7f2e29a566404b02ed030f9fd9ad067fcc606a416371751d763b5218309f7e09;
    bytes32 constant VECTOR_INVOICE_HASH = 0xb2320b9206ce6cd894f62fd964870a0b3e32bb210b3d2b76cd78f6e75960d5a1;
    bytes constant VECTOR_SIGNATURE =
        hex"11942c41af58aa23d5fad1e7e309ba4e29b3bde1252402cb13198184855f710158219583d98aada54d235fbf324b99b68f5e75ff79aa261c3c469912c6e7dbcf1c";

    InvoiceCommitmentRegistry registry;
    HasherHarness hasher;
    address issuer;
    uint256 issuerKey;
    address recipient = makeAddr("recipient");
    address attacker = makeAddr("attacker");

    bytes32 constant STRUCT_HASH = keccak256("invoice struct hash");
    bytes32 constant TX_REF = keccak256("payment tx");

    event InvoiceCommitted(
        bytes32 indexed invoiceHash,
        address indexed issuer,
        address indexed recipient,
        bytes32 paymentTxRef,
        uint256 paymentLogIndex,
        InvoiceCommitmentTypes.PayloadMode payloadMode,
        string uri,
        bytes encryptedPayload,
        bytes issuerSignature
    );

    function setUp() public {
        registry = new InvoiceCommitmentRegistry();
        hasher = new HasherHarness();
        (issuer, issuerKey) = makeAddrAndKey("issuer");
    }

    function _digest(bytes32 structHash) internal view returns (bytes32) {
        return keccak256(abi.encodePacked("\x19\x01", registry.domainSeparator(), structHash));
    }

    function _sign(uint256 key, bytes32 structHash) internal view returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, _digest(structHash));
        return abi.encodePacked(r, s, v);
    }

    function test_commitByRecipient() public {
        bytes memory sig = _sign(issuerKey, STRUCT_HASH);
        bytes32 expected = _digest(STRUCT_HASH);
        vm.expectEmit(address(registry));
        emit InvoiceCommitted(expected, issuer, recipient, TX_REF, 3, OFF, "uri", "", sig);
        vm.prank(recipient);
        bytes32 h = registry.commitInvoice(STRUCT_HASH, issuer, recipient, TX_REF, 3, OFF, "uri", "", sig);
        assertEq(h, expected);
        (address i, bytes32 ref, uint256 idx) = registry.getCommitment(h, recipient);
        assertEq(i, issuer);
        assertEq(ref, TX_REF);
        assertEq(idx, 3);
    }

    function test_commitByIssuer() public {
        bytes memory sig = _sign(issuerKey, STRUCT_HASH);
        vm.prank(issuer);
        registry.commitInvoice(STRUCT_HASH, issuer, recipient, TX_REF, 0, OFF, "", "", sig);
    }

    function test_unknownCommitmentReturnsZero() public view {
        (address i, bytes32 ref, uint256 idx) = registry.getCommitment(STRUCT_HASH, recipient);
        assertEq(i, address(0));
        assertEq(ref, bytes32(0));
        assertEq(idx, 0);
    }

    function test_revertWhen_thirdPartyCommitsForRecipient() public {
        bytes memory sig = _sign(issuerKey, STRUCT_HASH);
        vm.expectRevert(abi.encodeWithSelector(InvoiceCommitmentRegistry.UnauthorizedCaller.selector, attacker));
        vm.prank(attacker);
        registry.commitInvoice(STRUCT_HASH, issuer, recipient, TX_REF, 0, OFF, "", "", sig);
    }

    /// A copied signature lets anyone commit under their own address, but that neither
    /// blocks nor alters the commitment of the invoice's recipient.
    function test_frontRunUnderOtherRecipientDoesNotBlock() public {
        bytes memory sig = _sign(issuerKey, STRUCT_HASH);
        vm.prank(attacker);
        bytes32 h = registry.commitInvoice(STRUCT_HASH, issuer, attacker, keccak256("other"), 9, OFF, "", "", sig);
        (address before_,,) = registry.getCommitment(h, recipient);
        assertEq(before_, address(0));

        vm.prank(recipient);
        registry.commitInvoice(STRUCT_HASH, issuer, recipient, TX_REF, 1, OFF, "", "", sig);
        (address i, bytes32 ref, uint256 idx) = registry.getCommitment(h, recipient);
        assertEq(i, issuer);
        assertEq(ref, TX_REF);
        assertEq(idx, 1);
    }

    function test_revertWhen_committedTwice() public {
        bytes memory sig = _sign(issuerKey, STRUCT_HASH);
        vm.prank(recipient);
        bytes32 h = registry.commitInvoice(STRUCT_HASH, issuer, recipient, TX_REF, 0, OFF, "", "", sig);
        vm.expectRevert(
            abi.encodeWithSelector(InvoiceCommitmentRegistry.InvoiceAlreadyCommitted.selector, h, recipient)
        );
        vm.prank(issuer);
        registry.commitInvoice(STRUCT_HASH, issuer, recipient, TX_REF, 1, OFF, "", "", sig);
    }

    function test_revertWhen_signedByOther() public {
        (, uint256 otherKey) = makeAddrAndKey("other");
        bytes memory sig = _sign(otherKey, STRUCT_HASH);
        vm.expectRevert(InvoiceCommitmentRegistry.InvalidSignature.selector);
        vm.prank(recipient);
        registry.commitInvoice(STRUCT_HASH, issuer, recipient, TX_REF, 0, OFF, "", "", sig);
    }

    function test_revertWhen_signedForOtherRegistrar() public {
        bytes memory sig = _sign(issuerKey, STRUCT_HASH);
        InvoiceCommitmentRegistry other = new InvoiceCommitmentRegistry();
        vm.expectRevert(InvoiceCommitmentRegistry.InvalidSignature.selector);
        vm.prank(recipient);
        other.commitInvoice(STRUCT_HASH, issuer, recipient, TX_REF, 0, OFF, "", "", sig);
    }

    function test_payloadModes() public {
        bytes memory sig = _sign(issuerKey, STRUCT_HASH);
        vm.startPrank(recipient);
        vm.expectRevert(InvoiceCommitmentRegistry.EncryptedPayloadForbidden.selector);
        registry.commitInvoice(STRUCT_HASH, issuer, recipient, TX_REF, 0, OFF, "", hex"01", sig);
        vm.expectRevert(InvoiceCommitmentRegistry.EncryptedPayloadRequired.selector);
        registry.commitInvoice(STRUCT_HASH, issuer, recipient, TX_REF, 0, ENC, "", "", sig);
        registry.commitInvoice(STRUCT_HASH, issuer, recipient, TX_REF, 0, ENC, "", hex"01", sig);
    }

    function test_vector() public view {
        InvoiceCommitmentTypes.Invoice memory inv = _vectorInvoice();
        assertEq(hasher.invoiceTypeHash(), VECTOR_TYPE_HASH);
        assertEq(hasher.hashInvoiceStruct(inv), VECTOR_STRUCT_HASH);
        assertEq(
            keccak256(abi.encodePacked("\x19\x01", VECTOR_DOMAIN_SEPARATOR, VECTOR_STRUCT_HASH)), VECTOR_INVOICE_HASH
        );
        assertEq(ECDSA.recover(VECTOR_INVOICE_HASH, VECTOR_SIGNATURE), inv.issuer);
    }

    /// Commits the vector on a registrar at the address and chain it was signed for.
    function test_vectorCommits() public {
        vm.chainId(11155111);
        deployCodeTo("InvoiceCommitmentRegistry.sol:InvoiceCommitmentRegistry", VECTOR_REGISTRAR);
        InvoiceCommitmentRegistry r = InvoiceCommitmentRegistry(VECTOR_REGISTRAR);
        InvoiceCommitmentTypes.Invoice memory inv = _vectorInvoice();
        assertEq(r.domainSeparator(), VECTOR_DOMAIN_SEPARATOR);
        vm.prank(inv.recipient);
        bytes32 h =
            r.commitInvoice(VECTOR_STRUCT_HASH, inv.issuer, inv.recipient, TX_REF, 0, OFF, "", "", VECTOR_SIGNATURE);
        assertEq(h, VECTOR_INVOICE_HASH);
    }

    function _vectorInvoice() internal pure returns (InvoiceCommitmentTypes.Invoice memory inv) {
        inv.invoiceId = "A-00000001";
        inv.issueDate = 1781967600;
        inv.dueDate = 1784559600;
        inv.paymentTerms = "Net 30";
        inv.issuer = 0x1338566630E50C33027722C9Be9C4B0B5d3A0c69;
        inv.issuerTaxId = InvoiceCommitmentTypes.TaxIdentity("MX-RFC", "CLIX850101AB1");
        inv.recipient = 0x03Db40Dd9E316be8565f34312667Bb7BaCD021dd;
        inv.recipientTaxId = InvoiceCommitmentTypes.TaxIdentity("MX-RFC", "EMP010101AB1");
        inv.paymentToken = 0x3Af7F644A147F75004E022a8623bf14FEb9AFf6d;
        inv.paymentAmount = 858000000;
        inv.fiatCurrency = "USD";
        inv.fiatAmountMilliUnits = 858000;
        inv.fxRateScaled = 100000000;
        inv.fxTimestamp = 1781967600;
        inv.jurisdiction = "MX";
        inv.nonce = 111988403478588315056925014945870799476414070605947860570734622184553906598122;

        uint256[] memory taxRefs = new uint256[](3);
        taxRefs[1] = 1;
        taxRefs[2] = 2;
        inv.taxes = new InvoiceCommitmentTypes.TaxEntry[](3);
        inv.taxes[0] = InvoiceCommitmentTypes.TaxEntry("IVA", "MX-IVA-16", 160000, 900000, 144000);
        inv.taxes[1] = InvoiceCommitmentTypes.TaxEntry("WITHHOLDING", "MX-ISR-10", 100000, 900000, 90000);
        inv.taxes[2] = InvoiceCommitmentTypes.TaxEntry("WITHHOLDING", "MX-IVA-RET", 106667, 900000, 96000);
        inv.lineItems = new InvoiceCommitmentTypes.LineItem[](1);
        inv.lineItems[0] = InvoiceCommitmentTypes.LineItem("Consulting services", 1000, "EA", 1000000, 1000000, taxRefs);
        inv.allowanceCharges = new InvoiceCommitmentTypes.AllowanceCharge[](1);
        inv.allowanceCharges[0] = InvoiceCommitmentTypes.AllowanceCharge(false, "95", "Discount", 100000, taxRefs);
    }
}
