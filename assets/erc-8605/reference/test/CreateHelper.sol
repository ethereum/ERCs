// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";

/// @dev `vm.expectRevert(); new X(...)` ends the whole test at the first revert, so later checks in the same test never run. This helper deploys with a raw CREATE and compares the revert selector, so a test can check many bad constructor arguments in a row.
abstract contract CreateHelper is Test {
    function _expectCreateRevert(bytes memory code, bytes4 want) internal {
        address a; bytes memory r;
        assembly { a := create(0, add(code, 0x20), mload(code)) }
        if (a != address(0)) revert("deployment did not revert");
        assembly { let n := returndatasize() r := mload(0x40) mstore(r, n) returndatacopy(add(r, 0x20), 0, n) mstore(0x40, add(add(r, 0x20), n)) }
        require(r.length >= 4 && bytes4(r) == want, "deployment reverted with a different error");
    }
}
