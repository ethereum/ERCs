// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {AgentControl} from "../src/AgentControl.sol";
import {AgentSale} from "../src/AgentSale.sol";
import {TokyoWork} from "../src/TokyoWork.sol";
import {IAgentControl, IAgentSale} from "../src/IAgentHandover.sol";
import {ITokyoWork as I, ITokyoWorkAgentJobs} from "../src/ITokyoWork.sol";
import {MockToken} from "./Mocks.sol";
import {MockNFT, MockIdentity, MockBinding, ReenterPayToken, FakeNFT, DirtyBinding} from "./AgentMocks.sol";

contract HandoverBase is Test {
    MockIdentity idr; MockBinding bind; AgentControl ctl; AgentSale sale; MockToken tok; TokyoWork work; MockNFT master;
    address alice = address(0xA11CE); address bob = address(0xB0B); address carol = address(0xCA201); address op = address(0x0F);
    uint256 constant AG = 7; uint256 constant PRICE = 500e6;

    function setUp() public virtual {
        vm.warp(1_800_000_000);
        idr = new MockIdentity(); bind = new MockBinding(); master = new MockNFT(); tok = new MockToken();
        ctl = new AgentControl(address(idr), address(bind));
        sale = new AgentSale(ctl, address(idr));
        work = new TokyoWork(0, address(0), address(0x51), address(0), address(idr), address(0));
        idr.mint(alice, AG);
        address[3] memory who = [alice, bob, carol];
        for (uint256 i; i < 3; i++) { tok.mint(who[i], 1e12); vm.prank(who[i]); tok.approve(address(sale), type(uint256).max); vm.prank(who[i]); tok.approve(address(work), type(uint256).max); }
    }
    function _markets() internal view returns (address[] memory m) { m = new address[](1); m[0] = address(work); }
    function _list() internal { vm.startPrank(alice); idr.approve(address(sale), AG); sale.list(AG, address(tok), PRICE, uint64(block.timestamp + 1 days), address(0)); vm.stopPrank(); }
    function _keys() internal pure returns (string[] memory k) { k = new string[](0); }
    function _snap() internal view returns (bytes32) { return sale.snapshotOf(AG, _markets(), _keys()); }
}

