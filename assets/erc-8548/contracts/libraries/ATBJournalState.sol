// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {ChartAccount, Seal} from "../ATBTypes.sol";

struct Movement {
    uint256 debit;
    uint256 credit;
}

struct QuantityMovement {
    uint256 inQty;
    uint256 outQty;
    uint256 mintQty;
    uint256 burnQty;
    int256 adjustQty;
    int256 internalNet;
}

struct Holding {
    bytes32 accountId;
    bytes32 seriesId;
    bool exists;
}

/// @notice Storage of the ATB journal. Kept in one struct so that posting and sealing can live in an external
///         library: the journal's runtime code then stays within the per-transaction gas limit of networks that
///         price code deposit high.
struct JournalState {
    // charts
    mapping(bytes32 => ChartAccount[]) chartAccounts;
    mapping(bytes32 => mapping(bytes32 => uint256)) chartIndex; // chartId => accountId => index + 1
    // streams
    mapping(uint256 => bytes32) chartOf;
    mapping(uint256 => uint32) revisionOf;
    mapping(uint256 => uint32) sealedThrough; // highest period sealed as a first version
    mapping(uint256 => mapping(bytes32 => bool)) postingRefUsed;
    mapping(uint256 => mapping(bytes32 => bool)) correctionUsed;
    mapping(uint256 => mapping(uint32 => bytes32[])) postings;
    mapping(uint256 => mapping(uint32 => Seal)) seals;
    // amounts: current balance and per-period movements / closing snapshots
    mapping(uint256 => mapping(bytes32 => int256)) balance;
    mapping(uint256 => mapping(uint32 => mapping(bytes32 => Movement))) mov;
    mapping(uint256 => mapping(uint32 => mapping(bytes32 => int256))) closingAt;
    // quantities: holdings sorted by (accountId, seriesId), current balance, per-period movements / snapshots
    mapping(uint256 => bytes32[]) holdingKeys;
    mapping(uint256 => mapping(bytes32 => Holding)) holdings;
    mapping(uint256 => mapping(bytes32 => int256)) qbalance;
    mapping(uint256 => mapping(uint32 => mapping(bytes32 => QuantityMovement))) qmov;
    mapping(uint256 => mapping(uint32 => mapping(bytes32 => int256))) qclosingAt;
}
