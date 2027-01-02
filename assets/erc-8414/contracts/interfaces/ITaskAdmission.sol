// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

/// @title  ITaskAdmission — optional submission policy for a task tender.
/// @notice A task contract does not implement this interface; policy contracts do, and a
///         task's admission authority (fixed at mint) points at one to restrict who may submit.
interface ITaskAdmission /* own ERC-165 id */ {
    /// @notice Decide whether a submission may be made. MUST be a view: the task contract
    ///         calls it with STATICCALL and a fixed gas limit, inside submitFulfillment and
    ///         before any slot or reward is reserved. Anything other than a successful
    ///         32-byte `true` is a refusal.
    /// @param taskContract The calling task contract.
    /// @param tokenId      The task token being submitted against.
    /// @param submitter    msg.sender of submitFulfillment: the would-be fulfiller of record.
    /// @param resultHash   The deliverable commitment being submitted.
    /// @param taskVersion  The binding version the submission will cite (the current one).
    function admit(
        address taskContract,
        uint256 tokenId,
        address submitter,
        bytes32 resultHash,
        uint64 taskVersion
    ) external view returns (bool);
}