contract AgentControlTest is HandoverBase {
    function test_first_sync_is_epoch_one_and_transfer_makes_it_stale_then_two() public {
        assertEq(ctl.epochOf(AG), 1);                       // virtual epoch before any sync
        assertEq(ctl.sync(AG), 1); assertFalse(ctl.isStale(AG));
        vm.prank(alice); idr.transferFrom(alice, bob, AG);
        assertTrue(ctl.isStale(AG)); assertEq(ctl.epochOf(AG), 2);   // visible before anyone syncs
        assertEq(ctl.sync(AG), 2); assertEq(ctl.controllerOf(AG), bob); assertFalse(ctl.isStale(AG));
    }
    function test_epochAt_gives_history_of_synced_changes() public {
        ctl.sync(AG); uint64 t1 = uint64(vm.getBlockTimestamp());
        vm.warp(vm.getBlockTimestamp() + 10 days); vm.prank(alice); idr.transferFrom(alice, bob, AG); ctl.sync(AG); uint64 t2 = uint64(vm.getBlockTimestamp());
        assertEq(ctl.epochAt(AG, t1 - 1), 0); assertEq(ctl.epochAt(AG, t1), 1); assertEq(ctl.epochAt(AG, t2 - 1), 1); assertEq(ctl.epochAt(AG, t2), 2);
    }
    function test_operator_grant_dies_when_nft_is_sold_even_before_sync_and_does_not_revive() public {
        vm.prank(alice); ctl.grantOperator(AG, op, bytes32(0), uint64(block.timestamp + 30 days));
        assertTrue(ctl.isOperator(AG, op, "any"));
        vm.prank(alice); idr.transferFrom(alice, bob, AG);
        assertFalse(ctl.isOperator(AG, op, "any"), "seller's operator must not survive the sale");
        ctl.sync(AG);
        vm.prank(bob); idr.transferFrom(bob, alice, AG); ctl.sync(AG);          // back to alice: epoch 3
        assertFalse(ctl.isOperator(AG, op, "any"), "an old grant must not revive when the NFT comes back");
    }
    function test_only_controller_grants_and_expiry_and_scope() public {
        vm.prank(bob); vm.expectRevert(IAgentControl.NotController.selector); ctl.grantOperator(AG, op, "s", uint64(block.timestamp + 1 days));
        vm.startPrank(alice);
        vm.expectRevert(IAgentControl.BadExpiry.selector); ctl.grantOperator(AG, op, "s", uint64(block.timestamp));
        vm.expectRevert(IAgentControl.BadExpiry.selector); ctl.grantOperator(AG, op, "s", uint64(block.timestamp + 400 days));
        ctl.grantOperator(AG, op, "s", uint64(block.timestamp + 1 days));
        vm.stopPrank();
        assertTrue(ctl.isOperator(AG, op, "s")); assertFalse(ctl.isOperator(AG, op, "other"));
        vm.warp(block.timestamp + 1 days); assertFalse(ctl.isOperator(AG, op, "s"));
        vm.prank(alice); ctl.revokeOperator(AG, op, "s");
        assertEq(ctl.operatorChanges(AG), 2);
    }
    function test_erc8217_bound_nft_controls_the_agent() public {
        master.mint(alice, 99); bind.set(AG, 0, address(master), 99);        // ERC721 binding
        idr.mint(address(0xDEAD), 8); bind.set(8, 0, address(master), 99);
        assertEq(ctl.controllerOf(AG), alice);                                // the bound token's owner, not the agent token's
        (address nft, uint256 tid) = ctl.controlToken(AG); assertEq(nft, address(master)); assertEq(tid, 99);
        ctl.sync(AG); vm.prank(alice); master.transferFrom(alice, bob, 99);
        assertEq(ctl.controllerOf(AG), bob); assertEq(ctl.epochOf(AG), 2);
    }
    function test_unbound_agent_falls_back_to_agent_token_and_unsupported_binding_reverts() public {
        assertEq(ctl.controllerOf(AG), alice);                                // no binding recorded: UnknownAgent is swallowed
        bind.set(AG, 1, address(master), 1);                                  // ERC1155 binding
        assertEq(ctl.controllerOf(AG), address(0), "unsupported binding: no controller, no revert");
        vm.expectRevert(IAgentControl.Unsupported.selector); ctl.controlToken(AG);
    }
    function test_burned_or_unreadable_token_has_no_controller_and_nobody_can_grant() public {
        AgentControl c2 = new AgentControl(address(0x1234), address(0));      // no such contract
        assertEq(c2.controllerOf(AG), address(0));
        vm.prank(alice); vm.expectRevert(IAgentControl.Unreadable.selector); c2.grantOperator(AG, op, 0, uint64(block.timestamp + 1 days));
    }
}

