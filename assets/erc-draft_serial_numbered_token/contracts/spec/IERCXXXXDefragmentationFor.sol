// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

/// @title Serial-Numbered Fungible Tokens, optional on-behalf defragmentation extension
/// @dev A compliant contract MUST also implement IERCXXXX.
interface IERCXXXXDefragmentationFor /* is IERCXXXX */ {
    /// @notice Gives the units with the serials in the slices `(starts[i], amounts[i])`, held by
    ///         `account`, new consecutive serials starting at `newStart`.
    /// @dev MUST revert if `account` is the caller, or if the caller may not defragment for
    ///      `account`. Otherwise the requirements of `defragmentSlices` apply, with `account` in
    ///      place of the caller as the holder.
    function defragmentSlicesFor(address account, uint256[] calldata starts, uint256[] calldata amounts)
        external
        returns (uint256 newStart);

    /// @notice Whether `operator` may call `defragmentSlicesFor` for `account`.
    /// @dev MUST return false if `operator == account`.
    function canDefragmentFor(address operator, address account) external view returns (bool);
}
