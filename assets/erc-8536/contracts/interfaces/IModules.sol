// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {STRTypes as T} from "../STRTypes.sol";

/// @title  IObligationSource — reads the task (or other obligation) a call is bound to.
/// @notice A source answers from the task contract alone, never from the caller. The reference
///         source reads a token-bound task tender: its publisher is the task's update authority,
///         its version and content hash come from the task binding, and cancellation from the tender.
interface IObligationSource {
    /// Current state of the reference's task. `exists` false when the task cannot be read.
    function status(T.TaskRef calldata task) external view returns (bool exists, uint64 version, bytes32 taskHash, bool cancelled);
    /// The account that may name recruiters for this task (the task's publisher).
    function publisherOf(T.TaskRef calldata task) external view returns (address);
    function supportsInterface(bytes4 interfaceId) external view returns (bool);
}

/// @title  IScreeningModule — the automatic part of screening.
/// @notice PASS admits the assent to the pool, FAIL refuses it, DEFERRED records it outside the
///         pool until a re-screen passes; a module MUST be a view and MUST NOT revert on an
///         account it cannot evaluate — it answers DEFERRED with a reason instead.
interface IScreeningModule {
    function screen(bytes32 roundId, bytes32 roleId, address account, bytes32 dataHash)
        external view returns (T.Screen verdict, bytes32 reasonRef);
    function supportsInterface(bytes4 interfaceId) external view returns (bool);
}

/// @title  ISelectionModule — a rule that orders a frozen pool.
/// @notice When a BATCH round's pool freezes, the kernel calls `snapshot` once with the frozen pool
///         (placement ids in assent order, screened PASS, not expired). A module whose ordering reads
///         anything that can change after the freeze (scores, reputation, balances) MUST copy those
///         inputs for the round here and rank on the copy; `inputsRoot` commits to the inputs `rank`
///         will use and is recorded with the pool. `rank` returns the same pool in rank order, every id
///         once, none from outside it, and MUST be a view that depends only on the round, the pool, the
///         kernel's records fixed at the freeze and the module's snapshot for the round, so that anyone
///         can recompute the order later. The kernel applies the role quotas to the order and records
///         its hash as the round's `rankRoot`.
interface ISelectionModule {
    function snapshot(bytes32 roundId, bytes32[] calldata pool) external returns (bytes32 inputsRoot);
    function rank(bytes32 roundId, bytes32[] calldata pool) external view returns (bytes32[] memory ordered);
    function supportsInterface(bytes4 interfaceId) external view returns (bool);
}

/// @title  IBondModule — optional economic guarantee behind a delivered placement.
/// @notice The kernel asks the module to lock at delivery and tells it when a placement ends.
///         The module holds the funds and is the authority on amounts; the kernel records facts.
interface IBondModule {
    /// Called by the kernel at delivery. MUST revert when the account's deposit for the placement
    /// does not meet the module's requirement for `termsHash`.
    function lock(bytes32 placementId, address account, bytes32 termsHash) external;
    /// Called by the kernel when a delivered placement is superseded or its call is retired.
    function release(bytes32 placementId) external;
    function lockedOf(bytes32 placementId) external view returns (uint256);
    function supportsInterface(bytes4 interfaceId) external view returns (bool);
}
