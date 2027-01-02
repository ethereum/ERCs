// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {DeployTestnet} from "../script/DeployTestnet.s.sol";
import {MockToken} from "./Mocks.sol";

/// @dev The deploy script's guards, run in memory (nothing is broadcast).
contract DeployScriptTest is Test {
    DeployTestnet d; MockToken tok;
    function setUp() public {
        d = new DeployTestnet(); tok = new MockToken();
        vm.setEnv("BOND_TOKEN", vm.toString(address(tok))); vm.setEnv("SINK", vm.toString(address(0xDEAD)));
        vm.setEnv("FEE_BPS", "0"); vm.setEnv("IDENTITY", vm.toString(address(0))); vm.setEnv("VALIDATION", vm.toString(address(0)));
        vm.setEnv("VRF_WRAPPER", vm.toString(address(0))); vm.setEnv("RANDOM_SOURCE", vm.toString(address(0))); vm.setEnv("REPUTATION", vm.toString(address(0)));
        vm.setEnv("AGENT_CONTROL", vm.toString(address(0)));
    }
    /// one test, in order: environment variables are shared by the whole process, so separate tests would trample each other
    function test_the_guards_in_order() public {
        d.run();                                                                                              // a plain run completes
        vm.chainId(137); vm.expectRevert(bytes("chain not on the testnet allowlist")); d.run();             // a mainnet is refused
        vm.chainId(1); vm.expectRevert(bytes("chain not on the testnet allowlist")); d.run();
        vm.chainId(4663); vm.expectRevert(bytes("chain not on the testnet allowlist")); d.run();   // Robinhood Chain mainnet is refused; its testnet 46630 is allowed
        vm.chainId(31337);
        vm.setEnv("FEE_BPS", "66536"); vm.expectRevert(bytes("FEE_BPS out of range")); d.run();              // not truncated to 1000
        vm.setEnv("FEE_BPS", "0");
        vm.setEnv("IDENTITY", vm.toString(address(0x1234))); vm.expectRevert(bytes("an address has no code on this chain")); d.run();
        vm.setEnv("IDENTITY", vm.toString(address(0)));
        vm.setEnv("BOND_TOKEN", vm.toString(address(d))); vm.expectRevert(bytes("bond token has no readable decimals")); d.run();
        vm.setEnv("BOND_TOKEN", vm.toString(address(tok))); d.run();                                         // and it recovers
    }
}
