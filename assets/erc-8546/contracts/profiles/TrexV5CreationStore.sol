// SPDX-License-Identifier: BSD-3-Clause
pragma solidity 0.8.36;

/// @notice An inert bytecode store used for parts of the pinned creation code.
contract TrexV5CreationStore {
    error InvalidPartLength();

    constructor(bytes memory part) {
        if (part.length == 0 || part.length > 24_575) revert InvalidPartLength();
        bytes memory runtime = bytes.concat(hex"00", part);
        assembly ("memory-safe") { return(add(runtime, 0x20), mload(runtime)) }
    }
}
