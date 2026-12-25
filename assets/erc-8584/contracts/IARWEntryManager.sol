// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

/// @title Agent Random Walk entry resolver, management side (optional)
/// @notice One way to publish and maintain entries. A resolver MAY manage its
///         entries differently, as long as it keeps the rules stated in the
///         specification: only the current controller changes an entry, every
///         change advances the version by one and emits EntryChanged, a change
///         of controller suspends an active entry until the new controller
///         takes it over, and a retired identifier is never reused.
/// @dev    ERC-165 identifier: 0x02ee7353.
interface IARWEntryManager {
    /// @notice Publishes a new environment under an identifier that was never
    ///         used in this resolver. The caller becomes the controller, the
    ///         version becomes 1 and the status ACTIVE.
    function create(bytes32 environmentId, bytes32 descriptorDigest, string calldata descriptorURI) external;

    /// @notice Replaces the descriptor of an ACTIVE or SUSPENDED entry and
    ///         makes it ACTIVE.
    function update(bytes32 environmentId, bytes32 descriptorDigest, string calldata descriptorURI) external;

    /// @notice Makes an ACTIVE entry SUSPENDED. The descriptor is kept.
    function suspend(bytes32 environmentId) external;

    /// @notice Makes a SUSPENDED entry ACTIVE with the descriptor it holds.
    ///         After a change of controller this is how the new controller
    ///         takes the existing descriptor over.
    function resume(bytes32 environmentId) external;

    /// @notice Withdraws an entry for good. The identifier cannot be used
    ///         again in this resolver.
    function retire(bytes32 environmentId) external;

    /// @notice Hands the right to change the entry to another account. An
    ///         ACTIVE entry becomes SUSPENDED until the new controller calls
    ///         resume or update.
    function transferControl(bytes32 environmentId, address newController) external;
}
