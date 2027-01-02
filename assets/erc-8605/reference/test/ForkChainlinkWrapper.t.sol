// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;
import {Test} from "forge-std/Test.sol";
import {IVRFV2PlusWrapper} from "../src/ChainlinkVrfSource.sol";

/// @dev Read-only check of the interface we call against a deployed Chainlink VRF v2.5 wrapper. Skipped unless FORK_URL and VRF_WRAPPER are set.
///      It sends no transaction; it checks that the price read answers and that the request selector exists in the deployed code.
contract ForkChainlinkWrapperTest is Test {
    function test_wrapper_answers_the_price_read_and_has_the_request_selector() public {
        string memory url = vm.envOr("FORK_URL", string("")); address wrapper = vm.envOr("VRF_WRAPPER", address(0));
        if (bytes(url).length == 0 || wrapper == address(0)) { vm.skip(true); }
        vm.createSelectFork(url);
        uint256 p = IVRFV2PlusWrapper(wrapper).calculateRequestPriceNative(1_500_000, 1);
        emit log_named_uint("native price for 1 word, 1500000 callback gas (wei)", p);
        assertGt(p, 0);
        bytes4 sel = IVRFV2PlusWrapper.requestRandomWordsInNative.selector;
        bytes memory code = wrapper.code; bool found;
        for (uint256 i; i + 4 <= code.length; i++) if (code[i] == sel[0] && code[i+1] == sel[1] && code[i+2] == sel[2] && code[i+3] == sel[3]) { found = true; break; }
        assertTrue(found, "selector requestRandomWordsInNative present in deployed code");
    }
}
