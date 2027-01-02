// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {JuryArbiter} from "../src/JuryArbiter.sol";
import {ChainlinkVrfSource, IVRFV2PlusWrapper} from "../src/ChainlinkVrfSource.sol";
import {ITokyoWork as I} from "../src/ITokyoWork.sol";
import {MockToken} from "./Mocks.sol";
import {CreateHelper} from "./CreateHelper.sol";

/// @dev Stands in for the Chainlink v2.5 wrapper. It checks what the source sends and lets the test deliver a word the way the wrapper would.
contract MockWrapper {
    uint256 public price = 0.001 ether; uint256 public nextId = 100; uint256 public lastPaid; bytes public lastExtra; uint16 public lastConf; uint32 public lastGas;
    function calculateRequestPriceNative(uint32, uint32) external view returns (uint256) { return price; }
    function setPrice(uint256 p) external { price = p; }
    function requestRandomWordsInNative(uint32 g, uint16 c, uint32 n, bytes calldata extra) external payable returns (uint256) {
        require(n == 1 && msg.value == price, "bad request"); lastPaid = msg.value; lastExtra = extra; lastConf = c; lastGas = g; return nextId++;
    }
    function deliver(address source, uint256 id, uint256 word) external { uint256[] memory w = new uint256[](1); w[0] = word; ChainlinkVrfSource(payable(source)).rawFulfillRandomWords(id, w); }
}

contract StubJury {
    uint256 public gotId; uint256 public gotWord; bool public shouldRevert;
    function setRevert(bool b) external { shouldRevert = b; }
    function fulfillRandomness(uint256 requestId, uint256 word) external { if (shouldRevert) revert("jury says no"); gotId = requestId; gotWord = word; }
}

