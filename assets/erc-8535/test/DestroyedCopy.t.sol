// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Vm} from "forge-std/Vm.sol";
import {CheckBase} from "./CheckBase.sol";
import {IVerifierRegistry, VerifierEntry} from "../src/IVerifierRegistry.sol";
import {Halo2EzklAdapterV4} from "../src/Halo2EzklAdapterV4.sol";
import {ProofStatus} from "../src/ProofCheck.sol";
import {MockVerifier} from "./mocks/Mocks.sol";

// The attack that entries without addresses rule out. EIP-6780 still removes an account that runs
// SELFDESTRUCT in the transaction that created it, so anyone can create a copy of registered code,
// show it to `register` and destroy it, all in one transaction. If the entry pointed at that copy, its
// id would exist but could never be checked, and registering the entry again would not repair it.

/// Called with DELEGATECALL, destroys the account that called it.
contract Bomb {
    fallback() external {
        selfdestruct(payable(tx.origin));
    }
}

/// A verifier with a SELFDESTRUCT anyone can reach.
contract KillableVerifier is MockVerifier {
    constructor(bytes32 key_, uint256 work_) MockVerifier(key_, work_) {}

    function kill() external {
        selfdestruct(payable(msg.sender));
    }
}

/// A verifier without SELFDESTRUCT, but with a DELEGATECALL to an address from calldata.
contract DelegatingVerifier is MockVerifier {
    constructor(bytes32 key_, uint256 work_) MockVerifier(key_, work_) {}

    function run(address to) external {
        (bool ok,) = to.delegatecall("");
        require(ok);
    }
}

contract KillableAdapter is Halo2EzklAdapterV4 {
    function kill() external {
        selfdestruct(payable(msg.sender));
    }
}

/// Creates a copy with CREATE2, registers it and destroys it in one transaction. An empty `killCall`
/// means that the init code already marked the copy for destruction.
contract Attacker {
    function attack(bytes memory init, address registry, bytes memory registerCall, bytes memory killCall)
        external
        returns (address copy)
    {
        copy = create(init);
        (bool ok,) = registry.call(registerCall);
        require(ok, "register");
        if (killCall.length != 0) {
            (ok,) = copy.call(killCall);
            require(ok, "kill");
        }
    }

    function create(bytes memory init) public returns (address copy) {
        assembly ("memory-safe") {
            copy := create2(0, add(init, 0x20), mload(init), 0)
        }
        require(copy != address(0), "create2");
    }
}

/// Each contract that extends this one destroys the copy in its own way. The attack runs in `setUp`,
/// which Forge commits as a transaction of its own, so the tests see the state after it.
abstract contract DestroyedCopyCase is CheckBase {
    Attacker internal attacker;
    address internal bomb;
    bytes internal init; // creates the attacker's copy
    address internal copy; // the attacker's copy: gone after setUp
    address internal live; // an honest copy of the same code
    bool internal isAdapter; // whether the attacker copies the adapter or the target

    bytes32 internal id;
    VerifierEntry internal e;
    address internal hintAdapter;
    address internal hintTarget;

    /// Sets `live`, `init` and `isAdapter`; returns the call that destroys the copy.
    function _case() internal virtual returns (bytes memory killCall);

    function setUp() public override {
        super.setUp();
        attacker = new Attacker();
        bomb = address(new Bomb());
        bytes memory killCall = _case();
        copy = vm.computeCreate2Address(bytes32(0), keccak256(init), address(attacker));

        (address a, address t) = _pair(live);
        // Another key hash, so that the id is not one CheckBase has registered.
        e = _entry(a, t, 1, OUTPUT_SIZE, soloGas + 10_000, keccak256("attacked"));
        id = registry.computeId(Halo2EzklAdapterV4(a).proofSystem(), e);

        (a, t) = _pair(copy);
        vm.recordLogs();
        attacker.attack(init, address(registry), abi.encodeCall(IVerifierRegistry.register, (e, a, t)), killCall);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 1);
        assertEq(logs[0].topics[1], id);
        hintTarget = address(uint160(uint256(logs[0].topics[3])));
        hintAdapter = address(uint160(uint256(bytes32(logs[0].data))));
    }

    /// The adapter and target of a check that uses `x` as the copied contract.
    function _pair(address x) internal view returns (address, address) {
        return isAdapter ? (x, SOLO) : (address(adapterV4), x);
    }

    function _checkCopy(address x, bytes memory o) internal view returns (ProofStatus) {
        (bytes32[] memory c,, bytes memory p) = _solo();
        (address a, address t) = _pair(x);
        return _check(id, e, a, t, e.minVerifyGas, c, o, p);
    }

    function _outputs() internal pure returns (bytes memory right, bytes memory wrong) {
        (, right,) = _solo();
        wrong = bytes.concat(right);
        _setWord(wrong, 9, _word(wrong, 9) + 1);
    }

    function test_the_event_points_at_a_destroyed_copy() public view {
        assertEq(isAdapter ? hintAdapter : hintTarget, copy, "the hint");
        assertEq(copy.code.length, 0, "is dead");
        assertTrue(registry.exists(id), "the id is registered");
    }

    function test_a_live_copy_still_checks() public view {
        (bytes memory right, bytes memory wrong) = _outputs();
        _assertStatus(_checkCopy(live, right), ProofStatus.Valid);
        _assertStatus(_checkCopy(live, wrong), ProofStatus.Invalid);
    }

    /// Anyone can log a live copy after the attack, and the entry stays as it was.
    function test_a_live_copy_can_be_logged_after_the_attack() public {
        (address a, address t) = _pair(live);
        bytes32 before = registry.entryHash(id);
        vm.recordLogs();
        vm.prank(makeAddr("stranger"));
        assertEq(registry.register(e, a, t), id);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 1);
        assertEq(logs[0].topics[1], id, "same id");
        assertEq(registry.entryHash(id), before, "entry unchanged");
        assertEq(keccak256(abi.encode(registry.entry(id))), before, "entry unchanged");
        assertEq(address(uint160(uint256(logs[0].topics[3]))), t, "live target");
        assertEq(address(uint160(uint256(bytes32(logs[0].data)))), a, "live adapter");
    }

    /// The dead copy itself can no longer be shown.
    function test_the_dead_copy_cannot_be_logged_again() public {
        (address a, address t) = _pair(copy);
        vm.expectRevert(abi.encodeWithSelector(IVerifierRegistry.NoCode.selector, copy));
        registry.register(e, a, t);
    }

    function test_a_copy_deployed_after_the_attack_checks() public {
        bytes memory code = live.code;
        // PUSH3 length DUP1 PUSH1 0x0b PUSH0 CODECOPY PUSH0 RETURN, then the code.
        address later = attacker.create(abi.encodePacked(hex"62", uint24(code.length), hex"80600b5f395ff3", code));
        assertEq(later.codehash, live.codehash);
        (bytes memory right,) = _outputs();
        _assertStatus(_checkCopy(later, right), ProofStatus.Valid);
    }

    /// Following the dead hint decides nothing about the proof.
    function test_the_destroyed_copy_is_unverifiable() public view {
        (bytes memory right, bytes memory wrong) = _outputs();
        _assertStatus(_checkCopy(copy, right), ProofStatus.Unverifiable);
        _assertStatus(_checkCopy(copy, wrong), ProofStatus.Unverifiable);
    }

    /// CREATE2 brings the copy back at the same address, for one transaction at a time if the attacker
    /// wishes. It is then a copy like any other, and gives the attacker nothing others lack.
    function test_a_revived_copy_is_a_copy_like_any_other() public {
        assertEq(attacker.create(init), copy, "same address");
        (bytes memory right, bytes memory wrong) = _outputs();
        _assertStatus(_checkCopy(copy, right), ProofStatus.Valid);
        _assertStatus(_checkCopy(copy, wrong), ProofStatus.Invalid);
        _assertStatus(_checkCopy(live, right), ProofStatus.Valid);
    }
}

