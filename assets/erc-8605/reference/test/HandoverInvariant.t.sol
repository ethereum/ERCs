// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test, Vm} from "forge-std/Test.sol";
import {AgentControl} from "../src/AgentControl.sol";
import {AgentSale} from "../src/AgentSale.sol";
import {IAgentSale} from "../src/IAgentHandover.sol";
import {MockToken} from "./Mocks.sol";
import {MockNFT, MockIdentity, MockBinding} from "./AgentMocks.sol";

contract MockMarket { mapping(uint256 => uint256) public openJobsOf; mapping(uint256 => uint256) public detachedCountOf; function setOpen(uint256 a, uint256 n) external { openJobsOf[a] = n; } }

/// @dev Random sequences of: direct NFT transfers, approvals, listings, cancels, grants, revokes, syncs, agent edits, market job counts, buys with fresh or stale snapshots,
///      warps, a blocklisted seller and a fee-on-transfer token. Ghost state mirrors what MUST be true; violations are recorded and asserted by the invariant contract.
contract HandoverHandler is Test {
    AgentControl public ctl; AgentSale public sale; MockToken public tok; MockIdentity public idr; MockBinding public bind; MockNFT public master; MockMarket public mk;
    address[3] public actors = [address(0xA1), address(0xA2), address(0xA3)];
    address[2] public ops = [address(0x0F1), address(0x0F2)];
    bytes32[2] public scopes = [bytes32(0), keccak256("s")];
    uint256 public constant N = 4;      // agents 1,3 plain; 2 bound to master#20; 4 bound with an unsupported standard

    struct G { uint256 agent; address operator; bytes32 scope; address controller; uint64 expiresAt; bool dead; bool revoked; bool exists; }
    G[3][2][5] public latest;           // [agent][op][scopeIdx]  (agent index 1..4; 0 unused)
    bytes32[5] public saved;            // stale snapshots

    string public violation; uint256 public buys; uint256 public fails; uint256 public stales; uint256 public grants;

    constructor() {
        vm.warp(1_800_000_000);
        idr = new MockIdentity(); bind = new MockBinding(); master = new MockNFT(); tok = new MockToken(); mk = new MockMarket();
        ctl = new AgentControl(address(idr), address(bind)); sale = new AgentSale(ctl, address(idr));
        idr.mint(actors[0], 1); idr.mint(actors[1], 2); idr.mint(actors[2], 3); idr.mint(actors[0], 4);
        master.mint(actors[0], 20); master.mint(actors[0], 21);
        bind.set(2, 0, address(master), 20); bind.set(4, 1, address(master), 21);
        for (uint256 i; i < 3; i++) { tok.mint(actors[i], 1e12); vm.prank(actors[i]); tok.approve(address(sale), type(uint256).max); }
    }
    function _a(uint256 s) internal view returns (address) { return actors[s % 3]; }
    function _ag(uint256 s) internal pure returns (uint256) { return 1 + (s % 4); }
    function _nft(uint256 ag) internal view returns (address n, uint256 t) { if (ag == 2) return (address(master), 20); if (ag == 4) return (address(master), 21); return (address(idr), ag); }
    function _ctrl(uint256 ag) internal view returns (address) { return ctl.controllerOf(ag); }
    function _fail(string memory s) internal { if (bytes(violation).length == 0) violation = s; }
    function _mk(bool use) internal view returns (address[] memory a) { if (use) { a = new address[](1); a[0] = address(mk); } else a = new address[](0); }
    function _keys(bool use) internal pure returns (string[] memory k) { if (use) { k = new string[](1); k[0] = "k1"; } else k = new string[](0); }

    // ---------- ghost bookkeeping for operator grants
    function _alive(G memory g) internal view returns (bool) { return g.exists && !g.dead && !g.revoked && _ctrl(g.agent) == g.controller && g.controller != address(0) && block.timestamp < g.expiresAt; }
    /// @dev call before and after every action that calls `sync` inside; `d` = controller of each agent before. If it differs from a grant's controller (before or after), a sync saw it: that grant is dead for good.
    function _markDead(uint256 ag, address before_) internal {
        address nowC = _ctrl(ag);
        for (uint256 o; o < 2; o++) for (uint256 sc; sc < 2; sc++) {
            G storage g = latest[ag][o][sc];
            if (g.exists && (before_ != g.controller || nowC != g.controller)) g.dead = true;
        }
    }
    function checkOperators() public view returns (string memory) {
        for (uint256 ag = 1; ag <= N; ag++) for (uint256 o; o < 2; o++) for (uint256 sc; sc < 2; sc++) {
            bool expect = _alive(latest[ag][o][sc]) || (sc != 0 && _alive(latest[ag][o][0]));
            if (ctl.isOperator(ag, ops[o], scopes[sc]) != expect) return "isOperator != ghost";
        }
        return "";
    }

    // ---------- actions
    function transferNft(uint256 s, uint256 to) external {
        uint256 ag = _ag(s); (address n, uint256 t) = _nft(ag); address owner = MockNFT(n).ownerOf(t); address dst = _a(to);
        if (owner == address(0) || owner == dst) return;
        vm.prank(owner); MockNFT(n).transferFrom(owner, dst, t);   // an ordinary transfer outside the sale (nobody syncs)
    }
    function approveSale(uint256 s, bool all) external {
        uint256 ag = _ag(s); (address n, uint256 t) = _nft(ag); address owner = MockNFT(n).ownerOf(t);
        vm.startPrank(owner); if (all) MockNFT(n).setApprovalForAll(address(sale), true); else MockNFT(n).approve(address(sale), t); vm.stopPrank();
    }
    function unapprove(uint256 s) external {
        uint256 ag = _ag(s); (address n, uint256 t) = _nft(ag); address owner = MockNFT(n).ownerOf(t);
        vm.startPrank(owner); MockNFT(n).setApprovalForAll(address(sale), false); MockNFT(n).approve(address(0), t); vm.stopPrank();
    }
    function sync(uint256 s) external { uint256 ag = _ag(s); address b = _ctrl(ag); ctl.sync(ag); _markDead(ag, b); }
    function grant(uint256 s, uint256 who, uint256 o, uint256 sc, uint64 ttl) external {
        uint256 ag = _ag(s); address c = _a(who); o %= 2; sc %= 2; ttl = uint64(bound(ttl, 1, 400 days)); address b = _ctrl(ag);
        uint64 exp = uint64(block.timestamp) + ttl;
        vm.prank(c); try ctl.grantOperator(ag, ops[o], scopes[sc], exp) {
            _markDead(ag, b);
            G storage g = latest[ag][o][sc];
            latest[ag][o][sc] = G(ag, ops[o], scopes[sc], c, exp, false, false, true); grants++; g;
            if (c != _ctrl(ag)) _fail("grant by non-controller succeeded");
        } catch {}
    }
    function revoke(uint256 s, uint256 who, uint256 o, uint256 sc) external {
        uint256 ag = _ag(s); address c = _a(who); o %= 2; sc %= 2; address b = _ctrl(ag);
        vm.prank(c); try ctl.revokeOperator(ag, ops[o], scopes[sc]) {
            _markDead(ag, b); latest[ag][o][sc].revoked = true;
            if (c != _ctrl(ag)) _fail("revoke by non-controller succeeded");
        } catch {}
    }
    function editAgent(uint256 s, uint8 what) external {
        uint256 ag = _ag(s); address o = idr.ownerOf(ag);
        vm.startPrank(o);
        if (what % 3 == 0) idr.setAgentWallet(ag, address(uint160(0x7000 + what))); else if (what % 3 == 1) idr.setAgentURI(ag, string(abi.encodePacked("u", what))); else idr.setMetadata(ag, "k1", abi.encodePacked(what));
        vm.stopPrank();
    }
    function setOpen(uint256 s, uint8 n) external { mk.setOpen(_ag(s), n % 5 == 0 ? 1 : 0); }
    function warp(uint256 k) external { vm.warp(block.timestamp + (k % 3 == 0 ? 1 hours : k % 3 == 1 ? 2 days : 40 days)); }
    function blockSeller(uint256 who, bool on) external { tok.setBlocked(_a(who), on); }
    function feeOn(bool on) external { tok.setFee(on ? 100 : 0); }
    function snapshotNow(uint256 s, bool useMk, bool useKeys) external { uint256 ag = _ag(s); saved[ag] = sale.snapshotOf(ag, _mk(useMk), _keys(useKeys)); }

    function list(uint256 s, uint256 who, uint256 price, uint32 ttl, uint8 onlySel) external {
        uint256 ag = _ag(s); address c = _a(who); address b = _ctrl(ag);
        price = bound(price, 1, 1e9); uint64 exp = uint64(block.timestamp + bound(ttl, 1 hours, 30 days));
        address only = onlySel % 3 == 0 ? _a(who + 1) : address(0);
        if (ctl.controllerOf(ag) == c && onlySel % 4 != 3) { (address n, uint256 t) = _nft(ag); vm.prank(c); MockNFT(n).approve(address(sale), t); }   // 3 times in 4 the seller approves first
        vm.prank(c); try sale.list(ag, address(tok), price, exp, only) {
            _markDead(ag, b);
            if (_ctrl(ag) != c) _fail("non-controller listed");
        } catch {}
    }
    function cancel(uint256 s, uint256 who) external { uint256 ag = _ag(s); address c = _a(who); address b = _ctrl(ag); vm.prank(c); try sale.cancel(ag) { _markDead(ag, b); } catch {} }   // cancel syncs now, so a stale grant dies there too
    function withdraw(uint256 who) external { address c = _a(who); vm.prank(c); try sale.withdraw(address(tok), c) {} catch {} }

    struct Pre { address owner; uint256 buyerBal; uint256 sellerTot; uint256 saleBal; address seller; uint256 price; address nft; uint256 tid; uint256 open; }
    struct Ctx { uint256 ag; address buyer; bytes32 fresh; bytes32 expected; address b; uint256 feeBps; uint256 jobs; bool useMk; }
    function buy(uint256 s, uint256 who, uint8 mode, bool useMk, bool useKeys) external {
        Ctx memory c; c.ag = _ag(s); c.buyer = _a(who); c.useMk = useMk;
        { IAgentSale.Listing memory l0 = sale.listingOf(c.ag); if (who % 4 != 0 && l0.seller != address(0)) c.buyer = l0.onlyBuyer != address(0) ? l0.onlyBuyer : (l0.seller == actors[0] ? actors[1] : actors[0]); }
        Pre memory p = _pre(c.ag, c.buyer);
        address[] memory ms = _mk(useMk); string[] memory ks = _keys(useKeys);
        c.fresh = sale.snapshotOf(c.ag, ms, ks);                       // computed BEFORE the prank
        c.expected = mode % 4 == 0 ? saved[c.ag] : c.fresh;            // 1/3 of the time a snapshot saved earlier (usually stale)
        c.b = _ctrl(c.ag); c.feeBps = tok.feeBps(); c.jobs = mk.openJobsOf(c.ag);
        vm.prank(c.buyer); try sale.buy(c.ag, c.expected, ms, ks, type(uint256).max) { buys++; _afterBuy(c, p); } catch { fails++; _afterRevert(c, p); }
    }
    function _afterBuy(Ctx memory c, Pre memory p) internal {
        if (c.expected != c.fresh) _fail("buy succeeded with a snapshot that does not match the live state");
        if (c.useMk && c.jobs != 0) _fail("buy succeeded with an open job in a listed market");
        if (p.price * c.feeBps / 10_000 != 0) _fail("buy succeeded with a fee-on-transfer token");
        if (MockNFT(p.nft).ownerOf(p.tid) != c.buyer) _fail("NFT did not move on a successful buy");
        if (tok.balanceOf(c.buyer) + p.price != p.buyerBal) _fail("buyer did not pay exactly the price");
        if (tok.balanceOf(p.seller) + sale.claimable(address(tok), p.seller) != p.sellerTot + p.price) _fail("seller not paid (or credited) exactly the price");
        if (sale.listingOf(c.ag).seller != address(0)) _fail("listing survived the sale");
        if (ctl.isStale(c.ag)) _fail("control change left unsynced by buy");
        _markDead(c.ag, c.b);
        for (uint256 o; o < 2; o++) for (uint256 sc; sc < 2; sc++) if (ctl.isOperator(c.ag, ops[o], scopes[sc])) _fail("operator survived a sale");
    }
    function _afterRevert(Ctx memory c, Pre memory p) internal {
        if (MockNFT(p.nft).ownerOf(p.tid) != p.owner) _fail("NFT moved although buy reverted");
        if (tok.balanceOf(c.buyer) != p.buyerBal) _fail("buyer lost money on a reverted buy");
        if (tok.balanceOf(p.seller) + sale.claimable(address(tok), p.seller) != p.sellerTot) _fail("seller balance moved on a reverted buy");
    }
    function _pre(uint256 ag, address buyer) internal view returns (Pre memory p) {
        (address n, uint256 t) = _nft(ag);
        IAgentSale.Listing memory l = sale.listingOf(ag);
        p = Pre(MockNFT(n).ownerOf(t), tok.balanceOf(buyer), tok.balanceOf(l.seller) + sale.claimable(address(tok), l.seller), tok.balanceOf(address(sale)), l.seller, l.price, n, t, 0);
    }
}

