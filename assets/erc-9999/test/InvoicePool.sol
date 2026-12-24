// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {ITradeDocumentEncumbranceRegistry as IRegistry} from "../contracts/ITradeDocumentEncumbranceRegistry.sol";

/// Example of a lending contract that uses any registry through the interface.
/// Somebody reviews the existing records off-chain and passes what was seen.
/// The pool checks that nothing has changed since the review, files and pays, all in one transaction.
/// It does not read every record under a key. Anyone can file and no record is removed,
/// so their number has no limit, and reading all of them could take more gas than a transaction has.
/// Left out: extending, adding documents and releasing.
contract InvoicePool {
    /// What was seen at the review.
    /// `counts` has the number of records under each document key and then under each key in `lookedUp`.
    /// `records` are the records that the pool reads again, and `seen` is what `seen()` returned for each.
    /// The reviewer chooses them, so the cost does not grow with the number of records under a key.
    struct Review {
        uint256[] counts;
        uint256[] records;
        bytes32[] seen;
    }

    IRegistry public immutable registry;
    address public immutable manager;

    /// A record was filed under the key, or the key was added to a record.
    error ChangedSinceReview(bytes32 documentKey);
    /// The record was released or transferred.
    error RecordChangedSinceReview(uint256 recordId);

    constructor(IRegistry registry_) payable {
        registry = registry_;
        manager = msg.sender;
    }

    /// Changes when the record is released or transferred.
    function seen(uint256 recordId) public view returns (bytes32) {
        IRegistry.Encumbrance memory e = registry.encumbrance(recordId);
        return keccak256(abi.encode(e.claimant, e.releasedAt));
    }

    /// `lookedUp` are keys that are checked and not filed, such as those of the year before and after.
    function fund(
        bytes32[] calldata documentKeys,
        bytes32[] calldata lookedUp,
        Review calldata reviewed,
        address payable borrower,
        uint256 amount,
        uint64 due
    ) external returns (uint256 recordId) {
        require(msg.sender == manager, "manager only");
        uint256 filed = documentKeys.length;
        require(reviewed.counts.length == filed + lookedUp.length, "one count per key");
        require(reviewed.seen.length == reviewed.records.length, "one digest per record");
        // The list under a key only grows and the record at an index does not change,
        // so an equal count means the same records.
        for (uint256 i = 0; i < reviewed.counts.length; ++i) {
            bytes32 key = i < filed ? documentKeys[i] : lookedUp[i - filed];
            if (registry.encumbranceCount(key) != reviewed.counts[i]) revert ChangedSinceReview(key);
        }
        for (uint256 i = 0; i < reviewed.records.length; ++i) {
            uint256 id = reviewed.records[i];
            if (seen(id) != reviewed.seen[i]) revert RecordChangedSinceReview(id);
        }
        recordId = registry.fileEncumbrance(documentKeys, 10_000, due, 0);
        (bool ok,) = borrower.call{value: amount}("");
        require(ok, "payment failed");
    }
}
