// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

/// @title  ITaskKernel — the subset of the token-bound task tender kernel interface (TASK-KERNEL
///         v3.0) read by the task obligation source. Struct layout copied verbatim from that kernel.
///         Informative: the source, not the recruitment registry, depends on it.
interface ITaskKernel {
    struct TaskBinding {
        bytes32 tdHash;
        bytes32 taskHash;
        uint64  version;
    }

    function taskOf(uint256 tokenId) external view returns (TaskBinding memory);
    function updateAuthorityOf(uint256 tokenId) external view returns (address);
    function isTaskFrozen(uint256 tokenId) external view returns (bool);
    function isTenderCancelled(uint256 tokenId) external view returns (bool);
}