contract AgentSaleTest is HandoverBase {
    function test_happy_path_nft_moves_seller_paid_epoch_up_wallet_cleared_operator_void() public {
        vm.prank(alice); ctl.grantOperator(AG, op, 0, uint64(block.timestamp + 30 days));
        vm.prank(alice); idr.setAgentWallet(AG, address(0x5A11E7));
        _list(); bytes32 snap = _snap();
        uint256 a0 = tok.balanceOf(alice); uint256 b0 = tok.balanceOf(bob);
        vm.prank(bob); sale.buy(AG, snap, _markets(), _keys(), PRICE);
        assertEq(idr.ownerOf(AG), bob); assertEq(ctl.controllerOf(AG), bob);
        assertEq(tok.balanceOf(alice), a0 + PRICE); assertEq(tok.balanceOf(bob), b0 - PRICE); assertEq(tok.balanceOf(address(sale)), 0);
        assertEq(ctl.epochOf(AG), 2);
        assertFalse(ctl.isOperator(AG, op, 0), "operator must be void after the sale");
        assertEq(idr.getAgentWallet(AG), address(0), "ERC-8004 clears the agent wallet on transfer");
        assertEq(sale.listingOf(AG).seller, address(0));
        assertEq(sale.owed(address(tok)), 0);
    }
    function test_buyer_is_protected_from_a_late_operator_grant_wallet_change_or_new_job() public {
        _list(); bytes32 snap = _snap();
        vm.prank(alice); ctl.grantOperator(AG, op, 0, uint64(block.timestamp + 30 days));            // seller sneaks in an operator
        vm.prank(bob); vm.expectPartialRevert(IAgentSale.SnapshotMismatch.selector); sale.buy(AG, snap, _markets(), _keys(), PRICE);
        bytes32 snap2 = _snap();                                                                    // buyer looks again, sees the change, decides to proceed
        vm.prank(alice); idr.setAgentWallet(AG, address(0xBAD));                                    // seller swaps the wallet after that
        vm.prank(bob); vm.expectPartialRevert(IAgentSale.SnapshotMismatch.selector); sale.buy(AG, snap2, _markets(), _keys(), PRICE);
        bytes32 snap3 = _snap();
        vm.prank(bob); sale.buy(AG, snap3, _markets(), _keys(), PRICE);                                      // with an up to date snapshot it goes through, operator void by epoch
        assertFalse(ctl.isOperator(AG, op, 0));
    }
    function test_sale_refuses_while_work_is_in_flight_and_works_after_it_settles() public {
        I.Terms memory t = I.Terms({token: address(tok), reward: 100e6, bond: 0, deadline: uint64(block.timestamp + 3 days), reviewWindow: 72 hours, escalateWindow: 48 hours, rulingWindow: 7 days,
            rejectBps: 0, rulingLapseBps: 10_000, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: address(0), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: bytes32(0), parent: bytes32(0)});
        vm.prank(carol); bytes32 jid = work.post(t);
        vm.prank(alice); work.accept(jid, AG);
        assertEq(work.openJobsOf(AG), 1);
        _list(); bytes32 snap = _snap();
        vm.prank(bob); vm.expectRevert(abi.encodeWithSelector(IAgentSale.OpenJobs.selector, address(work), 1)); sale.buy(AG, snap, _markets(), _keys(), PRICE);
        vm.prank(alice); work.deliver(jid, keccak256("done")); vm.prank(carol); work.approve(jid);
        assertEq(work.openJobsOf(AG), 0);
        bytes32 sn1 = _snap(); vm.prank(bob); sale.buy(AG, sn1, _markets(), _keys(), PRICE);
        assertEq(idr.ownerOf(AG), bob);
    }
    function test_open_job_counter_drops_on_every_exit_path() public {
        I.Terms memory t = I.Terms({token: address(tok), reward: 100e6, bond: 10e6, deadline: uint64(block.timestamp + 3 days), reviewWindow: 72 hours, escalateWindow: 48 hours, rulingWindow: 7 days,
            rejectBps: 0, rulingLapseBps: 10_000, forfeitToPosterBps: 0, silenceBps: 10_000, arbiter: address(0), admitter: address(0), reservedFor: address(0), reservedUntil: 0, contentHash: bytes32(0), parent: bytes32(0)});
        vm.prank(carol); bytes32 jid = work.post(t); vm.prank(alice); work.accept(jid, AG); assertEq(work.openJobsOf(AG), 1);
        vm.warp(block.timestamp + 3 days + 1); work.expire(jid); assertEq(work.openJobsOf(AG), 0);   // abandoned
    }
    function test_listing_guards() public {
        vm.prank(bob); vm.expectRevert(IAgentSale.NotSeller.selector); sale.list(AG, address(tok), PRICE, uint64(block.timestamp + 1 days), address(0));
        vm.startPrank(alice);
        vm.expectRevert(IAgentSale.NotApproved.selector); sale.list(AG, address(tok), PRICE, uint64(block.timestamp + 1 days), address(0));   // no approval yet
        idr.approve(address(sale), AG);
        vm.expectRevert(IAgentSale.BadListing.selector); sale.list(AG, address(tok), 0, uint64(block.timestamp + 1 days), address(0));
        vm.expectRevert(IAgentSale.BadListing.selector); sale.list(AG, address(tok), PRICE, uint64(block.timestamp + 31 days), address(0));
        vm.expectRevert(IAgentSale.BadListing.selector); sale.list(AG, address(0x99), PRICE, uint64(block.timestamp + 1 days), address(0));
        sale.list(AG, address(tok), PRICE, uint64(block.timestamp + 1 days), bob);
        vm.stopPrank();
        bytes32 snap = _snap();
        vm.prank(carol); vm.expectRevert(IAgentSale.NotForYou.selector); sale.buy(AG, snap, _markets(), _keys(), PRICE);
        vm.prank(alice); vm.expectRevert(IAgentSale.NotForYou.selector); sale.buy(AG, snap, _markets(), _keys(), PRICE);
        vm.prank(bob); vm.expectRevert(IAgentSale.PriceTooHigh.selector); sale.buy(AG, snap, _markets(), _keys(), PRICE - 1);
        vm.warp(block.timestamp + 1 days);
        vm.prank(bob); vm.expectRevert(IAgentSale.ListingExpired.selector); sale.buy(AG, snap, _markets(), _keys(), PRICE);
    }
    function test_seller_moving_the_nft_away_makes_the_listing_stale_and_anyone_can_cancel() public {
        _list(); bytes32 snap = _snap();
        vm.prank(alice); idr.transferFrom(alice, carol, AG);
        vm.prank(bob); vm.expectRevert(IAgentSale.Stale.selector); sale.buy(AG, snap, _markets(), _keys(), PRICE);
        vm.prank(bob); sale.cancel(AG);                                       // a stranger may clear a dead listing
        assertEq(sale.listingOf(AG).seller, address(0));
    }
    function test_seller_cannot_buy_their_own_open_listing() public {
        _list(); bytes32 sn = _snap();
        vm.prank(alice); vm.expectRevert(IAgentSale.NotForYou.selector); sale.buy(AG, sn, _markets(), _keys(), PRICE);
        assertEq(ctl.epochOf(AG), 1);                                          // no fake handover record
    }
    function test_only_seller_can_cancel_a_live_listing() public {
        _list(); vm.prank(bob); vm.expectRevert(IAgentSale.NotSeller.selector); sale.cancel(AG);
        vm.prank(alice); sale.cancel(AG);
        vm.prank(alice); vm.expectRevert(IAgentSale.NoListing.selector); sale.cancel(AG);
    }
    function test_revoked_approval_makes_buy_revert_and_buyer_keeps_money() public {
        _list(); bytes32 snap = _snap(); uint256 b0 = tok.balanceOf(bob);
        vm.prank(alice); idr.approve(address(0), AG);
        vm.prank(bob); vm.expectRevert(IAgentSale.NotApproved.selector); sale.buy(AG, snap, _markets(), _keys(), PRICE);
        assertEq(tok.balanceOf(bob), b0); assertEq(tok.balanceOf(address(sale)), 0);
    }
    function test_a_market_that_cannot_answer_is_refused_not_ignored() public {
        _list(); address[] memory bad = new address[](1); bad[0] = address(0xBEEF);
        vm.expectRevert(IAgentSale.BadListing.selector); sale.snapshotOf(AG, bad, _keys());
    }
    function test_blocklisted_seller_is_paid_as_a_credit_and_the_sale_still_completes() public {
        _list(); tok.setBlocked(alice, true);
        bytes32 sn2 = _snap(); vm.prank(bob); sale.buy(AG, sn2, _markets(), _keys(), PRICE);
        assertEq(idr.ownerOf(AG), bob); assertEq(sale.claimable(address(tok), alice), PRICE); assertEq(sale.owed(address(tok)), PRICE);
        tok.setBlocked(alice, false);
        vm.prank(alice); sale.withdraw(address(tok), alice);
        assertEq(sale.owed(address(tok)), 0); assertEq(tok.balanceOf(address(sale)), 0);
    }
    function test_fee_on_transfer_payment_token_is_refused() public {
        tok.setFee(100); _list();
        bytes32 sn3 = _snap(); vm.prank(bob); vm.expectRevert(IAgentSale.BadToken.selector); sale.buy(AG, sn3, _markets(), _keys(), PRICE);
        assertEq(idr.ownerOf(AG), alice);
    }
    function test_reentrancy_through_the_payout_token_is_blocked_and_seller_is_still_paid() public {
        ReenterPayToken rt = new ReenterPayToken(); rt.mint(bob, 1e12); vm.prank(bob); rt.approve(address(sale), type(uint256).max);
        vm.startPrank(alice); idr.approve(address(sale), AG); sale.list(AG, address(rt), PRICE, uint64(block.timestamp + 1 days), address(0)); vm.stopPrank();
        bytes32 snap = _snap();
        rt.arm(address(sale), abi.encodeWithSelector(sale.cancel.selector, AG));      // the payout tries to cancel/relist mid-call
        vm.prank(bob); sale.buy(AG, snap, _markets(), _keys(), PRICE);
        assertTrue(rt.tried()); assertFalse(rt.lastReentryOk(), "re-entry must fail");
        assertEq(rt.balanceOf(alice), PRICE); assertEq(idr.ownerOf(AG), bob);
    }
    function testFuzz_price_is_conserved(uint256 price) public {
        price = bound(price, 1, 1e12);
        vm.startPrank(alice); idr.approve(address(sale), AG); sale.list(AG, address(tok), price, uint64(block.timestamp + 1 days), address(0)); vm.stopPrank();
        uint256 total = tok.balanceOf(alice) + tok.balanceOf(bob);
        bytes32 sn4 = _snap(); vm.prank(bob); sale.buy(AG, sn4, _markets(), _keys(), price);
        assertEq(tok.balanceOf(alice) + tok.balanceOf(bob), total); assertEq(tok.balanceOf(address(sale)), 0); assertEq(sale.owed(address(tok)), 0);
    }
    function test_agent_jobs_interface_is_advertised_by_the_work_market() public view {
        assertTrue(work.supportsInterface(type(ITokyoWorkAgentJobs).interfaceId));
    }
}

