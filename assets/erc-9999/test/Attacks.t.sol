// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {TestBase, Vm} from "./Vm.sol";
import {InvoicePool} from "./InvoicePool.sol";
import {ITradeDocumentEncumbranceRegistry as IRegistry} from "../contracts/ITradeDocumentEncumbranceRegistry.sol";
import {TradeDocumentEncumbranceRegistry as Registry} from "../contracts/TradeDocumentEncumbranceRegistry.sol";

/// What an attacker tries, and what the design does and does not stop.
contract AttacksTest is TestBase {
    Registry internal registry;

    address internal constant LENDER = address(0xA11CE);
    address internal constant SECOND = address(0xB0B);
    address internal constant ATTACKER = address(0xBAD);
    address internal constant BORROWER = address(0xB0550);

    uint64 internal constant NOW = 1_800_000_000;
    uint64 internal constant DUE = NOW + 90 days;

    bytes32 internal constant INVOICE = keccak256("TDE1:INV:NAT:DE111111111:2026:20260417");
    bytes32 internal constant REISSUED = keccak256("TDE1:INV:NAT:DE111111111:2026:20260418");
    bytes32 internal constant BILL = keccak256("TDE1:TRN:ANY:2026:123456789");

    function setUp() public {
        vm.warp(NOW);
        registry = new Registry(keccak256("TDE1:OPEN"), "");
    }

    function keys(bytes32 a) internal pure returns (bytes32[] memory k) {
        k = new bytes32[](1);
        k[0] = a;
    }

    function keys(bytes32 a, bytes32 b) internal pure returns (bytes32[] memory k) {
        k = new bytes32[](2);
        (k[0], k[1]) = (a, b);
    }

    function file(address who, bytes32[] memory k, uint16 share) internal returns (uint256) {
        vm.prank(who);
        return registry.fileEncumbrance(k, share, DUE, 0);
    }

    /// How many records of other accounts, not released, does `who` see under `key`?
    function conflicts(Registry r, address who, bytes32 key) internal view returns (uint256 n) {
        uint256 count = r.encumbranceCount(key);
        for (uint256 i = 0; i < count; ++i) {
            IRegistry.Encumbrance memory e = r.encumbrance(r.encumbranceAt(key, i));
            if (e.claimant != who && e.status != IRegistry.Status.Released) ++n;
        }
    }

    // --- False records ---

    /// Filing first does not block anybody, whatever share is claimed.
    function testFuzz_FalseRecordCannotBlock(uint16 share, uint8 copies) public {
        share = uint16(uint256(share) % 10_001);
        for (uint256 i = 0; i < uint256(copies) % 20 + 1; ++i) file(ATTACKER, keys(INVOICE, BILL), share);
        uint256 id = file(LENDER, keys(INVOICE, BILL), 10_000);
        require(registry.encumbrance(id).status == IRegistry.Status.Active, "the lender's record stands");
    }

    /// Only the claimant can change a record.
    function testFuzz_StrangerCannotTouchRecord(address stranger, uint8 reason) public {
        if (stranger == LENDER) return;
        uint256 id = file(LENDER, keys(INVOICE), 10_000);
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Registry.NotClaimant.selector, id, stranger));
        registry.releaseEncumbrance(id, IRegistry.ReleaseReason(reason % 5));
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Registry.NotClaimant.selector, id, stranger));
        registry.offerEncumbrance(id, stranger);
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Registry.NotClaimant.selector, id, stranger));
        registry.addDocumentKeys(id, keys(BILL));
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Registry.NotClaimant.selector, id, stranger));
        registry.extendEncumbrance(id, DUE + 1);
        if (stranger != address(0)) {
            vm.prank(stranger);
            vm.expectRevert(abi.encodeWithSelector(Registry.NotOffered.selector, id, stranger));
            registry.acceptEncumbrance(id, 1);
        }
        eq(registry.encumbrance(id).claimant, LENDER, "unchanged");
    }

    /// A flood of junk makes the list long. A reader still finds a known lender with one log filter,
    /// because the document key and the claimant are both indexed.
    function testFloodDoesNotHideAKnownLender() public {
        vm.recordLogs();
        for (uint256 i = 0; i < 1000; ++i) file(address(uint160(0x10000 + i)), keys(INVOICE), 1);
        uint256 id = file(LENDER, keys(INVOICE), 10_000);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        uint256 found;
        for (uint256 i = 0; i < logs.length; ++i) {
            bytes32[] memory t = logs[i].topics;
            if (t[2] == INVOICE && t[3] == bytes32(uint256(uint160(LENDER)))) {
                ++found;
                eq(uint256(t[1]), id, "the lender's record");
            }
        }
        eq(found, 1, "exactly one");
    }

    /// Nobody can be made the claimant of a record without accepting it.
    function testRecordCannotBeForcedOnAnAccount() public {
        uint256 id = file(ATTACKER, keys(INVOICE), 10_000);
        vm.prank(ATTACKER);
        registry.offerEncumbrance(id, LENDER);
        eq(registry.encumbrance(id).claimant, ATTACKER, "it is still the attacker's");
    }

    // --- Financing the same document twice ---

    function testSecondFinancingIsVisible() public {
        file(LENDER, keys(INVOICE), 10_000);
        eq(conflicts(registry, SECOND, INVOICE), 1, "seen before paying");
        file(SECOND, keys(INVOICE), 10_000);
        eq(conflicts(registry, LENDER, INVOICE), 1, "and by the first lender after it");
    }

    /// Two lenders each file, then check. In every order of the four steps at least one sees the other.
    function testFuzz_FileThenCheckLeavesNoGap(uint256 seed) public {
        bool[2] memory filed;
        bool[2] memory checkedYet;
        uint256[2] memory seen;
        address[2] memory who = [LENDER, SECOND];
        while (!(checkedYet[0] && checkedYet[1])) {
            uint256 p = seed & 1;
            seed = uint256(keccak256(abi.encode(seed)));
            if (!filed[p]) {
                file(who[p], keys(INVOICE), 10_000);
                filed[p] = true;
            } else if (!checkedYet[p]) {
                seen[p] = conflicts(registry, who[p], INVOICE);
                checkedYet[p] = true;
            }
        }
        require(seen[0] + seen[1] >= 1, "both lenders saw nothing");
    }

    /// Checking before filing leaves a gap: both see an empty registry. This is why the order matters.
    function testCheckThenFileMissesTheRace() public {
        uint256 seenByFirst = conflicts(registry, LENDER, INVOICE);
        uint256 seenBySecond = conflicts(registry, SECOND, INVOICE);
        file(LENDER, keys(INVOICE), 10_000);
        file(SECOND, keys(INVOICE), 10_000);
        eq(seenByFirst + seenBySecond, 0, "nobody was warned");
    }

    /// The same cargo under an invoice with a new number still meets the bill of lading.
    function testReissuedInvoiceIsCaughtByAnotherDocument() public {
        file(LENDER, keys(INVOICE, BILL), 10_000);
        eq(conflicts(registry, SECOND, REISSUED), 0, "the new invoice number alone looks clean");
        eq(conflicts(registry, SECOND, BILL), 1, "the bill of lading does not");
    }

    /// Known limit: a complete set of forged documents shares no key with the real one.
    function testForgedSetIsNotCaught() public {
        file(LENDER, keys(INVOICE, BILL), 10_000);
        bytes32 forgedBill = keccak256("TDE1:TRN:ANY:2026:987654321");
        eq(conflicts(registry, SECOND, REISSUED) + conflicts(registry, SECOND, forgedBill), 0, "nothing to see");
    }

    /// Two registries with the same key scheme give the same topic, so one log query covers both.
    function testSameDocumentIsFoundAcrossRegistries() public {
        Registry otherRegistry = new Registry(keccak256("TDE1:OPEN"), "");
        vm.recordLogs();
        file(LENDER, keys(INVOICE), 10_000);
        vm.prank(SECOND);
        otherRegistry.fileEncumbrance(keys(INVOICE), 10_000, DUE, 0);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        eq(logs[0].topics[2], logs[1].topics[2], "same document key");
        require(logs[0].emitter != logs[1].emitter, "different registries");
        eq(conflicts(registry, SECOND, INVOICE), 1, "one registry alone knows only its own records");
    }

    // --- Shares, terms, release ---

    /// Shares above the whole are shown, not refused.
    function testSharesAboveTheWholeAreVisible() public {
        uint256 a = file(LENDER, keys(INVOICE), 7000);
        uint256 b = file(SECOND, keys(INVOICE), 6000);
        eq(uint256(registry.encumbrance(a).shareBps) + registry.encumbrance(b).shareBps, 13_000, "130 percent");
    }

    /// Waiting for the end date does not clean a document.
    function testRecordPastItsEndDateStillCounts() public {
        file(LENDER, keys(INVOICE), 10_000);
        vm.warp(uint256(DUE) + 365 days);
        eq(conflicts(registry, SECOND, INVOICE), 1, "past the end date is not released");
    }

    /// Known limit: a borrower that files its own record can also release it. Readers must know the claimant.
    function testBorrowerAsClaimantCanRelease() public {
        uint256 id = file(BORROWER, keys(INVOICE), 10_000);
        vm.prank(BORROWER);
        registry.releaseEncumbrance(id, IRegistry.ReleaseReason.Settled);
        eq(conflicts(registry, SECOND, INVOICE), 0, "gone from the open records");
        eq(registry.encumbranceCount(INVOICE), 1, "but not from the history");
    }

    // --- Transfer ---

    function testReleaseVoidsAnOpenOffer() public {
        uint256 id = file(LENDER, keys(INVOICE), 10_000);
        vm.prank(LENDER);
        registry.offerEncumbrance(id, SECOND);
        vm.prank(LENDER);
        registry.releaseEncumbrance(id, IRegistry.ReleaseReason.Settled);
        eq(registry.offeredTo(id), address(0), "offer gone");
        vm.prank(SECOND);
        vm.expectRevert(abi.encodeWithSelector(Registry.NotOffered.selector, id, SECOND));
        registry.acceptEncumbrance(id, 1);
    }

    function testReplacedOrWithdrawnOfferCannotBeAccepted() public {
        uint256 id = file(LENDER, keys(INVOICE), 10_000);
        vm.prank(LENDER);
        registry.offerEncumbrance(id, SECOND);
        vm.prank(LENDER);
        registry.offerEncumbrance(id, ATTACKER);
        vm.prank(SECOND);
        vm.expectRevert(abi.encodeWithSelector(Registry.NotOffered.selector, id, SECOND));
        registry.acceptEncumbrance(id, 1);
        vm.prank(LENDER);
        registry.offerEncumbrance(id, address(0));
        vm.prank(ATTACKER);
        vm.expectRevert(abi.encodeWithSelector(Registry.NotOffered.selector, id, ATTACKER));
        registry.acceptEncumbrance(id, 1);
    }

    function testRecordCannotBeOfferedToItsClaimant() public {
        uint256 id = file(LENDER, keys(INVOICE), 10_000);
        vm.prank(LENDER);
        vm.expectRevert(abi.encodeWithSelector(Registry.AlreadyClaimant.selector, id));
        registry.offerEncumbrance(id, LENDER);
    }

    /// The seller of a claim cannot take the record back or release it after the sale.
    function testFormerClaimantHasNoRights() public {
        uint256 id = file(LENDER, keys(INVOICE), 10_000);
        vm.prank(LENDER);
        registry.offerEncumbrance(id, SECOND);
        vm.prank(SECOND);
        registry.acceptEncumbrance(id, 1);
        vm.prank(LENDER);
        vm.expectRevert(abi.encodeWithSelector(Registry.NotClaimant.selector, id, LENDER));
        registry.releaseEncumbrance(id, IRegistry.ReleaseReason.Settled);
        vm.prank(SECOND);
        vm.expectRevert(abi.encodeWithSelector(Registry.NotOffered.selector, id, SECOND));
        registry.acceptEncumbrance(id, 1);
    }

    /// The seller of a claim cannot slip another document into the record just before it is accepted,
    /// which would make a known lender claim a stranger's document.
    function testKeysAddedBeforeAcceptanceStopIt() public {
        uint256 id = file(ATTACKER, keys(INVOICE), 10_000);
        vm.prank(ATTACKER);
        registry.offerEncumbrance(id, LENDER);
        vm.prank(ATTACKER);
        registry.addDocumentKeys(id, keys(BILL));
        vm.prank(LENDER);
        vm.expectRevert(abi.encodeWithSelector(Registry.KeysChanged.selector, id, 2));
        registry.acceptEncumbrance(id, 1);
        eq(registry.encumbrance(id).claimant, ATTACKER, "the lender claims nothing");
    }

    // --- A lending contract on top ---

    function pool() internal returns (InvoicePool p) {
        vm.deal(address(this), 100 ether);
        p = new InvoicePool{value: 100 ether}(registry);
    }

    /// What somebody who looks now and accepts what is there passes to the pool.
    /// Every record under the keys is to be read again, which suits a short list.
    function review(InvoicePool p, bytes32[] memory k) internal view returns (InvoicePool.Review memory r) {
        r.counts = new uint256[](k.length);
        uint256 n;
        for (uint256 i = 0; i < k.length; ++i) n += (r.counts[i] = registry.encumbranceCount(k[i]));
        r.records = new uint256[](n);
        r.seen = new bytes32[](n);
        n = 0;
        for (uint256 i = 0; i < k.length; ++i) {
            for (uint256 j = 0; j < r.counts[i]; ++j) {
                r.records[n] = registry.encumbranceAt(k[i], j);
                r.seen[n] = p.seen(r.records[n]);
                ++n;
            }
        }
    }

    /// What somebody who found no record under any of `n` keys passes.
    function nothingSeen(uint256 n) internal pure returns (InvoicePool.Review memory r) {
        r.counts = new uint256[](n);
    }

    function fund(InvoicePool p, bytes32[] memory k, InvoicePool.Review memory r) internal {
        p.fund(k, new bytes32[](0), r, payable(BORROWER), 10 ether, DUE);
    }

    function refuses(InvoicePool p, bytes32[] memory k, InvoicePool.Review memory r, bytes32 key) internal {
        uint256 paid = BORROWER.balance;
        vm.expectRevert(abi.encodeWithSelector(InvoicePool.ChangedSinceReview.selector, key));
        fund(p, k, r);
        eq(BORROWER.balance, paid, "nothing paid");
    }

    function testPoolPaysOnceForOneCargo() public {
        InvoicePool first = pool();
        InvoicePool second = pool();
        fund(first, keys(INVOICE, BILL), nothingSeen(2));
        eq(BORROWER.balance, 10 ether, "first pool paid");

        refuses(second, keys(REISSUED, BILL), nothingSeen(2), BILL); // new invoice number, same bill
        refuses(first, keys(INVOICE, BILL), nothingSeen(2), INVOICE); // the same pool twice
        eq(registry.encumbranceCount(REISSUED), 0, "a refused deal leaves no record");
    }

    /// Neither a sale of the claim, nor its end date, nor an unknown claimant makes a record invisible to the pool.
    function testPoolSeesSoldOldAndUnknownRecords() public {
        InvoicePool p = pool();
        vm.prank(LENDER);
        uint256 id = registry.fileEncumbrance(keys(INVOICE, BILL), 10_000, NOW + 1 days, 0);
        vm.prank(LENDER);
        registry.offerEncumbrance(id, SECOND);
        vm.prank(SECOND);
        registry.acceptEncumbrance(id, 2);
        refuses(p, keys(INVOICE, BILL), nothingSeen(2), INVOICE);
        vm.warp(NOW + 2 days);
        require(registry.encumbrance(id).status == IRegistry.Status.PastEndDate, "past its end date");
        refuses(p, keys(INVOICE, BILL), nothingSeen(2), INVOICE);
    }

    /// A record that was reviewed and dismissed is sold to a real lender before the pool pays.
    function testPoolStopsWhenAReviewedRecordIsSold() public {
        InvoicePool p = pool();
        uint256 id = file(ATTACKER, keys(INVOICE), 10_000);
        InvoicePool.Review memory r = review(p, keys(INVOICE));
        vm.prank(ATTACKER);
        registry.offerEncumbrance(id, LENDER);
        vm.prank(LENDER);
        registry.acceptEncumbrance(id, 1);
        vm.expectRevert(abi.encodeWithSelector(InvoicePool.RecordChangedSinceReview.selector, id));
        fund(p, keys(INVOICE), r);
        eq(BORROWER.balance, 0, "nothing paid");
    }

    /// Anyone can file and no record is removed, so a contract cannot read every record under a key:
    /// two thousand of them would take more gas than a transaction has. The pool compares their number
    /// and reads again only the records that the reviewer names, so it pays with the gas of a short list.
    function testManyFalseRecordsDoNotStopThePool() public {
        InvoicePool p = pool();
        for (uint256 i = 0; i < 2000; ++i) file(address(uint160(0x10000 + i)), keys(INVOICE), 1);
        uint256 watched = file(ATTACKER, keys(INVOICE), 10_000);

        InvoicePool.Review memory r = nothingSeen(1);
        r.counts[0] = 2001;
        r.records = new uint256[](1);
        r.records[0] = watched;
        r.seen = new bytes32[](1);
        r.seen[0] = p.seen(watched);
        p.fund{gas: 500_000}(keys(INVOICE), new bytes32[](0), r, payable(BORROWER), 10 ether, DUE);
        eq(BORROWER.balance, 10 ether, "paid");
    }

    /// Known limit: the pool does not see the sale of a record that it was not told to read again.
    function testSaleOfARecordNotReadAgainIsNotSeen() public {
        InvoicePool p = pool();
        uint256 id = file(ATTACKER, keys(INVOICE), 10_000);
        InvoicePool.Review memory r = nothingSeen(1);
        r.counts[0] = 1;
        vm.prank(ATTACKER);
        registry.offerEncumbrance(id, LENDER);
        vm.prank(LENDER);
        registry.acceptEncumbrance(id, 1);
        fund(p, keys(INVOICE), r);
        eq(BORROWER.balance, 10 ether, "paid");
    }

    /// A copy of the invoice dated in January has another key. The pool looks one year back without filing there.
    function testPoolLooksOneYearBack() public {
        InvoicePool p = pool();
        file(LENDER, keys(INVOICE), 10_000);
        bytes32 january = keccak256("TDE1:INV:NAT:DE111111111:2027:20260417");
        vm.expectRevert(abi.encodeWithSelector(InvoicePool.ChangedSinceReview.selector, INVOICE));
        p.fund(keys(january), keys(INVOICE), nothingSeen(2), payable(BORROWER), 10 ether, DUE);
        eq(BORROWER.balance, 0, "nothing paid");
    }

    /// Junk delays the pool until somebody has looked at it.
    function testReviewedJunkDoesNotStopThePool() public {
        InvoicePool p = pool();
        file(ATTACKER, keys(INVOICE, BILL), 10_000);
        refuses(p, keys(INVOICE, BILL), nothingSeen(2), INVOICE);
        fund(p, keys(INVOICE, BILL), review(p, keys(INVOICE, BILL)));
        eq(BORROWER.balance, 10 ether, "paid after review");
    }

    /// Known limit: a new false record before every attempt stops a contract that does all in one transaction.
    function testJunkBeforeEveryAttemptStopsThePool() public {
        InvoicePool p = pool();
        for (uint256 i = 0; i < 5; ++i) {
            InvoicePool.Review memory r = review(p, keys(INVOICE));
            file(ATTACKER, keys(INVOICE), 1);
            refuses(p, keys(INVOICE), r, INVOICE);
        }
    }

    /// Known limit: a key added after payment. Both lenders filed and looked, and neither saw the other.
    function testKeyAddedAfterPaymentWarnsNobodyInTime() public {
        uint256 id = file(LENDER, keys(BILL), 10_000);
        uint256 seenByFirst = conflicts(registry, LENDER, BILL);
        file(SECOND, keys(INVOICE), 10_000);
        uint256 seenBySecond = conflicts(registry, SECOND, INVOICE);
        eq(seenByFirst + seenBySecond, 0, "both pay");
        vm.prank(LENDER);
        registry.addDocumentKeys(id, keys(INVOICE));
        eq(conflicts(registry, LENDER, INVOICE), 1, "found only by looking up the added key");
    }
}

