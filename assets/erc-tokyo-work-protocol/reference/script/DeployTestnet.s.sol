// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {ITokyoWork} from "../src/ITokyoWork.sol";
import {JuryArbiter} from "../src/JuryArbiter.sol";
import {PanelArbiter} from "../src/PanelArbiter.sol";
import {ValidationArbiter, IValidationRegistry} from "../src/ValidationArbiter.sol";
import {ChainlinkVrfSource, IVRFV2PlusWrapper} from "../src/ChainlinkVrfSource.sol";

/// @notice TEST NETWORK ONLY. WRITTEN, NOT RUN. The owner runs it with their own key (`--account` or hardware wallet; never a key in a file or the shell history).
///         Reads every setting from the environment so no value is hard-coded here. See ../../TESTNET-RUNBOOK.md.
///   Required: BOND_TOKEN (an ERC-20 on the test network) and SINK. Optional: FEE_RECIPIENT (defaults to SINK).
///   Optional: IDENTITY, REPUTATION (ERC-8004 registries; leave unset for none), VALIDATION (ERC-8004 validation registry),
///             VRF_WRAPPER (a Chainlink VRF v2.5 wrapper on this network: deploys ChainlinkVrfSource and names it as the jury's source; fund it with native token afterwards),
///             RANDOM_SOURCE (any other contract that calls fulfillRandomness; used only if VRF_WRAPPER is unset), neither set = weak fallback only. FEE_BPS (default 0).
///             AGENT_CONTROL (an Agent Handover control registry; default none). VRF_MAX_PRICE_WEI (most one VRF request may cost; default 0.01 ether).
///   Amounts for the jury are written in whole bond tokens and scaled by the token's own `decimals()`. Every address you give must already have code on this chain, or the script stops before it deploys anything.
///   With VRF_WRAPPER the source is deployed first and names the jury's address in advance (the jury is the next transaction from the same sender): a dry run simulates a different sender and nonce, so its printed addresses differ from the broadcast ones; the script checks the match after deployment and the runbook says to compare the logged addresses.
contract DeployTestnet is Script {
    struct Env {
        address bondToken; address sink; address feeRecipient; address identity; address reputation; address validation;
        address rnd; address vrfWrapper; address agentControl; uint16 feeBps; uint256 unit;
    }

    function _env() internal view returns (Env memory e) {
        uint256 cid = block.chainid;   // an allowlist of known testnets: any other chain, including every mainnet, is refused
        require(cid == 31337 || cid == 11155111 || cid == 84532 || cid == 421614 || cid == 11155420 || cid == 97 || cid == 80002 || cid == 46630, "chain not on the testnet allowlist");
        e.bondToken = vm.envAddress("BOND_TOKEN");
        e.sink = vm.envAddress("SINK");
        e.feeRecipient = vm.envOr("FEE_RECIPIENT", e.sink);
        e.identity = vm.envOr("IDENTITY", address(0));
        e.reputation = vm.envOr("REPUTATION", address(0));
        e.validation = vm.envOr("VALIDATION", address(0));
        e.rnd = vm.envOr("RANDOM_SOURCE", address(0));
        e.vrfWrapper = vm.envOr("VRF_WRAPPER", address(0));
        e.agentControl = vm.envOr("AGENT_CONTROL", address(0));
        uint256 feeRaw = vm.envOr("FEE_BPS", uint256(0)); require(feeRaw <= 1000, "FEE_BPS out of range");
        e.feeBps = uint16(feeRaw);
        require(e.bondToken.code.length > 0, "an address has no code on this chain");
        address[7] memory optional = [e.identity, e.reputation, e.validation, e.rnd, e.vrfWrapper, e.agentControl, address(0)];
        for (uint256 i; i < 6; i++) require(optional[i] == address(0) || optional[i].code.length > 0, "an address has no code on this chain");
        (bool dOk, bytes memory dR) = e.bondToken.staticcall(abi.encodeWithSignature("decimals()"));
        require(dOk && dR.length == 32 && abi.decode(dR, (uint256)) <= 24, "bond token has no readable decimals");
        e.unit = 10 ** abi.decode(dR, (uint256));
    }

    function run() external {
        Env memory e = _env();
        console2.log("resolved config (chain, BOND_TOKEN, SINK, FEE_RECIPIENT, FEE_BPS)"); console2.log(block.chainid); console2.log(e.bondToken); console2.log(e.sink); console2.log(e.feeRecipient); console2.log(e.feeBps);
        console2.log("IDENTITY, REPUTATION, VALIDATION, RANDOM_SOURCE, VRF_WRAPPER, AGENT_CONTROL (0x0 = not used)"); console2.log(e.identity); console2.log(e.reputation); console2.log(e.validation); console2.log(e.rnd); console2.log(e.vrfWrapper); console2.log(e.agentControl);
        vm.startBroadcast();
        (, address deployer,) = vm.readCallers();
        TokyoWork market = new TokyoWork(e.feeBps, e.feeRecipient, e.sink, e.reputation, e.identity, e.agentControl);
        if (e.vrfWrapper != address(0)) {
            // the source names the jury and the jury names the source: the jury is the transaction after the source, from the same sender
            address predictedJury = vm.computeCreateAddress(deployer, vm.getNonce(deployer) + 1);
            ChainlinkVrfSource src = new ChainlinkVrfSource(IVRFV2PlusWrapper(e.vrfWrapper), predictedJury, 1_500_000, 3, vm.envOr("VRF_MAX_PRICE_WEI", uint256(0.01 ether)));
            e.rnd = address(src); console2.log("ChainlinkVrfSource", e.rnd);
        }
        JuryArbiter.Config memory c = JuryArbiter.Config({
            bondToken: e.bondToken, randomSource: e.rnd, sink: e.sink, minStake: 100 * e.unit, missedSlash: 10 * e.unit, caseFee: e.unit, appealBond: 5 * e.unit,
            seats1: 3, quorum1: 2, seats2: 5, quorum2: 3, commitWindow: 1 hours, revealWindow: 1 hours, appealWindow: 1 hours, randomTimeout: 1 hours, weakWindow: 1 hours
        });
        JuryArbiter jury = new JuryArbiter(ITokyoWork(address(market)), c);
        if (e.validation != address(0)) {
            ValidationArbiter va = new ValidationArbiter(ITokyoWork(address(market)), IValidationRegistry(e.validation));
            console2.log("ValidationArbiter", address(va));
        }
        vm.stopBroadcast();
        console2.log("TokyoWork", address(market));
        if (e.vrfWrapper != address(0)) require(e.rnd != address(0) && ChainlinkVrfSource(payable(e.rnd)).jury() == address(jury), "source/jury address mismatch");
        console2.log("JuryArbiter", address(jury));
        console2.log("chainid", block.chainid);
    }
}
