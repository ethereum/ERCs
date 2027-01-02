// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;
import {Test} from "forge-std/Test.sol";
import {ITokyoWork, ITokyoWorkAwards, ITokyoWorkSubJobs, ITokyoWorkReputation, ITokyoWorkAdmission, ITokyoWorkAgentJobs, ITokyoWorkBatch} from "../src/ITokyoWork.sol";
import {IAgentControl, IAgentSale} from "../src/IAgentHandover.sol";
import {TokyoWork} from "../src/TokyoWork.sol";

contract IdsTest is Test {
    /// @dev The ids written in the draft (section 12). If an interface changes, this fails and the draft must change with it.
    function test_interface_ids_match_the_draft() public pure {
        assertEq(type(ITokyoWork).interfaceId, bytes4(0xac33d4f2));
        assertEq(type(ITokyoWorkAwards).interfaceId, bytes4(0x7cefb23c));
        assertEq(type(ITokyoWorkSubJobs).interfaceId, bytes4(0x014d1a68));
        assertEq(type(ITokyoWorkReputation).interfaceId, bytes4(0xdb955c17));
        assertEq(type(ITokyoWorkAdmission).interfaceId, bytes4(0xb9020d8e));
        assertEq(type(ITokyoWorkAgentJobs).interfaceId, bytes4(0xb4fc977d));
        assertEq(type(ITokyoWorkBatch).interfaceId, bytes4(0x8aa61f18));
        assertEq(type(IAgentControl).interfaceId, bytes4(0x05d7ceea));
        assertEq(type(IAgentSale).interfaceId, bytes4(0x77bf82fd));
    }
    function test_market_reports_every_extension() public {
        TokyoWork m = new TokyoWork(0, address(0), address(1), address(0), address(0), address(0));
        assertTrue(m.supportsInterface(0x01ffc9a7)); assertTrue(m.supportsInterface(0xac33d4f2)); assertTrue(m.supportsInterface(0x7cefb23c)); assertTrue(m.supportsInterface(0x014d1a68));
        assertFalse(m.supportsInterface(0xdb955c17), "reputation id only when a registry is configured"); assertTrue(m.supportsInterface(0xb9020d8e)); assertTrue(m.supportsInterface(0xb4fc977d)); assertTrue(m.supportsInterface(0x8aa61f18));
        assertFalse(m.supportsInterface(0xffffffff)); assertFalse(m.supportsInterface(0x77bf82fd));
    }
    /// Forge does not enforce EIP-170 in tests; a real chain does.
    function test_every_contract_fits_the_deploy_size_limit() public {
        TokyoWork m = new TokyoWork(0, address(0), address(1), address(0), address(0), address(0));
        assertLe(address(m).code.length, 24_576);
    }
}
