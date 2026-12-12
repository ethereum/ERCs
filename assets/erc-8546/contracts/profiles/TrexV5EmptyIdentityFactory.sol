// SPDX-License-Identifier: BSD-3-Clause
pragma solidity 0.8.36;

/// @notice The pinned identity-factory view surface for a Verified Full suite.
/// @dev T-REX's registry and storage resolve every wallet through their local
///      registration. The factory has no storage or registration entry point.
contract TrexV5EmptyIdentityFactory {
    function getIdentity(bytes calldata) external pure returns (address) {
        return address(0);
    }

    function getIdentityIncludingRevoked(bytes calldata) external pure returns (address identity, uint8 status) {
        return (address(0), 0);
    }

    function identityTypeOf(address) external pure returns (uint256) {
        return 0;
    }
}
