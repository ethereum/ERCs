// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

/// @notice ERC-165 interface detection.
interface IERC165 {
    function supportsInterface(bytes4 interfaceId) external view returns (bool);
}
