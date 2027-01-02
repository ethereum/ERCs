// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

interface ITradeDocumentEncumbranceTransfer {
    event EncumbranceTransferOffered(uint256 indexed recordId, address indexed from, address indexed to);

    event EncumbranceTransferred(uint256 indexed recordId, address indexed from, address indexed to);

    /// Offer a record of the caller to `to`. A new offer replaces the old one;
    /// the zero address withdraws it.
    function offerEncumbrance(uint256 recordId, address to) external;

    /// Become the claimant of a record offered to the caller.
    /// `keyCount` is the number of document keys the caller has seen in the record.
    function acceptEncumbrance(uint256 recordId, uint256 keyCount) external;

    /// The account the record is offered to, or the zero address.
    function offeredTo(uint256 recordId) external view returns (address);
}