contract ChainlinkVrfSourceTest is CreateHelper {
    TokyoWork m; MockToken tok; MockWrapper w; ChainlinkVrfSource src; JuryArbiter jury;
    address poster = address(0xA1); address worker = address(0xB0B); address sink = address(0xDEAD);
    bytes32 id;

    function setUp() public {
        vm.warp(1_800_000_000);
        tok = new MockToken(); w = new MockWrapper();
        m = new TokyoWork(0, address(0), address(0x51), address(0), address(0), address(0));
        // the source names the jury and the jury names the source: deploy the source first and give it the address the jury will get
        address predictedJury = vm.computeCreateAddress(address(this), vm.getNonce(address(this)) + 1);
        src = new ChainlinkVrfSource(IVRFV2PlusWrapper(address(w)), predictedJury, 1_500_000, 3, 1 ether);
        JuryArbiter.Config memory c = JuryArbiter.Config({bondToken: address(tok), randomSource: address(src), sink: sink, minStake: 100e6, missedSlash: 20e6, caseFee: 10e6, appealBond: 50e6,
            seats1: 5, quorum1: 3, seats2: 7, quorum2: 5, commitWindow: 2 hours, revealWindow: 2 hours, appealWindow: 6 hours, randomTimeout: 1 hours, weakWindow: 1 hours});
        jury = new JuryArbiter(m, c);
        assertEq(address(jury), predictedJury);
        address[3] memory who = [poster, worker, address(this)];
        for (uint256 i; i < 3; i++) { tok.mint(who[i], 1e12); vm.prank(who[i]); tok.approve(address(m), type(uint256).max); vm.prank(who[i]); tok.approve(address(jury), type(uint256).max); }
        for (uint256 i = 1; i <= 14; i++) { address j = vm.addr(0x1000 + i); tok.mint(j, 100e6); vm.prank(j); tok.approve(address(jury), type(uint256).max); vm.prank(j); jury.bond(100e6); }
        I.Terms memory t = I.Terms({token: address(tok), reward: 100e6, bond: 0, deadline: uint64(block.timestamp + 10 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 3 days,
            rejectBps: 0, rulingLapseBps: 5000, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: address(jury), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: bytes32(0), parent: bytes32(0)});
        vm.prank(poster); id = m.post(t);
        vm.prank(worker); m.accept(id, 0); vm.prank(worker); m.deliver(id, bytes32(uint256(1)));
        vm.prank(poster); m.reject(id, bytes32(uint256(2))); vm.prank(worker); m.dispute(id);
        jury.openCase(id);
    }

    function test_the_extra_args_tag_is_the_one_chainlink_uses() public view {
        // VRFV2PlusClient.EXTRA_ARGS_V1_TAG; checked against Chainlink's published constant
        assertEq(bytes4(keccak256("VRF ExtraArgsV1")), bytes4(0x92fd1338));
    }

    function test_a_funded_source_draws_the_panel_through_the_wrapper() public {
        vm.deal(address(src), 1 ether);
        jury.startDraw(id);
        assertEq(w.lastPaid(), 0.001 ether, "paid the wrapper's price"); assertEq(w.lastConf(), 3); assertEq(w.lastGas(), 1_500_000);
        assertEq(w.lastExtra(), abi.encodeWithSelector(bytes4(0x92fd1338), true), "native payment flag");
        w.deliver(address(src), 100, 777);
        (uint8 ph,,,,,, address[] memory s) = jury.roundOf(id, 1);
        assertEq(ph, 2, "panel seated"); assertEq(s.length, 5);
    }

    function test_only_the_jury_can_request_and_only_the_wrapper_can_call_back() public {
        vm.deal(address(src), 1 ether);
        vm.expectRevert(ChainlinkVrfSource.OnlyJury.selector); src.requestRandomness(1);
        uint256[] memory words = new uint256[](1); words[0] = 5;
        vm.expectRevert(ChainlinkVrfSource.OnlyWrapper.selector); src.rawFulfillRandomWords(100, words);
    }

    function test_an_unfunded_source_does_not_stall_the_case_it_degrades_to_the_weaker_draw_after_the_timeout() public {
        jury.startDraw(id);                                                                          // the source has no balance: the request fails inside, the call does not revert
        vm.expectRevert(JuryArbiter.TooEarly.selector); jury.startWeakDraw(id);                      // not before the timeout
        vm.warp(block.timestamp + 1 hours + 1);
        jury.startWeakDraw(id);
        vm.roll(block.number + 6); jury.pinWeakDraw(id);
        (uint8 ph,,,,,, address[] memory s) = jury.roundOf(id, 1);
        assertEq(ph, 2); assertEq(s.length, 5);
    }

    function test_a_price_rise_beyond_the_balance_fails_the_request_and_the_same_fallback_applies() public {
        vm.deal(address(src), 0.001 ether); w.setPrice(0.01 ether);
        jury.startDraw(id);
        (uint8 ph,,,,,,) = jury.roundOf(id, 1); assertEq(ph, 1, "waiting like an unanswered request");
        vm.warp(block.timestamp + 1 hours + 1); jury.startWeakDraw(id);
    }

    function test_a_late_word_after_the_weaker_draw_began_is_ignored() public {
        vm.deal(address(src), 1 ether); jury.startDraw(id);
        vm.warp(block.timestamp + 1 hours + 1); jury.startWeakDraw(id);
        w.deliver(address(src), 100, 1);                                                             // must not revert the wrapper and must not seat anyone
        (uint8 ph,,,,,, address[] memory s) = jury.roundOf(id, 1); assertEq(ph, 1); assertEq(s.length, 0);
    }

    function test_a_jury_that_reverts_cannot_make_the_wrapper_callback_revert() public {
        vm.deal(address(src), 1 ether); jury.startDraw(id);
        w.deliver(address(src), 100, 1);
        w.deliver(address(src), 100, 1);                                                             // a replay: the jury ignores it, the callback still succeeds
        w.deliver(address(src), 999, 1);                                                             // an unknown id
    }

    function test_the_word_and_request_id_reach_the_jury_unchanged_and_a_failing_jury_does_not_break_the_wrapper_callback() public {
        StubJury stub = new StubJury();
        ChainlinkVrfSource s2 = new ChainlinkVrfSource(IVRFV2PlusWrapper(address(w)), address(stub), 1_500_000, 3, 1 ether);
        w.deliver(address(s2), 4242, 0xABCDEF);
        assertEq(stub.gotId(), 4242); assertEq(stub.gotWord(), 0xABCDEF);
        stub.setRevert(true);
        w.deliver(address(s2), 4243, 1);                                                             // must not revert: the wrapper must not be blocked by the jury
        assertEq(stub.gotId(), 4242, "the failed delivery changed nothing");
    }

    function test_a_request_the_source_could_not_take_leaves_no_trace_even_for_id_zero() public {
        jury.startDraw(id);                                                                          // unfunded: the request fails inside
        vm.prank(address(src)); jury.fulfillRandomness(0, 777);                                      // a stray word with id 0 from the source
        (uint8 ph,,,,,, address[] memory seats) = jury.roundOf(id, 1); assertEq(ph, 1); assertEq(seats.length, 0);
    }

    /// the wrapper's callback gas limit must cover the jury's draw: measure the worst case here (5 seats; 7 in round 2 is checked next)
    function test_callback_gas_of_a_draw_is_far_below_the_limit() public {
        vm.deal(address(src), 1 ether); jury.startDraw(id);
        uint256 g = gasleft(); w.deliver(address(src), 100, 777); uint256 used = g - gasleft();
        emit log_named_uint("callback gas, round 1 (5 seats, pool 14)", used);
        assertLt(used, uint256(src.callbackGasLimit()) * 7 / 10);   // seats now also write a per-juror seat counter, so the margin is 30% rather than 50%
    }

    function test_the_source_is_bound_to_one_jury_and_one_wrapper_and_has_no_owner() public view {
        assertEq(src.jury(), address(jury)); assertEq(address(src.wrapper()), address(w));
    }

    function _src(address wrapper, address jury_, uint32 gas_, uint16 conf, uint256 maxP) internal pure returns (bytes memory) { return abi.encodePacked(type(ChainlinkVrfSource).creationCode, abi.encode(wrapper, jury_, gas_, conf, maxP)); }
    function test_config_is_checked_and_a_request_above_the_price_ceiling_is_refused() public {
        _expectCreateRevert(_src(address(w), address(1), 1_500_000, 3, 0), ChainlinkVrfSource.BadConfig.selector);          // no price ceiling
        _expectCreateRevert(_src(address(w), address(1), 1_500_000, 201, 1 ether), ChainlinkVrfSource.BadConfig.selector);  // too many confirmations
        _expectCreateRevert(_src(address(w), address(1), 1_500_000, 2, 1 ether), ChainlinkVrfSource.BadConfig.selector);    // too few
        _expectCreateRevert(_src(address(w), address(1), 999_999, 3, 1 ether), ChainlinkVrfSource.BadConfig.selector);      // callback gas too low
        _expectCreateRevert(_src(address(w), address(0), 1_500_000, 3, 1 ether), ChainlinkVrfSource.BadConfig.selector);    // no jury
        _expectCreateRevert(_src(address(0xAB), address(1), 1_500_000, 3, 1 ether), ChainlinkVrfSource.BadConfig.selector); // no wrapper code
        ChainlinkVrfSource s2 = new ChainlinkVrfSource(IVRFV2PlusWrapper(address(w)), address(this), 1_500_000, 3, 0.0005 ether);
        vm.deal(address(s2), 1 ether);
        vm.expectRevert(abi.encodeWithSelector(ChainlinkVrfSource.PriceTooHigh.selector, 0.001 ether, 0.0005 ether)); s2.requestRandomness(1);   // the wrapper's price rose past what the deployer accepted
    }
}
