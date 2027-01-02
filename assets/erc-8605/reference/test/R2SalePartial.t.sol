// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;
import {IAgentSale} from "../src/IAgentHandover.sol";
import {MockToken} from "./Mocks.sol";
import {HandoverBase} from "./AgentHandover.t.sol";

/// ApeBucket (medium report, M3): a token that moves half of a sale payout while answering true. v0.7 and the first v0.7.1 draft credited the seller the full price on top
/// of the half they received (1.5x), left the pool insolvent and bricked the next sale. Now only the part that did not leave is credited.
contract PartialSaleToken is MockToken {
    bool public half = true;
    function setHalf(bool b) external { half = b; }
    function transfer(address to, uint256 a) external override returns (bool) { _move(msg.sender, to, half ? a / 2 : a); return true; }
}

contract R2SalePartialTest is HandoverBase {
    function test_partial_sale_payout_credits_only_what_did_not_leave() public {
        PartialSaleToken pt = new PartialSaleToken(); pt.mint(bob, 1e12); vm.prank(bob); pt.approve(address(sale), type(uint256).max);
        vm.startPrank(alice); idr.approve(address(sale), AG); sale.list(AG, address(pt), PRICE, uint64(block.timestamp + 1 days), address(0)); vm.stopPrank();
        bytes32 s = _snap(); uint256 a0 = pt.balanceOf(alice);
        vm.prank(bob); sale.buy(AG, s, _markets(), _keys(), PRICE);
        assertEq(pt.balanceOf(alice) - a0, PRICE / 2, "the seller really received half");
        assertEq(sale.claimable(address(pt), alice), PRICE - PRICE / 2, "and is credited only the other half");
        assertEq(sale.owed(address(pt)), pt.balanceOf(address(sale)), "the pool is exactly solvent");
        // the next sale is not bricked, and a stray inflow gives the seller nothing extra
        pt.setHalf(false); idr.mint(alice, 8);
        vm.startPrank(alice); idr.approve(address(sale), 8); sale.list(8, address(pt), PRICE, uint64(block.timestamp + 1 days), address(0)); vm.stopPrank();
        bytes32 s2 = sale.snapshotOf(8, _markets(), _keys());
        vm.prank(carol); pt.approve(address(sale), type(uint256).max); pt.mint(carol, 1e12);
        vm.prank(carol); sale.buy(8, s2, _markets(), _keys(), PRICE);
        pt.mint(address(sale), PRICE / 2);
        vm.prank(alice); sale.withdraw(address(pt), alice);
        assertEq(pt.balanceOf(alice) - a0, PRICE / 2 + PRICE + (PRICE - PRICE / 2), "seller ends with exactly the two prices, never more");
    }
}