/// @dev Regression tests for the 24 Dec red team of the handover contracts. Each failed (or showed a hole) before the fix.
/// @dev A seller contract that, when paid in ETH, tries to take the agent back from the buyer (the buyer had approved it earlier).
contract StealBackSeller {
    MockIdentity idr; address buyer; uint256 id; bool public tried;
    constructor(MockIdentity i) { idr = i; }
    function arm(address b, uint256 agent) external { buyer = b; id = agent; }
    function list(AgentSale sale, uint256 agent, uint256 price) external { idr.approve(address(sale), agent); sale.list(agent, address(0), price, uint64(block.timestamp + 1 days), address(0)); }
    receive() external payable { tried = true; idr.transferFrom(buyer, address(this), id); }
}

contract SaleFinalCheckTest is HandoverBase {
    function test_a_payout_callback_that_takes_the_agent_back_undoes_the_whole_sale() public {
        StealBackSeller seller = new StealBackSeller(idr); uint256 AG2 = 8;
        idr.mint(address(seller), AG2);
        seller.list(sale, AG2, 1 ether); seller.arm(bob, AG2);
        vm.deal(bob, 2 ether);
        vm.prank(bob); idr.setApprovalForAll(address(seller), true);                                // an old approval the buyer forgot
        bytes32 snap = sale.snapshotOf(AG2, _markets(), _keys());
        vm.prank(bob); vm.expectRevert(IAgentSale.Stale.selector); sale.buy{value: 1 ether}(AG2, snap, _markets(), _keys(), 1 ether);
        assertEq(idr.ownerOf(AG2), address(seller)); assertEq(bob.balance, 2 ether, "the buyer's money is back");
    }
}

