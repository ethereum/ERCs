// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {AgentControl} from "../src/AgentControl.sol";
import {AgentSale} from "../src/AgentSale.sol";
import {PanelArbiter} from "../src/PanelArbiter.sol";
import {ITokyoWork as I} from "../src/ITokyoWork.sol";
import {MockToken, MockRegistry} from "./Mocks.sol";
import {MockIdentity, MockBinding} from "./AgentMocks.sol";
import {MockMarket} from "./HandoverInvariant.t.sol";

/// @dev Cold-ish per-call gas (gasleft delta, includes ~700 gas call overhead) for each main path, plus scaling probes for loops a third party could grow.
contract GasPaths is Test {
    TokyoWork m; MockToken tok; MockRegistry reg; MockIdentity idr; MockBinding bind; AgentControl ctl; AgentSale sale;
    address poster = address(0xA11CE); address worker = address(0xB0B); address arb = address(0xA2B); address feeTo = address(0xFEE); address sink = address(0x51);
    function setUp() public {
        vm.warp(1_800_000_000);
        reg = new MockRegistry(); idr = new MockIdentity(); bind = new MockBinding(); tok = new MockToken();
        m = new TokyoWork(500, feeTo, sink, address(reg), address(idr), address(0));
        ctl = new AgentControl(address(idr), address(bind)); sale = new AgentSale(ctl, address(idr));
        address[2] memory w = [poster, worker];
        for (uint256 i; i < 2; i++) { tok.mint(w[i], 1e15); vm.startPrank(w[i]); tok.approve(address(m), type(uint256).max); tok.approve(address(sale), type(uint256).max); vm.stopPrank(); }
        idr.mint(worker, 7);
    }
    function _t(address arbiter) internal view returns (I.Terms memory t) {
        t = I.Terms({token: address(tok), reward: 1000e6, bond: 100e6, deadline: uint64(block.timestamp + 3 days), reviewWindow: 72 hours, escalateWindow: 48 hours, rulingWindow: 7 days,
            rejectBps: 1000, rulingLapseBps: 10_000, forfeitToPosterBps: 5000, silenceBps: 10_000, arbiter: arbiter, admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: bytes32(0), parent: bytes32(0)});
    }
    function _g(uint256 g0) internal view returns (uint256) { return g0 - gasleft(); }

    function test_gas_work_paths() public {
        I.Terms memory t = _t(arb);
        vm.startPrank(poster); uint256 g = gasleft(); bytes32 a = m.post(t); emit log_named_uint("post (fee on, arbiter)", _g(g)); vm.stopPrank();
        vm.startPrank(worker); g = gasleft(); m.accept(a, 0); emit log_named_uint("accept (bond, arbiter group probe)", _g(g));
        g = gasleft(); m.deliver(a, keccak256("w")); emit log_named_uint("deliver", _g(g)); vm.stopPrank();
        vm.prank(poster); g = gasleft(); m.approve(a); emit log_named_uint("approve (no agent id)", _g(g));
        vm.startPrank(poster); bytes32 b = m.post(t); vm.stopPrank(); vm.startPrank(worker); m.accept(b, 7); m.deliver(b, keccak256("w")); vm.stopPrank();
        vm.prank(poster); g = gasleft(); m.approve(b); emit log_named_uint("approve (agent id: ERC-8004 write)", _g(g));
        vm.startPrank(poster); bytes32 c = m.post(t); vm.stopPrank(); vm.startPrank(worker); m.accept(c, 0); m.deliver(c, keccak256("w")); vm.stopPrank();
        vm.prank(poster); g = gasleft(); m.reject(c, keccak256("r")); emit log_named_uint("reject", _g(g));
        vm.prank(worker); g = gasleft(); m.dispute(c); emit log_named_uint("dispute", _g(g));
        vm.prank(arb); g = gasleft(); m.resolve(c, 5000); emit log_named_uint("resolve (split)", _g(g));
        vm.startPrank(poster); bytes32 d = m.post(_t(address(0))); vm.stopPrank(); vm.startPrank(worker); m.accept(d, 0); m.deliver(d, keccak256("w")); vm.stopPrank();
        vm.prank(poster); m.reject(d, keccak256("r")); g = gasleft(); m.settleRejection(d); emit log_named_uint("settleRejection", _g(g));
        vm.startPrank(poster); bytes32 e = m.post(t); vm.stopPrank(); vm.warp(block.timestamp + 3 days + 1);
        g = gasleft(); m.expire(e); emit log_named_uint("expire (open)", _g(g));
    }

    function test_gas_handover_paths_and_scaling() public {
        vm.prank(worker); uint256 g = gasleft(); ctl.sync(7); emit log_named_uint("sync (first)", _g(g));
        vm.prank(worker); g = gasleft(); ctl.grantOperator(7, address(0x0F), bytes32(0), uint64(block.timestamp + 1 days)); emit log_named_uint("grantOperator", _g(g));
        vm.startPrank(worker); idr.approve(address(sale), 7);
        g = gasleft(); sale.list(7, address(tok), 500e6, uint64(block.timestamp + 1 days), address(0)); emit log_named_uint("list", _g(g)); vm.stopPrank();
        address[] memory none = new address[](0); string[] memory nokeys = new string[](0);
        g = gasleft(); bytes32 s = sale.snapshotOf(7, none, nokeys); emit log_named_uint("snapshotOf (0 markets, 0 keys)", _g(g));
        vm.prank(poster); g = gasleft(); sale.buy(7, s, none, nokeys, 500e6); emit log_named_uint("buy (0 markets, 0 keys)", _g(g));
        vm.prank(poster); g = gasleft(); ctl.sync(7); emit log_named_uint("sync (no change)", _g(g));
        // scaling: markets and keys are chosen by the BUYER (the caller); a third party cannot add to them
        uint256[3] memory ns = [uint256(1), 10, 50];
        for (uint256 k; k < 3; k++) {
            address[] memory ms = new address[](ns[k]); for (uint256 i; i < ns[k]; i++) ms[i] = address(new MockMarket());
            g = gasleft(); sale.snapshotOf(7, ms, nokeys); emit log_named_uint(string.concat("snapshotOf markets=", vm.toString(ns[k])), _g(g));
            string[] memory ks = new string[](ns[k]); for (uint256 i; i < ns[k]; i++) ks[i] = "key";
            g = gasleft(); sale.snapshotOf(7, none, ks); emit log_named_uint(string.concat("snapshotOf keys=", vm.toString(ns[k])), _g(g));
        }
    }

    function test_gas_panel() public {
        address[] memory ms = new address[](9); for (uint256 i; i < 9; i++) ms[i] = address(uint160(0x90 + i));
        uint256 g = gasleft(); PanelArbiter pa = new PanelArbiter(m, ms, 5); emit log_named_uint("PanelArbiter deploy, 9 members", _g(g));
        vm.prank(poster); bytes32 id = m.post(_t(address(pa))); vm.startPrank(worker); m.accept(id, 0); m.deliver(id, keccak256("w")); vm.stopPrank();
        vm.prank(poster); m.reject(id, keccak256("r")); vm.prank(worker); m.dispute(id);
        vm.prank(ms[0]); g = gasleft(); pa.vote(id, true); emit log_named_uint("panel vote (non-deciding)", _g(g));
        for (uint256 i = 1; i < 4; i++) { vm.prank(ms[i]); pa.vote(id, true); }
        vm.prank(ms[4]); g = gasleft(); pa.vote(id, true); emit log_named_uint("panel vote (deciding: includes resolve)", _g(g));
    }
}

contract GasSeller is Test {
    function test_gas_seller_controlled_uri_and_metadata_size() public {
        vm.warp(1_800_000_000);
        MockIdentity idr = new MockIdentity(); MockBinding bind = new MockBinding(); AgentControl ctl = new AgentControl(address(idr), address(bind)); AgentSale sale = new AgentSale(ctl, address(idr));
        idr.mint(address(this), 7);
        address[] memory none = new address[](0); string[] memory keys = new string[](1); keys[0] = "k";
        uint256[4] memory sizes = [uint256(100), 5_000, 20_000, 100_000];
        for (uint256 i; i < 4; i++) {
            bytes memory u = new bytes(sizes[i]); for (uint256 j; j < u.length; j++) u[j] = "a";
            idr.setAgentURI(7, string(u)); idr.setMetadata(7, "k", u);
            uint256 g = gasleft();
            try sale.snapshotOf(7, none, keys) returns (bytes32) { emit log_named_uint(string.concat("snapshotOf with uri+metadata bytes=", vm.toString(sizes[i])), g - gasleft()); }
            catch { emit log_named_string(string.concat("bytes=", vm.toString(sizes[i])), "snapshotOf refuses (value too large to read within the cap)"); }
        }
    }
}