/// Random calls by several accounts. Whatever they do, records are never lost or rewritten.
contract Actors is TestBase {
    Registry public registry = new Registry(keccak256("TDE1:OPEN"), "");
    uint256 public records;
    uint256 public transfers;
    mapping(uint256 => bytes32) public frozen; // hash of the fields that only change with new keys
    mapping(uint256 => address) public claimant;
    mapping(uint256 => bool) public released;

    function account(uint256 seed) internal pure returns (address) {
        return address(uint160(0xACC0 + seed % 4));
    }

    function fingerprint(uint256 id) public view returns (bytes32) {
        IRegistry.Encumbrance memory e = registry.encumbrance(id);
        return keccak256(abi.encode(e.shareBps, e.filedAt, e.evidence, registry.documentKeysOf(id)));
    }

    function file(uint256 who, uint256 key, uint16 share, uint32 term) external {
        bytes32[] memory k = new bytes32[](2);
        k[0] = bytes32(key % 3 + 1);
        k[1] = bytes32(key % 5 + 10);
        vm.prank(account(who));
        uint256 id = registry.fileEncumbrance(k, share % 10_001, uint64(block.timestamp + term), bytes32(key));
        records++;
        eq(id, records, "ids are consecutive here");
        frozen[id] = fingerprint(id);
        claimant[id] = account(who);
    }

    function release(uint256 who, uint256 id, uint8 reason) external {
        if (records == 0) return;
        id = id % records + 1;
        vm.prank(account(who));
        try registry.releaseEncumbrance(id, IRegistry.ReleaseReason(reason % 5)) {
            require(claimant[id] == account(who) && !released[id], "released by a stranger or twice");
            released[id] = true;
        } catch {}
    }

    function transfer(uint256 from, uint256 to, uint256 id) external {
        if (records == 0) return;
        id = id % records + 1;
        vm.prank(account(from));
        try registry.offerEncumbrance(id, account(to)) {
            require(claimant[id] == account(from) && !released[id], "offered by a stranger");
            uint256 keyCount = registry.documentKeysOf(id).length;
            vm.prank(account(to));
            registry.acceptEncumbrance(id, keyCount);
            ++transfers;
            claimant[id] = account(to);
        } catch {}
    }

    function add(uint256 who, uint256 id, uint256 key) external {
        if (records == 0) return;
        id = id % records + 1;
        bytes32[] memory k = new bytes32[](1);
        k[0] = bytes32(key % 5 + 20);
        vm.prank(account(who));
        try registry.addDocumentKeys(id, k) {
            require(claimant[id] == account(who) && !released[id], "added by a stranger");
            frozen[id] = fingerprint(id);
        } catch {}
    }

    function wait_(uint16 time) external {
        vm.warp(block.timestamp + time);
    }
}

