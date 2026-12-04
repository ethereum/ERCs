// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {STRTypes as T} from "../STRTypes.sol";
import {ISelectionModule} from "../interfaces/IModules.sol";
import {IRecruitmentRegistry} from "../interfaces/IRecruitmentRegistry.sol";

/// @title  AscendingBidSelection — a RANKED rule: lowest `bid` first, ties by assent order.
/// @notice A pure ordering over the frozen pool. Anyone can recompute it from the pool root and the
///         placements' recorded bids, which is what makes the selection replayable. Insertion sort:
///         the pool of a batch round is small by construction (the round's quotas bound what is
///         worth applying for); a deployment expecting large pools would use a module that ranks
///         off-chain and proves the order.
contract AscendingBidSelection is ISelectionModule {
    IRecruitmentRegistry public immutable registry;

    constructor(IRecruitmentRegistry registry_) { registry = registry_; }

    function rank(bytes32, bytes32[] calldata pool) external view returns (bytes32[] memory ordered) {
        uint256 n = pool.length;
        ordered = new bytes32[](n);
        uint256[] memory bids = new uint256[](n);
        for (uint256 i = 0; i < n; i++) {
            bytes32 id = pool[i];
            uint256 b = registry.getPlacement(id).bid;
            uint256 j = i;
            while (j > 0 && bids[j - 1] > b) { ordered[j] = ordered[j - 1]; bids[j] = bids[j - 1]; j--; }
            ordered[j] = id; bids[j] = b;
        }
    }

    function supportsInterface(bytes4 id) external pure returns (bool) {
        return id == type(ISelectionModule).interfaceId || id == 0x01ffc9a7;
    }
}
