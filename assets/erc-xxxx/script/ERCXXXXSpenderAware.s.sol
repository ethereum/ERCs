// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {Script, console} from "forge-std/Script.sol";
import {ERCXXXXSpenderAware} from "../src/ERCXXXXSpenderAware.sol";

/**
 * @notice Deploys an `ERCXXXXSpenderAware` token from `TOKEN_NAME`, `TOKEN_SYMBOL` and
 *         `TOKEN_INITIAL_SUPPLY` env vars.
 */
contract ERCXXXXSpenderAwareScript is Script {
    /**
     * @notice Broadcasts the deployment of a new `ERCXXXXSpenderAware` token and logs its address.
     */
    function run() public {
        string memory name = vm.envString("TOKEN_NAME");
        string memory symbol = vm.envString("TOKEN_SYMBOL");
        uint256 initialSupply = vm.envUint("TOKEN_INITIAL_SUPPLY");

        vm.startBroadcast();

        ERCXXXXSpenderAware token = new ERCXXXXSpenderAware(name, symbol, initialSupply);

        console.log("ERCXXXXSpenderAware deployed at:", address(token));
        console.log("Owner:                          ", token.owner());
        console.log("Initial supply:                 ", token.totalSupply());

        vm.stopBroadcast();
    }
}
