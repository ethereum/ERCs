// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {TestBase, Vm} from "./Vm.sol";
import {ITradeDocumentEncumbranceRegistry as IRegistry} from "../contracts/ITradeDocumentEncumbranceRegistry.sol";
import {ITradeDocumentEncumbranceTransfer as ITransfer} from "../contracts/ITradeDocumentEncumbranceTransfer.sol";
import {TradeDocumentEncumbranceRegistry as Registry} from "../contracts/TradeDocumentEncumbranceRegistry.sol";

/// Every rule of the Specification that a contract can enforce.
contract RegistryTest is TestBase {
    Registry internal registry;

    address internal constant LENDER = address(0xA11CE);
    address internal constant OTHER = address(0xB0B);
    address internal constant BUYER = address(0xCAFE);

    bytes32 internal constant INVOICE = keccak256("invoice");
    bytes32 internal constant BILL = keccak256("bill of lading");
    bytes32 internal constant CONTRACT = keccak256("contract");
    bytes32 internal constant EVIDENCE = keccak256("evidence");
    uint64 internal constant NOW = 1_800_000_000;
    uint64 internal constant DUE = NOW + 90 days;

    function setUp() public {
        vm.warp(NOW);
        registry = new Registry(keccak256("TDE1:OPEN"), "");
    }

    function keys(bytes32 a) internal pure returns (bytes32[] memory k) {
        k = new bytes32[](1);
        k[0] = a;
    }

    function keys(bytes32 a, bytes32 b) internal pure returns (bytes32[] memory k) {
        k = new bytes32[](2);
        (k[0], k[1]) = (a, b);
    }

    function file(address who, bytes32[] memory k, uint16 share) internal returns (uint256) {
        vm.prank(who);
        return registry.fileEncumbrance(k, share, DUE, EVIDENCE);
    }

    function status(uint256 id) internal view returns (IRegistry.Status) {
        return registry.encumbrance(id).status;
    }

    // --- Filing ---

    function testFileStoresEveryField() public {
        uint256 id = file(LENDER, keys(INVOICE, BILL), 8000);
        IRegistry.Encumbrance memory e = registry.encumbrance(id);
        require(id != 0, "record id zero");
        require(e.status == IRegistry.Status.Active, "active");
        require(e.releaseReason == IRegistry.ReleaseReason.Unspecified, "no reason yet");
        eq(e.shareBps, 8000, "share");
        eq(e.claimant, LENDER, "claimant");
        eq(e.filedAt, NOW, "filedAt");
        eq(e.activeThrough, DUE, "activeThrough");
        eq(e.releasedAt, 0, "releasedAt");
        eq(e.evidence, EVIDENCE, "evidence");
        bytes32[] memory k = registry.documentKeysOf(id);
        eq(k.length, 2, "two keys");
        eq(k[0], INVOICE, "first key");
        eq(k[1], BILL, "second key");
    }

    function testFileEmitsOneEventPerDocumentKey() public {
        vm.recordLogs();
        uint256 id = file(LENDER, keys(INVOICE, BILL), 8000);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        eq(logs.length, 2, "one event per key");
        for (uint256 i = 0; i < 2; ++i) {
            eq(logs[i].topics[0], IRegistry.EncumbranceFiled.selector, "event");
            eq(logs[i].topics[1], bytes32(id), "record id");
            eq(logs[i].topics[2], i == 0 ? INVOICE : BILL, "document key");
            eq(logs[i].topics[3], bytes32(uint256(uint160(LENDER))), "claimant");
            (uint16 share, uint64 through, bytes32 evidence) = abi.decode(logs[i].data, (uint16, uint64, bytes32));
            eq(share, 8000, "share");
            eq(through, DUE, "activeThrough");
            eq(evidence, EVIDENCE, "evidence");
        }
    }

    function testFileRejectsBadInput() public {
        vm.expectRevert(abi.encodeWithSelector(Registry.NoDocumentKeys.selector));
        registry.fileEncumbrance(new bytes32[](0), 0, DUE, 0);
        vm.expectRevert(abi.encodeWithSelector(Registry.ZeroDocumentKey.selector));
        registry.fileEncumbrance(keys(INVOICE, 0), 0, DUE, 0);
        vm.expectRevert(abi.encodeWithSelector(Registry.DuplicateDocumentKey.selector, INVOICE));
        registry.fileEncumbrance(keys(INVOICE, INVOICE), 0, DUE, 0);
        vm.expectRevert(abi.encodeWithSelector(Registry.ShareAboveWhole.selector, uint16(10_001)));
        registry.fileEncumbrance(keys(INVOICE), 10_001, DUE, 0);
        vm.expectRevert(abi.encodeWithSelector(Registry.ActiveThroughInPast.selector, NOW - 1));
        registry.fileEncumbrance(keys(INVOICE), 0, NOW - 1, 0);
        eq(registry.encumbranceCount(INVOICE), 0, "nothing was recorded");
    }

    function testUndisclosedShareAndNoEndDateAreAccepted() public {
        uint256 id = registry.fileEncumbrance(keys(INVOICE), 0, type(uint64).max, 0);
        eq(registry.encumbrance(id).shareBps, 0, "share not disclosed");
        vm.warp(NOW + 36500 days);
        require(status(id) == IRegistry.Status.Active, "never lapses");
    }

    function testThirtyTwoKeysFitInOneRecord() public {
        bytes32[] memory k = new bytes32[](32);
        for (uint256 i = 0; i < 32; ++i) k[i] = keccak256(abi.encode(i));
        uint256 id = file(LENDER, k, 0);
        eq(registry.documentKeysOf(id).length, 32, "32 keys");
        eq(registry.encumbranceAt(k[31], 0), id, "last key indexed");
    }

    // --- Later changes by the claimant ---

    function testDocumentsOfTheSameDealAreAddedLater() public {
        uint256 id = file(LENDER, keys(CONTRACT), 8000);
        vm.warp(NOW + 40 days);
        vm.recordLogs();
        vm.prank(LENDER);
        registry.addDocumentKeys(id, keys(INVOICE, BILL));
        Vm.Log[] memory logs = vm.getRecordedLogs();
        eq(logs.length, 2, "one event per added key");
        eq(logs[1].topics[2], BILL, "searchable by the new key");
        eq(registry.documentKeysOf(id).length, 3, "three documents");
        eq(registry.encumbranceAt(BILL, 0), id, "found by the bill");
        eq(registry.encumbrance(id).filedAt, NOW, "filing time unchanged");
        vm.prank(LENDER);
        vm.expectRevert(abi.encodeWithSelector(Registry.DuplicateDocumentKey.selector, INVOICE));
        registry.addDocumentKeys(id, keys(INVOICE));
        vm.prank(LENDER);
        vm.expectRevert(abi.encodeWithSelector(Registry.NoDocumentKeys.selector));
        registry.addDocumentKeys(id, new bytes32[](0));
    }

    function testEndDateMovesOnlyForward() public {
        uint256 id = file(LENDER, keys(INVOICE), 0);
        vm.prank(LENDER);
        vm.expectRevert(abi.encodeWithSelector(Registry.NotLater.selector, DUE));
        registry.extendEncumbrance(id, DUE);
        vm.warp(uint256(DUE) + 10 days);
        vm.prank(LENDER);
        vm.expectRevert(abi.encodeWithSelector(Registry.ActiveThroughInPast.selector, DUE + 1 days));
        registry.extendEncumbrance(id, DUE + 1 days);
        vm.recordLogs();
        vm.prank(LENDER);
        registry.extendEncumbrance(id, DUE + 60 days);
        eq(vm.getRecordedLogs()[0].topics[0], IRegistry.EncumbranceExtended.selector, "event");
        require(status(id) == IRegistry.Status.Active, "active again");
        eq(registry.encumbrance(id).activeThrough, DUE + 60 days, "new date");
    }

    function testReleasedRecordIsFinal() public {
        uint256 id = file(LENDER, keys(INVOICE), 0);
        vm.prank(LENDER);
        registry.releaseEncumbrance(id, IRegistry.ReleaseReason.Settled);
        bytes memory refusal = abi.encodeWithSelector(Registry.AlreadyReleased.selector, id);
        vm.prank(LENDER);
        vm.expectRevert(refusal);
        registry.addDocumentKeys(id, keys(BILL));
        vm.prank(LENDER);
        vm.expectRevert(refusal);
        registry.extendEncumbrance(id, DUE + 1);
        vm.prank(LENDER);
        vm.expectRevert(refusal);
        registry.offerEncumbrance(id, BUYER);
    }

    // --- Status and release ---

    function testStatusFollowsTimeAndRelease() public {
        require(status(1) == IRegistry.Status.None, "no such record");
        uint256 id = file(LENDER, keys(INVOICE), 0);
        vm.warp(DUE);
        require(status(id) == IRegistry.Status.Active, "active on the last second");
        vm.warp(uint256(DUE) + 1);
        require(status(id) == IRegistry.Status.PastEndDate, "past the end date after it");
        vm.prank(LENDER);
        registry.releaseEncumbrance(id, IRegistry.ReleaseReason.Settled);
        require(status(id) == IRegistry.Status.Released, "a record past its end date can be released");
    }

    function testReleaseKeepsHistoryAndEmits() public {
        uint256 id = file(LENDER, keys(INVOICE, BILL), 8000);
        vm.warp(NOW + 30 days);
        vm.recordLogs();
        vm.prank(LENDER);
        registry.releaseEncumbrance(id, IRegistry.ReleaseReason.NotFunded);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        eq(logs.length, 1, "one event");
        eq(logs[0].topics[0], IRegistry.EncumbranceReleased.selector, "event");
        eq(abi.decode(logs[0].data, (uint256)), uint256(IRegistry.ReleaseReason.NotFunded), "reason in event");

        IRegistry.Encumbrance memory e = registry.encumbrance(id);
        require(e.releaseReason == IRegistry.ReleaseReason.NotFunded, "reason");
        eq(e.releasedAt, NOW + 30 days, "releasedAt");
        eq(e.filedAt, NOW, "filedAt unchanged");
        eq(registry.encumbranceCount(BILL), 1, "still listed");

        vm.prank(LENDER);
        vm.expectRevert(abi.encodeWithSelector(Registry.AlreadyReleased.selector, id));
        registry.releaseEncumbrance(id, IRegistry.ReleaseReason.Settled);
    }

    function testUnknownReasonReverts() public {
        uint256 id = file(LENDER, keys(INVOICE), 0);
        vm.prank(LENDER);
        (bool ok,) = address(registry).call(abi.encodeWithSelector(registry.releaseEncumbrance.selector, id, uint8(5)));
        require(!ok, "reason 5 is not defined");
    }

    // --- Lookup ---

    function testLookupListsEveryRecordInFilingOrder() public {
        uint256 a = file(LENDER, keys(INVOICE, BILL), 6000);
        uint256 b = file(OTHER, keys(BILL), 4000);
        uint256 c = file(LENDER, keys(BILL), 0);
        eq(registry.encumbranceCount(INVOICE), 1, "one on the invoice");
        eq(registry.encumbranceCount(BILL), 3, "three on the bill");
        eq(registry.encumbranceAt(BILL, 0), a, "filing order 0");
        eq(registry.encumbranceAt(BILL, 1), b, "filing order 1");
        eq(registry.encumbranceAt(BILL, 2), c, "filing order 2");
        vm.expectRevert();
        registry.encumbranceAt(BILL, 3);
    }

    // --- Transfer ---

    function testTransferTakesTwoSteps() public {
        uint256 id = file(LENDER, keys(INVOICE, BILL), 8000);
        vm.prank(LENDER);
        registry.offerEncumbrance(id, BUYER);
        eq(registry.offeredTo(id), BUYER, "offer visible");
        eq(registry.encumbrance(id).claimant, LENDER, "an offer changes nothing");

        vm.recordLogs();
        vm.prank(BUYER);
        registry.acceptEncumbrance(id, 2);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        eq(logs[0].topics[0], ITransfer.EncumbranceTransferred.selector, "event");
        eq(logs[0].topics[2], bytes32(uint256(uint160(LENDER))), "from");
        eq(logs[0].topics[3], bytes32(uint256(uint160(BUYER))), "to");

        IRegistry.Encumbrance memory e = registry.encumbrance(id);
        eq(e.claimant, BUYER, "new claimant");
        eq(e.filedAt, NOW, "filing time kept");
        eq(e.shareBps, 8000, "share kept");
        eq(registry.offeredTo(id), address(0), "offer used up");
        eq(registry.encumbranceCount(BILL), 1, "still one record");
    }

    // --- Introspection and key derivation ---

    function testInterfaceIdsAndScheme() public view {
        require(registry.supportsInterface(0x01ffc9a7), "ERC-165");
        require(!registry.supportsInterface(0xffffffff), "invalid id");
        require(registry.supportsInterface(type(IRegistry).interfaceId), "registry");
        require(registry.supportsInterface(type(ITransfer).interfaceId), "transfer");
        require(type(IRegistry).interfaceId == bytes4(0x72da5cb1), "identifier in the text");
        require(type(ITransfer).interfaceId == bytes4(0xd0ad1955), "identifier in the text");
        (bytes32 scheme, bytes memory publicKey) = registry.keyScheme();
        eq(scheme, keccak256("TDE1:OPEN"), "scheme");
        eq(publicKey.length, 0, "no public key");
    }

    function testOpenSchemeHasNoPublicKey() public {
        vm.expectRevert(abi.encodeWithSelector(Registry.PublicKeyDoesNotFitScheme.selector));
        new Registry(keccak256("TDE1:OPEN"), hex"02");
    }

    function testProtectedSchemeNeedsAPublicKey() public {
        bytes32 scheme = keccak256("TDE1:VOPRF-P256-SHA256");
        vm.expectRevert(abi.encodeWithSelector(Registry.PublicKeyDoesNotFitScheme.selector));
        new Registry(scheme, "");
        bytes memory key = new bytes(33);
        (, bytes memory publicKey) = new Registry(scheme, key).keyScheme();
        eq(publicKey.length, 33, "stored");
    }

    function testOpenKeysMatchTheVectors() public view {
        string memory json = vm.readFile("./vectors.json");
        uint256 checkedKeys;
        for (uint256 i = 0;; ++i) {
            string memory entry = string.concat(".keys[", vm.toString(i), "]");
            if (!vm.keyExistsJson(json, entry)) break;
            string memory documentString = vm.parseJsonString(json, string.concat(entry, ".string"));
            if (!startsWithDocument(documentString)) continue; // indicators have no open key
            bytes32 openKey = vm.parseJsonBytes32(json, string.concat(entry, ".open"));
            eq(keccak256(bytes(documentString)), openKey, documentString);
            ++checkedKeys;
        }
        eq(checkedKeys, 22, "every document string was checked");
    }

    function startsWithDocument(string memory s) internal pure returns (bool) {
        bytes memory b = bytes(s);
        bytes3 kind = bytes3(abi.encodePacked(b[5], b[6], b[7]));
        return kind == "CON" || kind == "INV" || kind == "TRN" || kind == "WHR";
    }
}
