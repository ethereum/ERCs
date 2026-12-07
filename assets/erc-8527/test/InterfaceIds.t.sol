// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC8527} from "../contracts/spec/IERC8527.sol";
import {IERC8527Freezable} from "../contracts/spec/IERC8527Freezable.sol";
import {IERC8527Classified} from "../contracts/spec/IERC8527Classified.sol";
import {IERC8527Acceptance} from "../contracts/spec/IERC8527Acceptance.sol";
import {IERC8527DefragmentationFor} from "../contracts/spec/IERC8527DefragmentationFor.sol";

/// @dev The interface ids written in the draft must equal the ones the compiler computes. contracts/spec/ follows
///      the draft, and the reference implementation declares these same ids.
contract InterfaceIdsTest is Test {
    function test_specInterfaceIds() public pure {
        // The two consolidation functions belong to the core interface; there is no separate interface id for
        // consolidation.
        assertEq(type(IERC8527).interfaceId, bytes4(0x8fbd0cc8));
        assertEq(type(IERC8527Freezable).interfaceId, bytes4(0xe3076627));
        assertEq(type(IERC8527Classified).interfaceId, bytes4(0xb62c1e43));
        assertEq(type(IERC8527DefragmentationFor).interfaceId, bytes4(0xfddc4edb));
        // The four ids above do not depend on the standard's name: no function of these interfaces has it
        // in its name. The acceptance id below does.
        assertEq(type(IERC8527Acceptance).interfaceId, bytes4(0x3fbf9755));
        // The value a recipient returns to accept is the selector of this function (clause 2 of "Acceptance
        // check" in the draft), which is also the interface id above.
        assertEq(IERC8527Acceptance.acceptsERC8527Transfer.selector, bytes4(0x3fbf9755));
    }

    /// @dev The ERC-165 identifier of the acceptance check is an agreed value that corresponds to no interface block:
    ///      it is the selector of the error ERC8527TransferRefused(address,address,uint256) ("Acceptance check" in
    ///      the draft).
    function test_declaredInterfaceIds() public pure {
        assertEq(IERC8527.ERC8527TransferRefused.selector, bytes4(0xde7278e5));
        assertEq(
            IERC8527.ERC8527TransferRefused.selector,
            bytes4(keccak256("ERC8527TransferRefused(address,address,uint256)"))
        );
        // The two identifiers differ: a token that supports the acceptance check does not thereby declare the
        // recipient's interface.
        assertTrue(bytes4(0xde7278e5) != type(IERC8527Acceptance).interfaceId);
    }
}
