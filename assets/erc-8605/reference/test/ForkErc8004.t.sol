// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test, Vm} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {ITokyoWork as I} from "../src/ITokyoWork.sol";
import {MockToken} from "./Mocks.sol";

interface IIdentity { function register(string calldata agentURI) external returns (uint256); function ownerOf(uint256) external view returns (address); function getAgentWallet(uint256) external view returns (address); }

/// @dev Runs the reference market against the REAL ERC-8004 registries on a fork. Skipped unless FORK_URL is set (read-only RPC, no keys).
///      Addresses are the ones the ERC-8004 contracts repo lists for mainnets (Ethereum, Base, Arbitrum and others share them): see ../research.
///      Run:  FORK_URL=https://mainnet.base.org forge test --match-contract ForkErc8004 -vv
contract ForkErc8004Test is Test {
    address constant IDENTITY = 0x8004A169FB4a3325136EB29fA0ceB6D2e539a432;
    address constant REPUTATION = 0x8004BAa17C55a88189AE136b182e5fdA19dE9b63;

    function test_job_with_a_real_8004_agent_pays_and_writes_real_feedback() public {
        string memory url = vm.envOr("FORK_URL", string(""));
        if (bytes(url).length == 0) { vm.skip(true); }
        vm.createSelectFork(url);
        require(IDENTITY.code.length > 0 && REPUTATION.code.length > 0, "registries not on this chain");

        MockToken tok = new MockToken();
        TokyoWork m = new TokyoWork(0, address(0), address(0x51), REPUTATION, IDENTITY, address(0));
        address poster = address(0xA1); address worker = address(0xB0B);
        tok.mint(poster, 1e12); vm.prank(poster); tok.approve(address(m), type(uint256).max);

        vm.prank(worker); uint256 agentId = IIdentity(IDENTITY).register("ipfs://tokyo-fork-test");
        assertEq(IIdentity(IDENTITY).ownerOf(agentId), worker);

        I.Terms memory t = I.Terms({token: address(tok), reward: 1_000_000, bond: 0, deadline: uint64(block.timestamp + 3 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 1 days,
            rejectBps: 0, rulingLapseBps: 0, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: address(0), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: bytes32(0), parent: bytes32(0)});
        vm.prank(poster); bytes32 id = m.post(t);
        vm.prank(worker); m.accept(id, agentId);                                  // the market's ownership check reads the real registry
        vm.prank(worker); m.deliver(id, bytes32(uint256(1)));
        vm.recordLogs();
        vm.prank(poster); m.approve(id);
        assertEq(uint8(m.statusOf(id)), uint8(I.Status.Paid));

        Vm.Log[] memory logs = vm.getRecordedLogs(); bool found; bool ok;
        for (uint256 i; i < logs.length; i++) if (logs[i].emitter == address(m) && logs[i].topics[0] == keccak256("ReputationWritten(bytes32,uint256,bool)")) { found = true; ok = abi.decode(logs[i].data, (bool)); }
        assertTrue(found, "market tried to write feedback");
        assertTrue(ok, "the real ReputationRegistry accepted giveFeedback with the market's argument layout");
    }
}
