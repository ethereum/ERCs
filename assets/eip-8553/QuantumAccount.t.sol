// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {ERC1155} from "@openzeppelin/contracts/token/ERC1155/ERC1155.sol";
import {UpgradeableBeacon} from "@openzeppelin/contracts/proxy/beacon/UpgradeableBeacon.sol";
import {QuantumAccount} from "./QuantumAccount.sol";
import {QuantumAccountFactory} from "./QuantumAccountFactory.sol";
import {Wots} from "./Wots.sol";

contract QaToken is ERC20 {
    constructor(string memory s) ERC20(s, s) {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

contract QaNft is ERC721 {
    constructor() ERC721("FLY", "FLY") {}

    function mint(address to, uint256 id) external {
        _mint(to, id);
    }
}

contract QaMulti is ERC1155 {
    constructor() ERC1155("") {}

    function mint(address to, uint256 id, uint256 n) external {
        _mint(to, id, n, "");
    }
}

/// a router: pulls `amountIn` of `tin` (approved) and pays `amountOut` of `tout` back
contract QaRouter {
    function swap(IERC20 tin, uint256 amountIn, IERC20 tout, uint256 amountOut) external {
        tin.transferFrom(msg.sender, address(this), amountIn);
        tout.transfer(msg.sender, amountOut);
    }
}

/// tries to run the account again from inside one of its calls
contract QaReenter {
    function poke(QuantumAccount a) external {
        QuantumAccount.Call[] memory none = new QuantumAccount.Call[](0);
        a.execute(none, type(uint64).max, new bytes32[](67), bytes32(uint256(1)));
    }
}

/// uses a lot of gas: `rounds` fresh storage writes
contract QaBurner {
    uint256 public n;
    mapping(uint256 => uint256) public slots;

    function burn(uint256 rounds) external {
        for (uint256 i; i < rounds; ++i) slots[n + i] = i + 1;
        n += rounds;
    }
}

contract QuantumAccountV2 is QuantumAccount {
    function version() external pure returns (uint256) {
        return 2;
    }
}

contract WotsDigits {
    function digits(bytes32 m) external pure returns (uint8[67] memory) {
        return Wots.digits(m);
    }
}

contract QuantumAccountTest is Test {
    QuantumAccountFactory factory;
    UpgradeableBeacon beacon;
    QaToken usdg;
    QaToken flyai;
    QaNft nft;
    QaMulti multi;
    QaRouter router;
    WotsDigits wd;
    address timelock = address(0x71E1);
    address alice = address(0xA11CE);
    address bob = address(0xB0B);
    address mallory = address(0xBAD);
    bytes32 constant SEED = keccak256("alice's quantum phrase");
    bytes32 constant SEED2 = keccak256("alice's NEW quantum phrase");
    QuantumAccount acct;

    // ---- the Solidity twin of the signer (the SDK's vault.js / vault.py, with the account as verifier and account) ----

    function _sk(bytes32 seed, uint64 i, uint256 j) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked(seed, i, uint8(j)));
    }

    function _walk(bytes32 ctx, uint256 j, bytes32 x, uint256 from, uint256 to) internal pure returns (bytes32) {
        for (uint256 s = from; s < to; ++s) x = keccak256(abi.encodePacked(ctx, uint8(j), uint8(s), x));
        return x;
    }

    function _ctx(address a, uint64 i) internal view returns (bytes32) {
        return keccak256(abi.encode(block.chainid, a, a, i));
    }

    function _keyHash(bytes32 seed, address a, uint64 i) internal view returns (bytes32) {
        bytes32 ctx = _ctx(a, i);
        bytes memory ends;
        for (uint256 j; j < 67; ++j) ends = abi.encodePacked(ends, _walk(ctx, j, _sk(seed, i, j), 0, 15));
        return keccak256(ends);
    }

    function _sign(bytes32 seed, address a, uint64 i, bytes32 digest) internal view returns (bytes32[] memory sig) {
        bytes32 ctx = _ctx(a, i);
        uint8[67] memory d = wd.digits(digest);
        sig = new bytes32[](67);
        for (uint256 j; j < 67; ++j) sig[j] = _walk(ctx, j, _sk(seed, i, j), 0, d[j]);
    }

    function setUp() public {
        vm.warp(1_800_000_000);
        wd = new WotsDigits();
        beacon = new UpgradeableBeacon(address(new QuantumAccount()), timelock);
        factory = new QuantumAccountFactory(address(beacon));
        usdg = new QaToken("USDG");
        flyai = new QaToken("FLYAI");
        nft = new QaNft();
        multi = new QaMulti();
        router = new QaRouter();
        flyai.mint(address(router), 1_000_000e18);
    }

    function _create() internal returns (QuantumAccount a) {
        address at = factory.accountOf(alice);
        vm.prank(alice);
        a = QuantumAccount(payable(factory.create(_keyHash(SEED, at, 0))));
    }

    function _calls1(address to, uint256 value, bytes memory data) internal pure returns (QuantumAccount.Call[] memory c) {
        c = new QuantumAccount.Call[](1);
        c[0] = QuantumAccount.Call(to, value, data);
    }

    /// sign and send `calls` as alice with `seed` (key = the account's current index)
    function _exec(bytes32 seed, QuantumAccount.Call[] memory calls, uint64 deadline) internal returns (bool) {
        uint64 i = acct.index();
        bytes32 nk = _keyHash(seed, address(acct), i + 1);
        bytes32[] memory sig = _sign(seed, address(acct), i, acct.executeDigest(calls, deadline, nk));
        vm.prank(alice);
        return acct.execute(calls, deadline, sig, nk);
    }

    function _soon() internal view returns (uint64) {
        return uint64(block.timestamp + 1 hours);
    }

    // ---- the address is known first, and receives first ----

    function test_addressKnownBeforeAndReceivesFirst() public {
        address at = factory.accountOf(alice);
        assertEq(at.code.length, 0);
        vm.deal(address(this), 1 ether);
        (bool ok,) = at.call{value: 0.5 ether}("");
        assertTrue(ok);
        usdg.mint(at, 100e6);
        nft.mint(address(this), 7);
        nft.safeTransferFrom(address(this), at, 7);       // no code there yet: accepted like any address
        acct = _create();
        assertEq(address(acct), at, "created where it said");
        assertEq(at.balance, 0.5 ether);
        assertEq(usdg.balanceOf(at), 100e6);
        assertEq(nft.ownerOf(7), at);
        assertEq(acct.owner(), alice);
        assertEq(acct.key(), _keyHash(SEED, at, 0));
    }

    function test_onlyTheOwnerCreatesItsOwnOnce() public {
        acct = _create();
        vm.prank(alice);
        vm.expectRevert(QuantumAccountFactory.AlreadyCreated.selector);
        factory.create(bytes32(uint256(1)));
        // bob's is a different address; nobody can pick alice's first key for her
        assertTrue(factory.accountOf(bob) != address(acct));
        vm.expectRevert();
        acct.initialize(mallory, bytes32(uint256(2)));
    }

    function test_receivesNftsWhenItExists() public {
        acct = _create();
        nft.mint(address(this), 1);
        nft.safeTransferFrom(address(this), address(acct), 1);
        multi.mint(address(acct), 5, 10);
        assertEq(nft.ownerOf(1), address(acct));
        assertEq(multi.balanceOf(address(acct), 5), 10);
        assertTrue(acct.supportsInterface(0x150b7a02) && acct.supportsInterface(0x4e2312e0) && acct.supportsInterface(0xe8c2c2bc));
    }

    // ---- both keys for every transaction ----

    function test_payEthAndTokens() public {
        acct = _create();
        vm.deal(address(acct), 1 ether);
        usdg.mint(address(acct), 100e6);
        QuantumAccount.Call[] memory c = new QuantumAccount.Call[](2);
        c[0] = QuantumAccount.Call(bob, 0.25 ether, "");
        c[1] = QuantumAccount.Call(address(usdg), 0, abi.encodeCall(IERC20.transfer, (bob, 40e6)));
        assertTrue(_exec(SEED, c, _soon()));
        assertEq(bob.balance, 0.25 ether);
        assertEq(usdg.balanceOf(bob), 40e6);
        assertEq(acct.index(), 1);
        assertEq(acct.key(), _keyHash(SEED, address(acct), 1));
    }

    function test_sendNfts() public {
        acct = _create();
        nft.mint(address(acct), 3);
        multi.mint(address(acct), 9, 4);
        QuantumAccount.Call[] memory c = new QuantumAccount.Call[](2);
        c[0] = QuantumAccount.Call(address(nft), 0, abi.encodeWithSignature("safeTransferFrom(address,address,uint256)", address(acct), bob, 3));
        c[1] = QuantumAccount.Call(address(multi), 0, abi.encodeCall(ERC1155.safeTransferFrom, (address(acct), bob, 9, 3, "")));
        assertTrue(_exec(SEED, c, _soon()));
        assertEq(nft.ownerOf(3), bob);
        assertEq(multi.balanceOf(bob, 9), 3);
        assertEq(multi.balanceOf(address(acct), 9), 1);
    }

    function test_swapInOneSignature() public {
        acct = _create();
        usdg.mint(address(acct), 100e6);
        QuantumAccount.Call[] memory c = new QuantumAccount.Call[](2);
        c[0] = QuantumAccount.Call(address(usdg), 0, abi.encodeCall(IERC20.approve, (address(router), 50e6)));
        c[1] = QuantumAccount.Call(address(router), 0, abi.encodeCall(QaRouter.swap, (usdg, 50e6, flyai, 1000e18)));
        assertTrue(_exec(SEED, c, _soon()));
        assertEq(usdg.balanceOf(address(acct)), 50e6);
        assertEq(flyai.balanceOf(address(acct)), 1000e18);
    }

    function test_ecdsaAloneCannotAct() public {
        acct = _create();
        vm.deal(address(acct), 1 ether);
        QuantumAccount.Call[] memory c = _calls1(mallory, 1 ether, "");
        uint64 dl = _soon();
        // the owner's wallet with a signature from the wrong phrase
        bytes32 nk = _keyHash(SEED2, address(acct), 1);
        bytes32[] memory bad = _sign(SEED2, address(acct), 0, acct.executeDigest(c, dl, nk));
        vm.prank(alice);
        vm.expectRevert(QuantumAccount.BadSignature.selector);
        acct.execute(c, dl, bad, nk);
        // a genuine signature from anyone but the owner's wallet
        nk = _keyHash(SEED, address(acct), 1);
        bytes32[] memory good = _sign(SEED, address(acct), 0, acct.executeDigest(c, dl, nk));
        vm.prank(mallory);
        vm.expectRevert(QuantumAccount.NotOwner.selector);
        acct.execute(c, dl, good, nk);
        assertEq(address(acct).balance, 1 ether);
    }

    function test_signatureBindsTheCalls() public {
        acct = _create();
        vm.deal(address(acct), 1 ether);
        uint64 dl = _soon();
        bytes32 nk = _keyHash(SEED, address(acct), 1);
        bytes32[] memory sig = _sign(SEED, address(acct), 0, acct.executeDigest(_calls1(bob, 0.1 ether, ""), dl, nk));
        vm.startPrank(alice);
        vm.expectRevert(QuantumAccount.BadSignature.selector);
        acct.execute(_calls1(mallory, 0.1 ether, ""), dl, sig, nk);       // another recipient
        vm.expectRevert(QuantumAccount.BadSignature.selector);
        acct.execute(_calls1(bob, 0.9 ether, ""), dl, sig, nk);           // another amount
        vm.expectRevert(QuantumAccount.BadSignature.selector);
        acct.execute(_calls1(bob, 0.1 ether, ""), dl + 1, sig, nk);       // another deadline
        vm.expectRevert(QuantumAccount.BadSignature.selector);
        acct.execute(_calls1(bob, 0.1 ether, ""), dl, sig, bytes32(uint256(5)));   // another next key
        assertTrue(acct.execute(_calls1(bob, 0.1 ether, ""), dl, sig, nk));
        vm.stopPrank();
    }

    function testFuzz_otherCallsNeverPass(address to, uint256 value, bytes calldata data) public {
        acct = _create();
        vm.assume(to != bob || value != 1 || data.length != 0);
        uint64 dl = _soon();
        bytes32 nk = _keyHash(SEED, address(acct), 1);
        bytes32[] memory sig = _sign(SEED, address(acct), 0, acct.executeDigest(_calls1(bob, 1, ""), dl, nk));
        vm.prank(alice);
        vm.expectRevert(QuantumAccount.BadSignature.selector);
        acct.execute(_calls1(to, value, data), dl, sig, nk);
    }

    function test_usedKeyCannotSignAgain() public {
        acct = _create();
        vm.deal(address(acct), 1 ether);
        QuantumAccount.Call[] memory c = _calls1(bob, 0.1 ether, "");
        uint64 dl = _soon();
        bytes32 nk = _keyHash(SEED, address(acct), 1);
        bytes32[] memory sig = _sign(SEED, address(acct), 0, acct.executeDigest(c, dl, nk));
        vm.startPrank(alice);
        acct.execute(c, dl, sig, nk);
        vm.expectRevert(QuantumAccount.ZeroKey.selector);                  // replay: its next key is now the current one
        acct.execute(c, dl, sig, nk);
        bytes32 nk2 = _keyHash(SEED, address(acct), 2);
        vm.expectRevert(QuantumAccount.BadSignature.selector);             // the old signature with a fresh next key
        acct.execute(c, dl, sig, nk2);
        vm.stopPrank();
        assertEq(bob.balance, 0.1 ether);
    }

    // ---- a valid signature always burns its key ----

    function test_failedCallsUseTheKeyAndUndoTheBatch() public {
        acct = _create();
        usdg.mint(address(acct), 10e6);
        QuantumAccount.Call[] memory c = new QuantumAccount.Call[](2);
        c[0] = QuantumAccount.Call(address(usdg), 0, abi.encodeCall(IERC20.approve, (address(router), 10e6)));
        c[1] = QuantumAccount.Call(address(usdg), 0, abi.encodeCall(IERC20.transfer, (bob, 999e6)));   // fails
        vm.recordLogs();
        assertFalse(_exec(SEED, c, _soon()));
        assertEq(acct.index(), 1, "the key is used");
        assertEq(usdg.allowance(address(acct), address(router)), 0, "the approve was undone");
        assertEq(usdg.balanceOf(address(acct)), 10e6);
        // the next key works
        assertTrue(_exec(SEED, _calls1(address(usdg), 0, abi.encodeCall(IERC20.transfer, (bob, 1e6))), _soon()));
        assertEq(usdg.balanceOf(bob), 1e6);
    }

    function test_lateSignatureUsesTheKeyButRunsNothing() public {
        acct = _create();
        vm.deal(address(acct), 1 ether);
        uint64 dl = _soon();
        QuantumAccount.Call[] memory c = _calls1(bob, 0.1 ether, "");
        bytes32 nk = _keyHash(SEED, address(acct), 1);
        bytes32[] memory sig = _sign(SEED, address(acct), 0, acct.executeDigest(c, dl, nk));
        vm.warp(dl + 1);
        vm.prank(alice);
        assertFalse(acct.execute(c, dl, sig, nk));
        assertEq(acct.index(), 1);
        assertEq(bob.balance, 0);
    }

    function test_noReentryAndNoOutsideRunCalls() public {
        acct = _create();
        QaReenter r = new QaReenter();
        assertFalse(_exec(SEED, _calls1(address(r), 0, abi.encodeCall(QaReenter.poke, (acct))), _soon()));
        assertEq(acct.index(), 1);
        vm.expectRevert(QuantumAccount.NotSelf.selector);
        acct.runCalls(_calls1(bob, 0, ""));
        vm.prank(alice);
        vm.expectRevert(QuantumAccount.NotSelf.selector);
        acct.setOwner(mallory);
    }

    function test_newOwnerNeedsBothKeys() public {
        acct = _create();
        assertTrue(_exec(SEED, _calls1(address(acct), 0, abi.encodeCall(QuantumAccount.setOwner, (bob))), _soon()));
        assertEq(acct.owner(), bob);
    }

    function test_offchainSignaturesRefused() public {
        acct = _create();
        assertEq(acct.isValidSignature(bytes32(0), ""), bytes4(0xffffffff));
    }

    // ---- recovery ----

    function test_recoveryAfter30Days() public {
        acct = _create();
        vm.deal(address(acct), 1 ether);
        bytes32 newKey = _keyHash(SEED2, address(acct), 1);   // a new phrase, at the NEXT index
        vm.prank(mallory);
        vm.expectRevert(QuantumAccount.NotOwner.selector);
        acct.startRecovery(newKey);
        vm.prank(alice);
        acct.startRecovery(newKey);
        vm.prank(alice);
        vm.expectRevert();
        acct.finishRecovery();
        vm.warp(block.timestamp + 30 days);
        vm.prank(alice);
        acct.finishRecovery();
        assertEq(acct.key(), newKey);
        assertEq(acct.index(), 1, "recovery moves to the next index: no index serves two keys");
        assertTrue(_exec(SEED2, _calls1(bob, 0.1 ether, ""), _soon()));
        assertEq(bob.balance, 0.1 ether);
    }

    function test_oneTimeKeyCancelsRecoveryViaAnyone() public {
        acct = _create();
        vm.prank(alice);
        acct.startRecovery(_keyHash(SEED2, address(acct), 0));
        uint64 dl = _soon();
        bytes32 nk = _keyHash(SEED, address(acct), 1);
        bytes32[] memory sig = _sign(SEED, address(acct), 0, acct.cancelDigest(dl, nk));
        vm.prank(bob);                                     // a relayer
        acct.cancelRecovery(dl, sig, nk);
        assertEq(acct.recoveryAt(), 0);
        assertEq(acct.index(), 1);
    }

    function test_executeAlsoCancelsRecovery() public {
        acct = _create();
        vm.prank(alice);
        acct.startRecovery(_keyHash(SEED2, address(acct), 0));
        _exec(SEED, new QuantumAccount.Call[](0), _soon());
        assertEq(acct.recoveryAt(), 0);
    }

    // ---- a waiting execute is used up with its own signature, never a second one (v2, 2026-12-10) ----

    function test_skipExecuteCancelsRecoveryWithTheWaitingSignature() public {
        acct = _create();
        vm.deal(address(acct), 1 ether);
        QuantumAccount.Call[] memory calls = _calls1(bob, 0.1 ether, "");
        uint64 dl = _soon();
        bytes32 nk = _keyHash(SEED, address(acct), 1);
        bytes32[] memory sig = _sign(SEED, address(acct), 0, acct.executeDigest(calls, dl, nk));
        bytes32 rk = _keyHash(SEED2, address(acct), 0);
        vm.prank(alice);                                   // the attacker with alice's ECDSA key
        acct.startRecovery(rk);
        vm.prank(bob);                                     // anyone, during a recovery
        acct.skipExecute(calls, dl, sig, nk);
        assertEq(acct.recoveryAt(), 0, "recovery cancelled");
        assertEq(acct.index(), 1, "key used");
        assertEq(acct.key(), nk, "the committed next key");
        assertEq(bob.balance, 0, "calls not run");
        assertEq(acct.quantumVersion(), 2);
    }

    function test_skipExecuteOnlyByOwnerOutsideARecoveryAndOnlyTheSignedCall() public {
        acct = _create();
        QuantumAccount.Call[] memory calls = _calls1(bob, 0.1 ether, "");
        uint64 dl = _soon();
        bytes32 nk = _keyHash(SEED, address(acct), 1);
        bytes32[] memory sig = _sign(SEED, address(acct), 0, acct.executeDigest(calls, dl, nk));
        vm.prank(bob);
        vm.expectRevert(QuantumAccount.NotOwner.selector);
        acct.skipExecute(calls, dl, sig, nk);
        QuantumAccount.Call[] memory other = _calls1(bob, 0.2 ether, "");
        vm.prank(alice);
        vm.expectRevert(QuantumAccount.BadSignature.selector);
        acct.skipExecute(other, dl, sig, nk);
        vm.prank(alice);
        acct.skipExecute(calls, dl, sig, nk);
        assertEq(acct.index(), 1);
    }

    // ---- facts and upgrades ----

    function test_erc8549Facts() public {
        acct = _create();
        assertEq(acct.pqScheme(), "WOTS-T-keccak256-w16-n32");
        assertEq(acct.pqKeyCommitment(), acct.key());
        assertEq(acct.pqKeyIndex(), 0);
        assertEq(acct.classicalCosigners()[0], alice);
        assertEq(acct.upgradeAuthorities()[0], timelock);
    }

    function test_onlyTheBeaconOwnerUpgradesEveryAccount() public {
        acct = _create();
        QuantumAccountV2 v2 = new QuantumAccountV2();
        vm.prank(alice);
        vm.expectRevert();
        beacon.upgradeTo(address(v2));
        vm.prank(timelock);
        beacon.upgradeTo(address(v2));
        assertEq(QuantumAccountV2(payable(address(acct))).version(), 2);
        assertEq(acct.owner(), alice, "state kept");
    }

    /// a gas-hungry call: with too little gas the whole transaction reverts (the key stays), with enough it runs
    function test_tooLittleGasRevertsInsteadOfFailingSilently() public {
        acct = _create();
        QaBurner burner = new QaBurner();
        QuantumAccount.Call[] memory c = _calls1(address(burner), 0, abi.encodeCall(QaBurner.burn, (200)));
        uint64 dl = _soon();
        bytes32 nk = _keyHash(SEED, address(acct), 1);
        bytes32[] memory sig = _sign(SEED, address(acct), 0, acct.executeDigest(c, dl, nk));
        vm.prank(alice);
        vm.expectRevert(QuantumAccount.OutOfGas.selector);
        acct.execute{gas: 400_000}(c, dl, sig, nk);
        assertEq(acct.index(), 0, "the key wasn't used");
        vm.prank(alice);
        assertTrue(acct.execute{gas: 10_000_000}(c, dl, sig, nk));
        assertEq(burner.n(), 200);
    }

    /// the SDK's encoder (JS and Python, account-vectors.json) against Solidity's own abi.encode
    function test_sdkVectorsMatchSolidity() public {
        string memory json = vm.readFile(string.concat(vm.projectRoot(), "/assets/eip-8553/account-vectors.json"));
        QuantumAccount.Call[] memory c = new QuantumAccount.Call[](5);
        for (uint256 n; n < 5; ++n) {
            string memory at = string.concat(".calls[", vm.toString(n), "]");
            c[n] = QuantumAccount.Call(vm.parseJsonAddress(json, string.concat(at, ".to")),
                vm.parseUint(vm.parseJsonString(json, string.concat(at, ".value"))), vm.parseJsonBytes(json, string.concat(at, ".data")));
        }
        address account = vm.parseJsonAddress(json, ".account");
        bytes32 key0 = vm.parseJsonBytes32(json, ".key0");
        bytes32 key1 = vm.parseJsonBytes32(json, ".key1");
        uint64 deadline = uint64(vm.parseUint(vm.parseJsonString(json, ".deadline")));
        assertEq(keccak256(abi.encode(c)), vm.parseJsonBytes32(json, ".callsHash"), "calls hash");
        vm.chainId(4663);
        assertEq(keccak256(abi.encode(block.chainid, account, account, uint64(0))), vm.parseJsonBytes32(json, ".ctx0"), "key context");
        assertEq(keccak256(abi.encode(keccak256("QuantumAccount.execute"), block.chainid, account, account, uint64(0), key0,
            keccak256(abi.encode(c)), deadline, key1)), vm.parseJsonBytes32(json, ".digest"), "execute digest");
        bytes32[] memory sig = vm.parseJsonBytes32Array(json, ".sig");
        assertEq(abi.encodeCall(QuantumAccount.execute, (c, deadline, sig, key1)), vm.parseJsonBytes(json, ".executeData"), "execute calldata");
        assertEq(abi.encodeCall(QuantumAccount.cancelRecovery, (deadline, sig, key1)), vm.parseJsonBytes(json, ".cancelData"), "cancel calldata");
    }

    function test_gasOfAnExecute() public {
        acct = _create();
        usdg.mint(address(acct), 100e6);
        QuantumAccount.Call[] memory c = _calls1(address(usdg), 0, abi.encodeCall(IERC20.transfer, (bob, 1e6)));
        uint64 dl = _soon();
        bytes32 nk = _keyHash(SEED, address(acct), 1);
        bytes32[] memory sig = _sign(SEED, address(acct), 0, acct.executeDigest(c, dl, nk));
        vm.prank(alice);
        uint256 g = gasleft();
        acct.execute(c, dl, sig, nk);
        emit log_named_uint("gas of an execute with one token transfer", g - gasleft());
    }
}
