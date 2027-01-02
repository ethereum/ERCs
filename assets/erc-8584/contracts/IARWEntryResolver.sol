// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

interface IERC165 {
    function supportsInterface(bytes4 interfaceId) external view returns (bool);
}

/// @title Agent Random Walk entry resolver, read side
/// @notice Resolves an environment identifier to the current entry of that
///         environment. An environment is referenced from outside as
///         (chainId, resolver, environmentId). This interface is the only
///         onchain surface a walker's client needs.
/// @dev    ERC-165 identifier: 0x8e97da7e
///         (resolve(bytes32) ^ controllerOf(bytes32); the inherited
///         supportsInterface is not part of it). A resolver answers true
///         for this identifier and for 0x01ffc9a7.
///
///         Status encoding
///           0  UNSET      never published; version is 0
///           1  ACTIVE     the descriptor may be fetched and used
///           2  SUSPENDED  currently not offered; the last descriptor is kept
///           3  RETIRED    permanently withdrawn; the identifier is never reused
interface IARWEntryResolver is IERC165 {
    /// @notice Emitted on every change of an entry, carrying the complete new
    ///         state, so that the history of an entry can be rebuilt from logs.
    /// @param environmentId    The stable identifier of the environment.
    /// @param version          The new version. Starts at 1 and grows by one
    ///                         with every change.
    /// @param status           The new status, encoded as above.
    /// @param descriptorDigest SHA-256 of the octets of the descriptor
    ///                         document, or zero when retired.
    /// @param descriptorURI    Where the descriptor document is retrieved,
    ///                         or empty when retired.
    /// @param controller       The account that may change the entry after
    ///                         this event, or the zero address if none can.
    event EntryChanged(
        bytes32 indexed environmentId,
        uint64 indexed version,
        uint8 status,
        bytes32 descriptorDigest,
        string descriptorURI,
        address indexed controller
    );

    /// @notice Returns the current entry of an environment.
    /// @dev    MUST NOT revert for any input. An identifier that was never
    ///         published returns (0, 0, bytes32(0), "").
    function resolve(bytes32 environmentId)
        external
        view
        returns (uint8 status, uint64 version, bytes32 descriptorDigest, string memory descriptorURI);

    /// @notice Returns the account that may currently change the entry, or the
    ///         zero address if no account can (unset, retired or immutable).
    function controllerOf(bytes32 environmentId) external view returns (address controller);
}