// ── The copied code can reach SELFDESTRUCT ──────────────────────────────────────────────────────

contract TargetWithSelfdestructTest is DestroyedCopyCase {
    function _case() internal override returns (bytes memory) {
        live = address(new KillableVerifier(SOLO_KEY, SOLO_WORK));
        init = abi.encodePacked(type(KillableVerifier).creationCode, abi.encode(SOLO_KEY, SOLO_WORK));
        return abi.encodeCall(KillableVerifier.kill, ());
    }
}

contract TargetWithDelegatecallTest is DestroyedCopyCase {
    function _case() internal override returns (bytes memory) {
        live = address(new DelegatingVerifier(SOLO_KEY, SOLO_WORK));
        init = abi.encodePacked(type(DelegatingVerifier).creationCode, abi.encode(SOLO_KEY, SOLO_WORK));
        return abi.encodeCall(DelegatingVerifier.run, (bomb));
    }
}

contract AdapterWithSelfdestructTest is DestroyedCopyCase {
    function _case() internal override returns (bytes memory) {
        isAdapter = true;
        live = address(new KillableAdapter());
        init = type(KillableAdapter).creationCode;
        return abi.encodeCall(KillableAdapter.kill, ());
    }
}

// ── The copied code has no SELFDESTRUCT, DELEGATECALL or CALLCODE ───────────────────────────────
// Its init code makes the DELEGATECALL, and then returns the honest runtime code unchanged.

abstract contract DestroyedByInitCodeCase is DestroyedCopyCase {
    function _destroyingInit(bytes memory runtime) internal view returns (bytes memory) {
        // DELEGATECALL(gas, bomb, 0, 0, 0, 0) POP, then CODECOPY and RETURN of the runtime code.
        return
            abi.encodePacked(hex"5f5f5f5f73", bomb, hex"5af45062", uint24(runtime.length), hex"8060275f395ff3", runtime);
    }

    /// Walks the code, skipping PUSH data. Without compiler metadata the whole of it is code.
    function test_the_copied_code_cannot_destroy_itself() public view {
        bytes memory code = live.code;
        for (uint256 i = 0; i < code.length; i++) {
            uint8 op = uint8(code[i]);
            assertTrue(op != 0xff && op != 0xf4 && op != 0xf2, "SELFDESTRUCT, DELEGATECALL or CALLCODE");
            if (op >= 0x60 && op <= 0x7f) i += op - 0x5f;
        }
    }
}

contract TargetDestroyedByInitCodeTest is DestroyedByInitCodeCase {
    function _case() internal override returns (bytes memory) {
        live = SOLO;
        init = _destroyingInit(SOLO.code);
        return "";
    }
}

contract AdapterDestroyedByInitCodeTest is DestroyedByInitCodeCase {
    function _case() internal override returns (bytes memory) {
        isAdapter = true;
        live = address(adapterV4);
        init = _destroyingInit(address(adapterV4).code);
        return "";
    }
}
