// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test, Vm} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {JuryArbiter} from "../src/JuryArbiter.sol";
import {ChainlinkVrfSource, IVRFV2PlusWrapper} from "../src/ChainlinkVrfSource.sol";
import {ITokyoWork as I} from "../src/ITokyoWork.sol";
import {MockToken} from "./Mocks.sol";

interface IWrapperView { function s_vrfCoordinator() external view returns (address); function rawFulfillRandomWords(uint256 requestId, uint256[] calldata words) external; }

/// @dev Runs our source against the REAL Chainlink wrapper on a fork, in a local simulation (no transaction is sent to any network, no funds are spent):
///      a real request is paid for and accepted by the wrapper; then the coordinator's callback is simulated (pranked) so the real wrapper calls our source with the real gas limit
///      and our source seats a panel in a real `JuryArbiter`. This does NOT prove a real Chainlink node would answer; it proves our calls fit the wrapper's interface and gas rules.
///      Skipped unless FORK_URL and VRF_WRAPPER are set.   FORK_URL=https://mainnet.base.org VRF_WRAPPER=0xb0407dbe851f8318bd31404A49e658143C982F23 forge test --match-contract ForkVrfEndToEnd -vv
contract ForkVrfEndToEndTest is Test {
    function _setup(address wrapperAddr) internal returns (JuryArbiter jury, ChainlinkVrfSource src, bytes32 id) {
        MockToken tok = new MockToken();
        TokyoWork m = new TokyoWork(0, address(0), address(0x51), address(0), address(0), address(0));
        address predictedJury = vm.computeCreateAddress(address(this), vm.getNonce(address(this)) + 1);
        src = new ChainlinkVrfSource(IVRFV2PlusWrapper(wrapperAddr), predictedJury, 1_500_000, 3, 1 ether);
        JuryArbiter.Config memory c = JuryArbiter.Config({bondToken: address(tok), randomSource: address(src), sink: address(0xDEAD), minStake: 100e6, missedSlash: 20e6, caseFee: 10e6, appealBond: 50e6,
            seats1: 5, quorum1: 3, seats2: 7, quorum2: 5, commitWindow: 2 hours, revealWindow: 2 hours, appealWindow: 6 hours, randomTimeout: 1 hours, weakWindow: 1 hours});
        jury = new JuryArbiter(m, c); assertEq(address(jury), predictedJury);

        address poster = address(0xA1); address worker = address(0xB0B);
        tok.mint(poster, 1e12); vm.prank(poster); tok.approve(address(m), type(uint256).max); tok.mint(address(this), 1e12); tok.approve(address(jury), type(uint256).max);
        for (uint256 i = 1; i <= 14; i++) { address j = vm.addr(0x1000 + i); tok.mint(j, 100e6); vm.prank(j); tok.approve(address(jury), type(uint256).max); vm.prank(j); jury.bond(100e6); }
        I.Terms memory t = I.Terms({token: address(tok), reward: 100e6, bond: 0, deadline: uint64(block.timestamp + 10 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 3 days,
            rejectBps: 0, rulingLapseBps: 5000, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: address(jury), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: bytes32(0), parent: bytes32(0)});
        vm.prank(poster); id = m.post(t);
        vm.prank(worker); m.accept(id, 0); vm.prank(worker); m.deliver(id, bytes32(uint256(1)));
        vm.prank(poster); m.reject(id, bytes32(uint256(2))); vm.prank(worker); m.dispute(id);
        jury.openCase(id);

    }

    function test_real_wrapper_accepts_the_request_and_its_callback_seats_a_panel() public {
        string memory url = vm.envOr("FORK_URL", string("")); address wrapperAddr = vm.envOr("VRF_WRAPPER", address(0));
        if (bytes(url).length == 0 || wrapperAddr == address(0)) { vm.skip(true); }
        vm.createSelectFork(url);

        (JuryArbiter jury, ChainlinkVrfSource src, bytes32 id) = _setup(wrapperAddr);
        uint256 price = src.price(); emit log_named_uint("price of one draw (wei)", price); assertGt(price, 0);
        vm.deal(address(src), price * 2);
        vm.recordLogs();
        jury.startDraw(id);
        Vm.Log[] memory logs = vm.getRecordedLogs(); uint256 rid;
        for (uint256 i; i < logs.length; i++) if (logs[i].emitter == address(src) && logs[i].topics[0] == keccak256("Requested(uint256,uint256,uint256)")) rid = uint256(logs[i].topics[1]);
        assertGt(rid, 0, "source logged the wrapper's request id");
        (uint8 ph1,,,,,, address[] memory none) = jury.roundOf(id, 1);
        assertEq(ph1, 1, "request accepted and waiting"); assertEq(none.length, 0);
        assertLt(address(src).balance, price * 2, "the wrapper took the payment");

        address coord = IWrapperView(wrapperAddr).s_vrfCoordinator(); emit log_named_address("coordinator", coord);
        emit log_named_uint("request id", rid);
        uint256[] memory words = new uint256[](1); words[0] = uint256(keccak256("simulated word"));
        uint256 g = gasleft();
        vm.prank(coord); IWrapperView(wrapperAddr).rawFulfillRandomWords(rid, words);
        emit log_named_uint("gas used by the simulated callback (total, incl. wrapper)", g - gasleft());
        (uint8 ph2,,,,,, address[] memory seats) = jury.roundOf(id, 1);
        assertEq(ph2, 2, "panel seated through the real wrapper"); assertEq(seats.length, 5);
    }

}
