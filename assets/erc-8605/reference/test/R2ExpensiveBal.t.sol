// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;
import {Test} from "forge-std/Test.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {ITokyoWork as I} from "../src/ITokyoWork.sol";
/// A plain ERC-20 whose balanceOf costs ~40,000 gas (index maths, like stETH). Everything else is normal.
contract GasToken {
    mapping(address => uint256) bal; mapping(address => mapping(address => uint256)) al;
    function mint(address a, uint256 n) external { bal[a] += n; }
    function balanceOf(address a) external view returns (uint256) { uint256 x; for (uint256 i; i < 200; i++) { x += uint256(keccak256(abi.encode(a, i))) & 1; } return bal[a] + (x > type(uint256).max ? 1 : 0); }
    function approve(address s, uint256 n) external returns (bool) { al[msg.sender][s] = n; return true; }
    function transfer(address to, uint256 n) external returns (bool) { bal[msg.sender] -= n; bal[to] += n; return true; }
    function transferFrom(address f, address to, uint256 n) external returns (bool) { al[f][msg.sender] -= n; bal[f] -= n; bal[to] += n; return true; }
    function rawBal(address a) external view returns (uint256) { return bal[a]; }
}
contract R2ExpensiveBal is Test {
    TokyoWork m; GasToken t; address P = address(0xA1); address W = address(0xB0B); address Q = address(0xA2);
    function setUp() public { vm.warp(1_800_000_000);
        m = new TokyoWork(0, address(0), address(0x51), address(0), address(0), address(0)); t = new GasToken();
        address[3] memory a = [P, W, Q]; for (uint256 i; i < 3; i++) { t.mint(a[i], 1e12); vm.prank(a[i]); t.approve(address(m), type(uint256).max); } }
    function _t(bytes32 c) internal view returns (I.Terms memory) {
        return I.Terms({token: address(t), reward: 100e6, bond: 0, deadline: uint64(block.timestamp + 3 days), reviewWindow: 1 days, escalateWindow: 1 days, rulingWindow: 1 days,
            rejectBps: 0, rulingLapseBps: 0, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: address(0), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: c, parent: bytes32(0)});
    }
    function test_R2_expensive_balanceOf_is_refused_at_post() public {
        uint256 g = gasleft(); t.balanceOf(P); uint256 used = g - gasleft(); assertGt(used, 30_000, "balanceOf costs more than the 30,000 cap");
        vm.prank(P); vm.expectRevert(I.BadToken.selector); m.post(_t(bytes32(uint256(1))));   // R2-2: the pull reads through the same cap as the payout, so the token is refused up front
    }
}
