// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {ITokyoWork} from "../src/ITokyoWork.sol";
import {JuryArbiter} from "../src/JuryArbiter.sol";

/// @notice TEST NETWORK ONLY. A second JuryArbiter for the live dispute test: the SAME contract code, with test settings (10 minute windows, small stakes) so a whole case runs in about 35 minutes.
///         Not a recommended production setting. Needs MARKET (a deployed TokyoWork), BOND_TOKEN, SINK. Runs only on the same testnet allowlist as DeployTestnet.
contract DeployTestJury is Script {
    function run() external {
        require(block.chainid == 31337 || block.chainid == 11155111 || block.chainid == 84532 || block.chainid == 421614 || block.chainid == 11155420 || block.chainid == 97 || block.chainid == 80002 || block.chainid == 46630, "chain not on the testnet allowlist");
        address market = vm.envAddress("MARKET"); address token = vm.envAddress("BOND_TOKEN"); address sink = vm.envAddress("SINK");
        (bool ok, bytes memory r) = token.staticcall(abi.encodeWithSignature("decimals()")); require(ok && r.length == 32, "bond token has no readable decimals");
        uint256 unit = 10 ** abi.decode(r, (uint256));
        JuryArbiter.Config memory c = JuryArbiter.Config({
            bondToken: token, randomSource: address(0), sink: sink, minStake: 10 * unit, missedSlash: unit, caseFee: unit, appealBond: unit,
            seats1: 3, quorum1: 2, seats2: 5, quorum2: 3, commitWindow: 10 minutes, revealWindow: 10 minutes, appealWindow: 10 minutes, randomTimeout: 0, weakWindow: 10 minutes
        });
        vm.startBroadcast();
        JuryArbiter jury = new JuryArbiter(ITokyoWork(market), c);
        vm.stopBroadcast();
        console2.log("TestJuryArbiter", address(jury));
    }
}
