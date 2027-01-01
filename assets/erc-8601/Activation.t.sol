// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {ActivationBase, ActivationMirror, IDualNatureActivationMirror, IERC721Receiver} from "./Activation.sol";

interface Vm {
    function deployCode(string calldata artifact, bytes calldata args) external returns (address);
    function prank(address sender) external;
    function deal(address account, uint256 balance) external;
    function expectRevert() external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

/// Test fixture for one seller, one immutable mirror and ID, and a price of one wei.
/// The buyer chooses the listing contract and supplies the expected state independently.
contract Listing {
    ActivationMirror immutable mirror;
    address immutable seller;
    uint256 immutable tokenId;
    IDualNatureActivationMirror.State public listed;
    bool public open;

    error TermsChanged();

    constructor(ActivationMirror mirror_, address seller_, uint256 tokenId_) {
        mirror = mirror_;
        seller = seller_;
        tokenId = tokenId_;
    }

    function list() external {
        require(msg.sender == seller && mirror.ownerOf(tokenId) == seller);
        listed = mirror.activationState(tokenId);
        open = true;
    }

    function buy(IDualNatureActivationMirror.State expected) external payable {
        require(open && msg.value == 1 wei);
        if (listed != expected) revert TermsChanged();
        open = false;
        // Pay the fixture's EOA first to exercise rollback if delivery fails.
        (bool paid,) = payable(seller).call{value: msg.value}("");
        require(paid);
        mirror.safeTransferFromWithState(seller, msg.sender, tokenId, expected, hex"42");
    }
}

/// Test numbers follow the rows of the specification's Test Cases table.
abstract contract PairFixture {
    Vm constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address constant ALICE = address(0xA11CE);
    address constant BOB = address(0xB0B);
    uint256 constant U = 1000;
    IDualNatureActivationMirror.State constant LINKED = IDualNatureActivationMirror.State.Linked;
    IDualNatureActivationMirror.State constant REDEEMABLE = IDualNatureActivationMirror.State.Redeemable;
    IDualNatureActivationMirror.State constant PERMANENT = IDualNatureActivationMirror.State.Permanent;

    ActivationBase base;
    ActivationMirror mirror;

    function setUp() public {
        _pair(true, true);
    }

    function _pair(bool redeemable, bool permanent) internal {
        bytes memory args = abi.encode(U, redeemable, permanent, type(uint256).max);
        base = ActivationBase(vm.deployCode("Activation.sol:ActivationBase", args));
        mirror = ActivationMirror(base.mirrorERC721());
        base.mint(ALICE, 2 * U);
        (bool canRedeem, bool canMakePermanent) = base.activationModes();
        assert(canRedeem == redeemable && canMakePermanent == permanent);
        assert(!base.getSkipNFT(ALICE) && !base.getSkipNFT(BOB));
        _token(42, ALICE, LINKED);
        _token(43, ALICE, LINKED);
        _wallet(ALICE, 2 * U, 2);
        _wallet(BOB, 0, 0);
        _supply(2 * U, 0);
    }

    function _supply(uint256 liquid, uint256 claims) internal view {
        assert(base.totalSupply() == liquid && base.redeemableSupply() == claims);
    }

    function _wallet(address account, uint256 liquid, uint256 nfts) internal view {
        assert(base.balanceOf(account) == liquid);
        assert(mirror.balanceOf(account) == nfts);
        assert(mirror.linkedCount(account) == (base.getSkipNFT(account) ? 0 : liquid / U));
    }

    function _token(uint256 id, address owner, IDualNatureActivationMirror.State state) internal view {
        assert(mirror.ownerOf(id) == owner && mirror.activationState(id) == state);
    }

    function _activate() internal {
        vm.prank(ALICE);
        base.activate(42);
    }
}

contract ActivationTest is PairFixture {
    event Transfer(address indexed from, address indexed to, uint256 amount);
    event Approval(address indexed owner, address indexed approved, uint256 indexed tokenId);
    event Activated(uint256 indexed tokenId, address indexed owner, uint256 amount, bool permanent);
    event Redeemed(uint256 indexed tokenId, address indexed owner, uint256 amount);
    event RedemptionRenounced(uint256 indexed tokenId, address indexed owner);
    event MetadataUpdate(uint256 tokenId);

    function _send42() private {
        vm.prank(ALICE);
        mirror.transferFrom(ALICE, BOB, 42);
    }

    function test_01_discovery() public view {
        assert(base.unit() == U && base.decimals() == 0);
        (bool redeemable, bool permanent) = base.activationModes();
        assert(redeemable && permanent);
        assert(base.redeemableSupply() == 0 && uint8(mirror.activationState(42)) == 0);
        assert(mirror.baseERC20() == address(base));
        assert(mirror.supportsInterface(0x01ffc9a7) && mirror.supportsInterface(0x80ac58cd));
        assert(!mirror.supportsInterface(0xffffffff));
        assert(mirror.supportsInterface(0xd6486fa7) && mirror.supportsInterface(0x4e47559d));
    }

    function test_02_linkedTransferMovesOneUnit() public {
        _send42();
        _token(42, BOB, LINKED);
        _token(43, ALICE, LINKED);
        _wallet(ALICE, U, 1);
        _wallet(BOB, U, 1);
        _supply(2 * U, 0);
    }

    function test_03_fractionalTransferCrossesBoundary() public {
        vm.prank(ALICE);
        assert(base.transfer(BOB, 1));
        _wallet(ALICE, 1999, 1);
        _token(mirror.linkedIdAt(ALICE, 0), ALICE, LINKED);
        _wallet(BOB, 1, 0);
        _supply(2000, 0);
    }

    function test_04_redeemableActivation() public {
        vm.expectEmit(true, true, false, true, address(base));
        emit Transfer(ALICE, address(0), U);
        vm.expectEmit(true, true, false, true, address(base));
        emit Activated(42, ALICE, U, false);
        _activate();
        _token(42, ALICE, REDEEMABLE);
        _token(43, ALICE, LINKED);
        _wallet(ALICE, U, 2);
        _supply(U, 1);
    }

    function test_05_newOwnerRedeemsForFreshId() public {
        _activate();
        _send42();
        _token(42, BOB, REDEEMABLE);
        _wallet(ALICE, U, 1);
        _wallet(BOB, 0, 1);
        _supply(U, 1);
        vm.expectEmit(true, true, false, true, address(base));
        emit Transfer(address(0), BOB, U);
        vm.expectEmit(true, true, false, true, address(base));
        emit Redeemed(42, BOB, U);
        vm.prank(BOB);
        assert(base.redeem(42) == U);
        _wallet(BOB, U, 1);
        uint256 fresh = mirror.linkedIdAt(BOB, 0);
        assert(fresh != 42 && fresh != 43);
        _token(fresh, BOB, LINKED);
        _token(43, ALICE, LINKED);
        vm.expectRevert();
        mirror.ownerOf(42);
        _supply(2 * U, 0);
    }

    function test_06_previousOwnerCannotRedeem() public {
        _activate();
        _send42();
        vm.expectRevert();
        vm.prank(ALICE);
        base.redeem(42);
        _token(42, BOB, REDEEMABLE);
        _wallet(ALICE, U, 1);
        _wallet(BOB, 0, 1);
        _supply(U, 1);
    }

    function test_07_cannotRedeemTwice() public {
        _activate();
        vm.prank(ALICE);
        base.redeem(42);
        vm.expectRevert();
        vm.prank(ALICE);
        base.redeem(42);
        _wallet(ALICE, 2 * U, 2);
        _supply(2 * U, 0);
    }

    function test_08_permanentActivation() public {
        vm.expectEmit(true, true, false, true, address(base));
        emit Transfer(ALICE, address(0), U);
        vm.expectEmit(true, true, false, true, address(base));
        emit Activated(42, ALICE, U, true);
        vm.prank(ALICE);
        base.activatePermanently(42);
        _token(42, ALICE, PERMANENT);
        _wallet(ALICE, U, 2);
        _supply(U, 0);
        _send42();
        vm.expectRevert();
        vm.prank(BOB);
        base.redeem(42);
        _token(42, BOB, PERMANENT);
        _wallet(BOB, 0, 1);
        _supply(U, 0);
    }

    function test_09_renunciationDoesNotBurnAgain() public {
        _activate();
        _supply(U, 1);
        vm.prank(ALICE);
        mirror.approve(BOB, 42);
        vm.expectEmit(true, true, true, true, address(mirror));
        emit Approval(ALICE, address(0), 42);
        vm.expectEmit(true, true, false, true, address(base));
        emit RedemptionRenounced(42, ALICE);
        vm.prank(ALICE);
        base.renounceRedemption(42);
        assert(mirror.getApproved(42) == address(0));
        _token(42, ALICE, PERMANENT);
        _wallet(ALICE, U, 2);
        _supply(U, 0);
    }

    function test_10_noFallbackToPermanent() public {
        _pair(false, true);
        vm.expectRevert();
        vm.prank(ALICE);
        base.activate(42);
        _token(42, ALICE, LINKED);
        _wallet(ALICE, 2 * U, 2);
        _supply(2 * U, 0);
    }

    function test_11_redeemableOnlyRejectsRenunciation() public {
        _pair(true, false);
        _activate();
        vm.expectRevert();
        vm.prank(ALICE);
        base.renounceRedemption(42);
        _token(42, ALICE, REDEEMABLE);
        _supply(U, 1);
        vm.prank(ALICE);
        assert(base.redeem(42) == U);
        _supply(2 * U, 0);
    }

    function test_12_tokenApprovalDoesNotAuthorizeActivation() public {
        vm.prank(ALICE);
        mirror.approve(BOB, 42);
        assert(mirror.getApproved(42) == BOB);
        vm.expectRevert();
        vm.prank(BOB);
        base.activate(42);
        vm.expectEmit(true, true, true, true, address(mirror));
        emit Approval(ALICE, address(0), 42);
        _activate();
        assert(mirror.getApproved(42) == address(0));
        _token(42, ALICE, REDEEMABLE);
    }

    function test_13_skippedRecipientRejectsLinkedTransfer() public {
        vm.prank(BOB);
        base.setSkipNFT(true);
        assert(base.getSkipNFT(BOB));
        vm.expectRevert();
        _send42();
        _token(42, ALICE, LINKED);
        _wallet(ALICE, 2 * U, 2);
        _wallet(BOB, 0, 0);
        _supply(2 * U, 0);
    }

    function test_14_skippingReconcilesBothParties() public {
        vm.prank(ALICE);
        base.setSkipNFT(true);
        assert(base.getSkipNFT(ALICE));
        vm.prank(ALICE);
        base.setSkipNFT(true);
        _wallet(ALICE, 2 * U, 0);
        vm.prank(ALICE);
        assert(base.transfer(BOB, U));
        _wallet(ALICE, U, 0);
        _wallet(BOB, U, 1);
        _token(mirror.linkedIdAt(BOB, 0), BOB, LINKED);
        vm.prank(ALICE);
        base.setSkipNFT(false);
        assert(!base.getSkipNFT(ALICE));
        _wallet(ALICE, U, 1);
        uint256 restored = mirror.linkedIdAt(ALICE, 0);
        vm.prank(ALICE);
        base.setSkipNFT(false);
        assert(mirror.linkedIdAt(ALICE, 0) == restored);
        _supply(2 * U, 0);
    }

    function test_15_skippedRecipientAcceptsBothActivatedStates() public {
        vm.prank(BOB);
        base.setSkipNFT(true);
        _activate();
        _send42();
        _token(42, BOB, REDEEMABLE);
        assert(base.getSkipNFT(BOB));
        _wallet(BOB, 0, 1);
        _supply(U, 1);
        vm.prank(BOB);
        assert(base.redeem(42) == U);
        _wallet(BOB, U, 0);
        _supply(2 * U, 0);

        _pair(true, true);
        vm.prank(BOB);
        base.setSkipNFT(true);
        vm.prank(ALICE);
        base.activatePermanently(42);
        _send42();
        assert(base.getSkipNFT(BOB));
        vm.expectRevert();
        vm.prank(BOB);
        base.redeem(42);
        _token(42, BOB, PERMANENT);
        _wallet(BOB, 0, 1);
        _supply(U, 0);
    }

    function test_16_skippingPreservesRedeemableId() public {
        _activate();
        vm.prank(ALICE);
        base.setSkipNFT(true);
        _wallet(ALICE, U, 1);
        _token(42, ALICE, REDEEMABLE);
        vm.prank(ALICE);
        assert(base.transfer(BOB, 1));
        _token(42, ALICE, REDEEMABLE);
        vm.prank(ALICE);
        base.setSkipNFT(false);
        assert(!base.getSkipNFT(ALICE));
        _wallet(ALICE, 999, 1);
        _wallet(BOB, 1, 0);
        _token(42, ALICE, REDEEMABLE);
        _supply(U, 1);
    }

    function test_17_reserveMintCapacity() public {
        base.setCap(2 * U);
        _activate();
        vm.expectRevert();
        base.mint(BOB, 1);
        vm.expectRevert();
        base.setCap(1999);
        assert(base.cap() == 2000);
        _supply(U, 1);
        vm.prank(ALICE);
        assert(base.redeem(42) == U);
        _wallet(ALICE, 2000, 2);
        _wallet(BOB, 0, 0);
        _supply(2000, 0);
    }

    function test_22_jsonChangesEmitMetadataUpdates() public {
        assert(mirror.supportsInterface(0x49064906));
        bytes32 linked = keccak256(bytes(mirror.tokenURI(42)));
        vm.expectEmit(false, false, false, true, address(mirror));
        emit MetadataUpdate(42);
        _activate();
        bytes32 redeemable = keccak256(bytes(mirror.tokenURI(42)));
        assert(redeemable != linked);
        vm.expectEmit(false, false, false, true, address(mirror));
        emit MetadataUpdate(42);
        vm.prank(ALICE);
        base.renounceRedemption(42);
        bytes32 permanent = keccak256(bytes(mirror.tokenURI(42)));
        assert(permanent != redeemable && permanent != linked);
    }

    function test_23_absentAndRedeemedStateQueriesRevert() public {
        vm.expectRevert();
        mirror.activationState(999);
        _activate();
        vm.prank(ALICE);
        base.redeem(42);
        vm.expectRevert();
        mirror.activationState(42);
    }

    function test_onlyCounterpartCanSynchronize() public {
        vm.expectRevert();
        base.moveLinkedUnit(ALICE, BOB);
        vm.expectRevert();
        mirror.sync(ALICE, 0);
        vm.expectRevert();
        mirror.detach(ALICE, 42, true);
        _activate();
        vm.expectRevert();
        mirror.consume(ALICE, 42, true);
        _token(42, ALICE, REDEEMABLE);
        _supply(U, 1);
    }

    function test_operatorTransferPreservesAllowance() public {
        vm.prank(ALICE);
        base.approve(BOB, U);
        vm.prank(ALICE);
        mirror.setApprovalForAll(BOB, true);
        vm.expectRevert();
        vm.prank(BOB);
        base.activatePermanently(42);
        vm.prank(BOB);
        mirror.safeTransferFromWithState(ALICE, BOB, 42, LINKED, "");
        assert(base.allowance(ALICE, BOB) == U);
        _token(42, BOB, LINKED);
        _token(43, ALICE, LINKED);
        _wallet(ALICE, U, 1);
        _wallet(BOB, U, 1);
    }

    // Vary the liquid remainder on each side of a transfer while a claim is live.
    function testFuzz_claimSurvivesSpending(uint256 seed, bool skip, bool renounce) public {
        uint256 amount = seed % (U + 1);
        base.setCap(2 * U);
        _activate();
        vm.prank(BOB);
        base.setSkipNFT(skip);
        vm.prank(ALICE);
        base.approve(BOB, amount);
        vm.prank(BOB);
        base.transferFrom(ALICE, BOB, amount);
        assert(base.allowance(ALICE, BOB) == 0);
        _token(42, ALICE, REDEEMABLE);
        _supply(U, 1);
        _send42();
        if (renounce) {
            vm.prank(BOB);
            base.renounceRedemption(42);
            _token(42, BOB, PERMANENT);
            // The released capacity can now be used for independent issuance.
            base.mint(BOB, U);
        } else {
            vm.prank(BOB);
            base.redeem(42);
        }
        _supply(2 * U, 0);
        _wallet(ALICE, U - amount, (U - amount) / U);
        _wallet(BOB, U + amount, (skip ? 0 : (U + amount) / U) + (renounce ? 1 : 0));
    }
}

contract SettlementTest is PairFixture, IERC721Receiver {
    Listing listing;
    bool rejectAfterRedemption;

    error ReceiverRejected();
    error DeclinedAfterRedemption();

    function _list(bool blanketApproval) private {
        vm.deal(ALICE, 0);
        vm.deal(BOB, 2 wei);
        listing = new Listing(mirror, ALICE, 42);
        vm.prank(ALICE);
        if (blanketApproval) mirror.setApprovalForAll(address(listing), true);
        else mirror.approve(address(listing), 42);
        vm.prank(ALICE);
        listing.list();
    }

    function _unpaid(address buyer) private view {
        assert(buyer.balance == 2 wei && ALICE.balance == 0 && address(listing).balance == 0);
        assert(listing.open() && mirror.ownerOf(42) == ALICE);
    }

    function test_18_agreedStateSettlesOnce() public {
        _activate();
        _list(true);
        vm.prank(BOB);
        listing.buy{value: 1 wei}(REDEEMABLE);
        _token(42, BOB, REDEEMABLE);
        _wallet(BOB, 0, 1);
        _supply(U, 1);
        assert(!listing.open() && ALICE.balance == 1 wei && BOB.balance == 1 wei);
        vm.expectRevert();
        vm.prank(BOB);
        listing.buy{value: 1 wei}(REDEEMABLE);
        assert(ALICE.balance == 1 wei && BOB.balance == 1 wei);
    }

    function test_19_renouncedListingRejectsFill() public {
        _activate();
        _list(true);
        assert(listing.listed() == REDEEMABLE);
        vm.prank(ALICE);
        base.renounceRedemption(42);
        assert(mirror.isApprovedForAll(ALICE, address(listing)));
        vm.expectRevert();
        vm.prank(BOB);
        listing.buy{value: 1 wei}(REDEEMABLE);
        _unpaid(BOB);
        _token(42, ALICE, PERMANENT);
        _supply(U, 0);
    }

    function test_20_replacementCannotOverrideBuyerTerms() public {
        _list(true);
        assert(listing.listed() == LINKED);
        vm.prank(ALICE);
        base.activatePermanently(42);
        vm.prank(ALICE);
        listing.list();
        assert(listing.listed() == PERMANENT);
        vm.expectRevert(Listing.TermsChanged.selector);
        vm.prank(BOB);
        listing.buy{value: 1 wei}(LINKED);
        _unpaid(BOB);
        _token(42, ALICE, PERMANENT);
    }

    function test_21_receiverRejectionRollsBackBothSides() public {
        _list(false);
        vm.deal(address(this), 2 wei);
        vm.expectRevert(ReceiverRejected.selector);
        listing.buy{value: 1 wei}(LINKED);
        _unpaid(address(this));
        _wallet(ALICE, 2 * U, 2);
        _wallet(address(this), 0, 0);
        _token(42, ALICE, LINKED);
        assert(mirror.getApproved(42) == address(listing));
        _supply(2 * U, 0);
    }

    function test_24_redeemDuringReceipt() public {
        _activate();
        _list(false);
        vm.deal(address(this), 2 wei);
        listing.buy{value: 1 wei}(REDEEMABLE);
        assert(ALICE.balance == 1 wei && address(this).balance == 1 wei && !listing.open());
        _token(44, address(this), LINKED);
        _wallet(address(this), U, 1);
        _supply(2 * U, 0);
        vm.expectRevert();
        mirror.ownerOf(42);
    }

    function test_25_redeemThenDecline() public {
        _activate();
        _list(false);
        vm.deal(address(this), 2 wei);
        rejectAfterRedemption = true;
        vm.expectRevert(DeclinedAfterRedemption.selector);
        listing.buy{value: 1 wei}(REDEEMABLE);
        _unpaid(address(this));
        _token(42, ALICE, REDEEMABLE);
        assert(mirror.getApproved(42) == address(listing));
        _wallet(ALICE, U, 2);
        _wallet(address(this), 0, 0);
        _supply(U, 1);
        vm.expectRevert();
        mirror.ownerOf(44);
    }

    // In these cases the test contract is the buyer's receiving wallet.
    function onERC721Received(address operator, address from, uint256 id, bytes calldata data)
        external
        returns (bytes4)
    {
        assert(msg.sender == address(mirror) && operator == address(listing));
        assert(from == ALICE && id == 42 && keccak256(data) == keccak256(hex"42"));
        assert(ALICE.balance == 1 wei && !listing.open());
        assert(mirror.getApproved(id) == address(0));
        _wallet(ALICE, U, 1);
        _token(id, address(this), listing.listed());
        if (listing.listed() == LINKED) {
            _wallet(address(this), U, 1);
            _supply(2 * U, 0);
            revert ReceiverRejected();
        }
        _wallet(address(this), 0, 1);
        _supply(U, 1);
        assert(base.redeem(id) == U);
        _token(44, address(this), LINKED);
        _supply(2 * U, 0);
        if (rejectAfterRedemption) revert DeclinedAfterRedemption();
        return IERC721Receiver.onERC721Received.selector;
    }
}
