// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {Script, console} from "forge-std/Script.sol";
import {ERCXXXX} from "../src/ERCXXXX.sol";

/**
 * @notice Deploys an `ERCXXXX` token from `TOKEN_NAME`, `TOKEN_SYMBOL` and `TOKEN_INITIAL_SUPPLY` env vars.
 */
contract ERCXXXXScript is Script {
    /**
     * @notice Broadcasts the deployment of a new `ERCXXXX` token and logs its address.
     */
    function run() public {
        string memory name = vm.envString("TOKEN_NAME");
        string memory symbol = vm.envString("TOKEN_SYMBOL");
        uint256 initialSupply = vm.envUint("TOKEN_INITIAL_SUPPLY");

        vm.startBroadcast();

        ERCXXXX token = new ERCXXXX(name, symbol, initialSupply);

        console.log("ERCXXXX deployed at:", address(token));
        console.log("Owner:              ", token.owner());
        console.log("Initial supply:     ", token.totalSupply());

        vm.stopBroadcast();
    }
}