contract HandoverInvariantTest is Test {
    HandoverHandler h;
    function setUp() public {
        h = new HandoverHandler(); targetContract(address(h));
        bytes4[] memory q = new bytes4[](33);
        q[0] = h.transferNft.selector; q[1] = h.approveSale.selector; q[2] = h.unapprove.selector; q[3] = h.sync.selector; q[4] = h.grant.selector; q[5] = h.revoke.selector;
        q[6] = h.editAgent.selector; q[7] = h.setOpen.selector; q[8] = h.warp.selector; q[9] = h.blockSeller.selector; q[10] = h.feeOn.selector; q[11] = h.snapshotNow.selector;
        q[12] = h.list.selector; q[13] = h.cancel.selector; q[14] = h.withdraw.selector; q[15] = h.buy.selector;
        q[16] = h.list.selector; q[17] = h.list.selector; q[18] = h.buy.selector; q[19] = h.buy.selector; q[20] = h.buy.selector; q[21] = h.grant.selector; q[22] = h.grant.selector;
        q[23] = h.transferNft.selector; q[24] = h.sync.selector; q[25] = h.snapshotNow.selector; q[26] = h.list.selector; q[27] = h.buy.selector; q[28] = h.revoke.selector;
        q[29] = h.editAgent.selector; q[30] = h.buy.selector; q[31] = h.list.selector; q[32] = h.approveSale.selector;
        targetSelector(FuzzSelector({addr: address(h), selectors: q}));
    }
    function _tok() internal view returns (MockToken) { return h.tok(); }
    function invariant_no_violation_recorded() public view { assertEq(h.violation(), ""); }
    function invariant_operator_grants_never_survive_a_control_change() public view { assertEq(h.checkOperators(), ""); }
    function invariant_sale_holds_exactly_what_it_owes() public view {
        AgentSale s = h.sale(); MockToken t = _tok();
        assertEq(t.balanceOf(address(s)), s.owed(address(t)));
        uint256 c; for (uint256 i; i < 3; i++) c += s.claimable(address(t), h.actors(i));
        assertEq(s.owed(address(t)), c);
    }
    function invariant_views_never_revert_for_unsupported_agent() public view {
        AgentControl c = h.ctl();
        c.controllerOf(4); c.epochOf(4); c.isStale(4); c.isOperator(4, address(1), bytes32(0));
        assertEq(c.controllerOf(4), address(0));
    }
    function afterInvariant() public {
    }
}