contract HandoverFixesTest is HandoverBase {
    // sale F1: relisting in another token, same unit price, is caught because the snapshot covers the listing terms
    function test_relist_in_another_token_voids_the_buyers_snapshot() public {
        _list(); bytes32 sn = _snap();
        MockToken rich = new MockToken(); rich.mint(bob, 1e12); vm.prank(bob); rich.approve(address(sale), type(uint256).max);
        vm.startPrank(alice); sale.cancel(AG); sale.list(AG, address(rich), PRICE, uint64(block.timestamp + 1 days), address(0)); vm.stopPrank();
        vm.prank(bob); vm.expectPartialRevert(IAgentSale.SnapshotMismatch.selector); sale.buy(AG, sn, _markets(), _keys(), PRICE);
        assertEq(rich.balanceOf(bob), 1e12);
    }
    // sale F2: URI and listed metadata are in the snapshot; unlisted metadata is a documented limit
    function test_agent_uri_swap_voids_the_snapshot() public {
        vm.prank(alice); idr.setAgentURI(AG, "ipfs://good"); _list(); bytes32 sn = _snap();
        vm.prank(alice); idr.setAgentURI(AG, "ipfs://evil");
        vm.prank(bob); vm.expectPartialRevert(IAgentSale.SnapshotMismatch.selector); sale.buy(AG, sn, _markets(), _keys(), PRICE);
    }
    function test_listed_metadata_key_is_covered_unlisted_key_is_a_known_limit() public {
        string[] memory keys = new string[](1); keys[0] = "role";
        vm.prank(alice); idr.setMetadata(AG, "role", "scout"); _list();
        bytes32 snK = sale.snapshotOf(AG, _markets(), keys); bytes32 snN = _snap();
        vm.prank(alice); idr.setMetadata(AG, "role", "thief");
        vm.prank(bob); vm.expectPartialRevert(IAgentSale.SnapshotMismatch.selector); sale.buy(AG, snK, _markets(), keys, PRICE);   // the buyer listed the key: caught
        vm.prank(bob); sale.buy(AG, snN, _markets(), _keys(), PRICE);                                                          // the buyer did not: the sale goes through (documented)
        assertEq(idr.ownerOf(AG), bob);
    }
    // sale F3 / control F3: binding written after the snapshot, and a seller who keeps the real ERC-8004 token
    function test_binding_added_after_the_snapshot_voids_it() public {
        _list(); bytes32 sn = _snap();
        FakeNFT fake = new FakeNFT(); fake.mint(alice, 1); vm.prank(alice); fake.setApprovalForAll(address(sale), true);
        bind.set(AG, 0, address(fake), 1);                                                                                       // seller points the agent at a label NFT
        vm.prank(bob); vm.expectPartialRevert(IAgentSale.SnapshotMismatch.selector); sale.buy(AG, sn, _markets(), _keys(), PRICE);
    }
    /// @dev v0.3: the snapshot also pins the ERC-8217 registration (`bindingHashOf`), not just the token it resolves to.
    function test_snapshot_changes_when_the_binding_registration_changes_but_the_token_does_not() public {
        master.mint(alice, 99); bind.set(AG, 0, address(master), 99);
        address[] memory mk = _markets(); string[] memory ks = _keys();
        bytes32 before_ = sale.snapshotOf(AG, mk, ks);
        bind.setSalt(AG, 1);                                                                 // same control token, same controller, different registration
        assertEq(ctl.controllerOf(AG), alice);
        assertTrue(sale.snapshotOf(AG, mk, ks) != before_, "binding hash must be part of the snapshot");
    }
    function test_agent_with_no_binding_singleton_still_has_a_snapshot() public {
        AgentControl plain = new AgentControl(address(idr), address(0)); AgentSale s2 = new AgentSale(plain, address(idr));
        assertTrue(s2.snapshotOf(AG, _markets(), _keys()) != bytes32(0));
    }
    function test_bound_agent_sale_hands_over_both_tokens() public {
        master.mint(alice, 99); bind.set(AG, 0, address(master), 99);                        // agent token (id 7) and the bound NFT (id 99) both with alice
        vm.startPrank(alice); master.setApprovalForAll(address(sale), true); idr.approve(address(sale), AG); sale.list(AG, address(tok), PRICE, uint64(block.timestamp + 1 days), address(0)); vm.stopPrank();
        bytes32 sn = _snap();
        vm.prank(bob); sale.buy(AG, sn, _markets(), _keys(), PRICE);
        assertEq(master.ownerOf(99), bob); assertEq(idr.ownerOf(AG), bob, "the ERC-8004 token must travel with the bound NFT"); assertEq(ctl.controllerOf(AG), bob); assertEq(ctl.epochOf(AG), 2);
    }
    function test_bound_sale_needs_approval_for_the_agent_token_too() public {
        master.mint(alice, 99); bind.set(AG, 0, address(master), 99);
        vm.startPrank(alice); master.setApprovalForAll(address(sale), true); sale.list(AG, address(tok), PRICE, uint64(block.timestamp + 1 days), address(0)); vm.stopPrank();   // no approval for idr token 7
        bytes32 sn = _snap();
        vm.prank(bob); vm.expectRevert(IAgentSale.NotApproved.selector); sale.buy(AG, sn, _markets(), _keys(), PRICE);
        assertEq(master.ownerOf(99), alice); assertEq(idr.ownerOf(AG), alice);
    }
    // interop review HO-03: the seller parks the ERC-8004 token with a second address and sells only the label NFT
    function test_seller_cannot_park_the_agent_token_with_a_second_address_and_sell_the_label() public {
        address alice2 = address(0xA11CE2);
        master.mint(alice, 99); bind.set(AG, 0, address(master), 99);
        vm.prank(alice); idr.transferFrom(alice, alice2, AG);                                 // authority over URI, metadata and wallet stays with alice2
        vm.startPrank(alice); master.setApprovalForAll(address(sale), true);
        vm.expectRevert(IAgentSale.AgentTokenNotWithSeller.selector); sale.list(AG, address(tok), PRICE, uint64(block.timestamp + 1 days), address(0));   // refused at listing now: a listing that could never be bought is not allowed to exist
        vm.stopPrank();
        assertEq(master.ownerOf(99), alice); assertEq(idr.ownerOf(AG), alice2);
    }
    function test_bound_agent_whose_agent_token_sits_with_a_third_party_is_refused() public {
        master.mint(alice, 99); bind.set(AG, 0, address(master), 99);
        vm.prank(alice); idr.transferFrom(alice, address(bind), AG);                         // registration held by the binding side
        vm.startPrank(alice); master.setApprovalForAll(address(sale), true);
        vm.expectRevert(IAgentSale.AgentTokenNotWithSeller.selector); sale.list(AG, address(tok), PRICE, uint64(block.timestamp + 1 days), address(0));   // refused at listing now: a listing that could never be bought is not allowed to exist
        vm.stopPrank();
    }
    // control F2a / F2b: wildcard
    function test_stale_specific_grant_does_not_shadow_a_valid_wildcard() public {
        vm.prank(alice); ctl.grantOperator(AG, op, "s", uint64(block.timestamp + 10 days));
        vm.prank(alice); idr.transferFrom(alice, bob, AG);
        vm.prank(bob); ctl.grantOperator(AG, op, bytes32(0), uint64(block.timestamp + 10 days));
        assertTrue(ctl.isOperator(AG, op, "s"), "bob's valid wildcard must cover scope s even though alice's specific grant is stale");
    }
    function test_revoking_a_specific_scope_does_not_remove_a_wildcard_grant_documented() public {
        vm.startPrank(alice); ctl.grantOperator(AG, op, bytes32(0), uint64(block.timestamp + 10 days)); ctl.revokeOperator(AG, op, "s"); vm.stopPrank();
        assertTrue(ctl.isOperator(AG, op, "s"));                                           // documented: revoke scope 0 to remove a wildcard
        vm.prank(alice); ctl.revokeOperator(AG, op, bytes32(0)); assertFalse(ctl.isOperator(AG, op, "s"));
    }
    // control F1: the ABA limit, pinned so nobody thinks it is solved
    function test_known_limit_transfer_away_and_back_without_any_sync_revives_a_grant() public {
        vm.prank(alice); ctl.grantOperator(AG, op, bytes32(0), uint64(block.timestamp + 10 days));
        vm.prank(alice); idr.transferFrom(alice, bob, AG); vm.prank(bob); idr.transferFrom(bob, alice, AG);   // nobody observed bob's tenure
        assertTrue(ctl.isOperator(AG, op, 0), "KNOWN LIMIT: plain ERC-721 gives no hook, an unobserved round trip is invisible");
        // with a sync in between (any listing, grant, sale or keeper call) the same sequence is caught
        vm.prank(alice); ctl.grantOperator(AG, address(0x22), bytes32(0), uint64(block.timestamp + 10 days));
        vm.prank(alice); idr.transferFrom(alice, bob, AG); ctl.sync(AG); vm.prank(bob); idr.transferFrom(bob, alice, AG);
        assertFalse(ctl.isOperator(AG, address(0x22), 0)); assertEq(ctl.epochOf(AG), 3);
    }
    // control spec mismatch and dirty data: third parties never get a revert from the views
    function test_views_do_not_revert_for_unsupported_or_dirty_bindings() public {
        bind.set(AG, 1, address(master), 1);
        assertFalse(ctl.isOperator(AG, op, 0)); ctl.epochOf(AG); assertEq(ctl.controllerOf(AG), address(0));
        AgentControl c2 = new AgentControl(address(idr), address(new DirtyBinding()));
        assertEq(c2.controllerOf(AG), address(0)); assertFalse(c2.isOperator(AG, op, 0));
        vm.prank(alice); vm.expectRevert(IAgentControl.Unreadable.selector); c2.grantOperator(AG, op, 0, uint64(block.timestamp + 1 days));
    }
}
