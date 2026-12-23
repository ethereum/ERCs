// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {ITradeDocumentEncumbranceRegistry as IRegistry} from "../contracts/ITradeDocumentEncumbranceRegistry.sol";

/// Example of a lending contract that uses any registry through the interface.
/// Somebody reviews the existing records off-chain and passes a digest of them for each key.
/// The pool checks that nothing has changed since the review, files and pays, all in one transaction.
/// Left out: extending, adding documents and releasing.
contract InvoicePool {
    IRegistry public immutable registry;
    address public immutable manager;

    error ChangedSinceReview(bytes32 documentKey);

    constructor(IRegistry registry_) payable {
        registry = registry_;
        manager = msg.sender;
    }

    /// Changes when a record is filed under the key, released, or transferred.
    function digest(bytes32 documentKey) public view returns (bytes32 d) {
        uint256 count = registry.encumbranceCount(documentKey);
        for (uint256 i = 0; i < count; ++i) {
            uint256 id = registry.encumbranceAt(documentKey, i);
            IRegistry.Encumbrance memory e = registry.encumbrance(id);
            d = keccak256(abi.encode(d, id, e.claimant, e.releasedAt));
        }
    }

    /// `lookedUp` are keys that are checked and not filed, such as those of the year before and after.
    /// `reviewed` has one digest for each document key and then one for each key in `lookedUp`.
    function fund(
        bytes32[] calldata documentKeys,
        bytes32[] calldata lookedUp,
        bytes32[] calldata reviewed,
        address payable borrower,
        uint256 amount,
        uint64 due
    ) external returns (uint256 recordId) {
        require(msg.sender == manager, "manager only");
        uint256 filed = documentKeys.length;
        require(reviewed.length == filed + lookedUp.length, "one digest per key");
        for (uint256 i = 0; i < reviewed.length; ++i) {
            bytes32 key = i < filed ? documentKeys[i] : lookedUp[i - filed];
            if (digest(key) != reviewed[i]) revert ChangedSinceReview(key);
        }
        recordId = registry.fileEncumbrance(documentKeys, 10_000, due, 0);
        (bool ok,) = borrower.call{value: amount}("");
        require(ok, "payment failed");
    }
}