contract InvariantTest is TestBase {
    Actors internal actors;

    function setUp() public {
        vm.warp(1_800_000_000);
        actors = new Actors();
    }

    function targetContracts() public view returns (address[] memory t) {
        t = new address[](1);
        t[0] = address(actors);
    }

    function invariant_RecordsAreNeverLostOrRewritten() public view {
        Registry r = actors.registry();
        uint256 total;
        for (uint256 key = 1; key <= 3; ++key) total += r.encumbranceCount(bytes32(key));
        eq(total, actors.records(), "every record is still listed under its first key");
        for (uint256 id = 1; id <= actors.records(); ++id) {
            eq(actors.fingerprint(id), actors.frozen(id), "a frozen field changed");
            IRegistry.Encumbrance memory e = r.encumbrance(id);
            eq(e.claimant, actors.claimant(id), "claimant changed without acceptance");
            require((e.status == IRegistry.Status.Released) == actors.released(id), "status");
            // Every key of the record leads back to it, exactly once.
            bytes32[] memory k = r.documentKeysOf(id);
            for (uint256 j = 0; j < k.length; ++j) {
                uint256 found;
                for (uint256 i = 0; i < r.encumbranceCount(k[j]); ++i) {
                    if (r.encumbranceAt(k[j], i) == id) ++found;
                }
                eq(found, 1, "listed once under every key");
            }
        }
    }
}
