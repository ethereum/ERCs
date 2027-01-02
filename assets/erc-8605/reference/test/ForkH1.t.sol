// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;
import {Test} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {ITokyoWork as I} from "../src/ITokyoWork.sol";
import {ValidationArbiter, IValidationRegistry} from "../src/ValidationArbiter.sol";
import {MockToken} from "./Mocks.sol";
interface IId { function register(string calldata) external returns (uint256); }
interface IVal {
    function validationRequest(address validator, uint256 agentId, string calldata uri, bytes32 h) external;
    function validationResponse(bytes32 h, uint8 response, string calldata uri, bytes32 rh, string calldata tag) external;
}
/// read-only fork of the live ERC-8004 registries (nothing is sent to the chain)
contract ForkH1 is Test {
    address constant ID = 0x8004A169FB4a3325136EB29fA0ceB6D2e539a432;
    address constant REP = 0x8004BAa17C55a88189AE136b182e5fdA19dE9b63;
    address constant VAL = 0x8004Cc8439f36fd5F9F049D9fF86523Df6dAAB58;
    function test_h1_live_registry() public {
        string memory url = vm.envOr("FORK_URL", string(""));
        if (bytes(url).length == 0) { vm.skip(true); }
        vm.createSelectFork(url);
        address poster = address(0xA11CE); address worker = address(0xB0B); address validator = address(0xA11D); address squatter = address(0x5A7);
        MockToken tok = new MockToken();
        TokyoWork m = new TokyoWork(0, address(0), address(0x51), REP, ID, address(0));
        ValidationArbiter va = new ValidationArbiter(m, IValidationRegistry(VAL));
        tok.mint(poster, 1e12); tok.mint(worker, 1e12);
        vm.prank(poster); tok.approve(address(m), type(uint256).max); vm.prank(worker); tok.approve(address(m), type(uint256).max);
        vm.prank(worker); uint256 wAgent = IId(ID).register("ipfs://w");
        vm.prank(squatter); uint256 sAgent = IId(ID).register("ipfs://s");
        I.Terms memory t = I.Terms({token: address(tok), reward: 1000e6, bond: 100e6, deadline: uint64(block.timestamp + 30 days), reviewWindow: 72 hours, escalateWindow: 48 hours, rulingWindow: 7 days,
            rejectBps: 1000, rulingLapseBps: 5000, forfeitToPosterBps: 5000, silenceBps: 10_000, arbiter: address(va), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: keccak256("t"), parent: bytes32(0)});
        vm.prank(poster); bytes32 id = m.post(t);
        vm.prank(poster); va.bind(id, validator);
        vm.prank(worker); m.accept(id, wAgent);
        vm.prank(worker); m.deliver(id, keccak256("w"));
        vm.prank(poster); m.reject(id, keccak256("bad"));
        vm.prank(worker); m.dispute(id);
        bytes32 rh = m.receiptOf(id);
        // squatter files the plain slot: bound validator, but the squatter's own (wrong) agent
        vm.prank(squatter); IVal(VAL).validationRequest(validator, sAgent, "ipfs://x", rh);
        vm.prank(validator); IVal(VAL).validationResponse(rh, 0, "ipfs://r", keccak256("r"), "");
        vm.warp(vm.getBlockTimestamp() + 1 hours);
        vm.expectRevert(ValidationArbiter.NoResult.selector); va.rule(id);
        // the escape: unfixed code refuses (NotBlocked); fixed code opens it
        bytes32 salt = keccak256("s");
        vm.prank(poster); try va.pinSalt(id, salt) { emit log("ESCAPE OPEN: pinSalt accepted"); } catch { emit log("ESCAPE SHUT: pinSalt reverted (attack works)"); }
        if (va.pinned(id)) {
            bytes32 sh = keccak256(abi.encode(rh, salt));
            vm.prank(worker); IVal(VAL).validationRequest(validator, wAgent, "ipfs://y", sh);   // the worker owns the right agent, so the salted request is filed for it
            vm.prank(validator); IVal(VAL).validationResponse(sh, 0, "ipfs://r2", keccak256("r2"), "");
            vm.warp(vm.getBlockTimestamp() + 1 hours);
            va.ruleSalted(id, salt);
        } else {
            vm.warp(vm.getBlockTimestamp() + 7 days); m.settleLapsedRuling(id);
        }
        emit log_named_uint("workerBps (0 = validator ruled for poster; 5000 = lapse paid worker)", m.workerBpsOf(id));
        assertEq(m.workerBpsOf(id), 0, "live registry: squat blocked ruling, lapse paid worker");
    }
}
