// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {CheckBase} from "./CheckBase.sol";
import {IVerifierRegistry, VerifierEntry} from "../src/IVerifierRegistry.sol";
import {VerifierRegistry} from "../src/VerifierRegistry.sol";
import {Halo2EzklAdapterV4} from "../src/Halo2EzklAdapterV4.sol";
import {
    AcceptAllTarget,
    RejectAllTarget,
    AlwaysTrueAdapter,
    AlwaysFalseAdapter,
    TEST_PROOF_SYSTEM
} from "./mocks/Mocks.sol";

contract VerifierRegistryTest is CheckBase {
    bytes32 internal constant EZKL = keccak256("halo2-kzg-bn254/ezkl");

    function _id(bytes32 system, VerifierEntry memory e) internal pure returns (bytes32) {
        return keccak256(
            abi.encode(
                system,
                e.vkHash,
                e.targetCodeHash,
                e.adapterCodeHash,
                e.lanes,
                e.outputSize,
                e.minVerifyGas,
                e.emptyLane
            )
        );
    }

    function _assertSame(VerifierEntry memory a, VerifierEntry memory b) internal pure {
        assertEq(keccak256(abi.encode(a)), keccak256(abi.encode(b)), "entry");
    }

    // ── Registration ────────────────────────────────────────────────────────────────────────────

    function test_register_stores_the_entry_and_emits_it() public {
        VerifierRegistry fresh = new VerifierRegistry();
        bytes32 expectedId = _id(EZKL, soloEntry);

        vm.expectEmit(true, true, true, true, address(fresh));
        emit IVerifierRegistry.VerifierRegistered(
            expectedId,
            SOLO_VK_HASH,
            SOLO,
            address(adapterV4),
            address(adapterV4).codehash,
            SOLO.codehash,
            EZKL,
            1,
            OUTPUT_SIZE,
            soloGas,
            bytes32(0)
        );
        bytes32 id = fresh.register(soloEntry, address(adapterV4), SOLO);

        assertEq(id, expectedId);
        assertTrue(fresh.exists(id));
        assertEq(fresh.entryHash(id), keccak256(abi.encode(soloEntry)));
        _assertSame(fresh.entry(id), soloEntry);
    }

    function test_id_is_computed_from_content() public view {
        assertEq(soloId, _id(EZKL, soloEntry));
        assertEq(k8Id, _id(EZKL, k8Entry));
        assertEq(registry.computeId(EZKL, soloEntry), soloId);
        assertTrue(soloId != k8Id);
    }

    function test_anyone_can_register() public {
        VerifierRegistry fresh = new VerifierRegistry();
        vm.prank(makeAddr("stranger"));
        bytes32 id = fresh.register(k8Entry, address(adapterV4), K8);
        assertTrue(fresh.exists(id));
    }

    function test_unknown_id_reads_as_empty() public view {
        bytes32 unknown = keccak256("unknown");
        assertFalse(registry.exists(unknown));
        assertEq(registry.entryHash(unknown), bytes32(0));
        VerifierEntry memory e = registry.entry(unknown);
        assertEq(e.adapterCodeHash, bytes32(0));
        assertEq(e.lanes, 0);
    }

    // ── Append-only ─────────────────────────────────────────────────────────────────────────────

    function test_registering_the_same_entry_again_changes_nothing() public {
        bytes32 before = registry.entryHash(soloId);
        assertEq(registry.register(soloEntry, address(adapterV4), SOLO), soloId);
        vm.prank(makeAddr("stranger"));
        assertEq(registry.register(soloEntry, address(adapterV4), SOLO), soloId);
        assertEq(registry.entryHash(soloId), before);
        _assertSame(registry.entry(soloId), soloEntry);
    }

    /// The code is examined on every call, also when the entry exists.
    function test_registering_again_with_other_code_reverts() public {
        vm.expectRevert(
            abi.encodeWithSelector(IVerifierRegistry.CodeHashMismatch.selector, K8, SOLO.codehash, K8.codehash)
        );
        registry.register(soloEntry, address(adapterV4), K8);

        address nobody = makeAddr("no code");
        vm.expectRevert(abi.encodeWithSelector(IVerifierRegistry.NoCode.selector, nobody));
        registry.register(soloEntry, address(adapterV4), nobody);
    }

    /// The same code at other addresses is the same entry: one id, whichever copies are shown.
    function test_same_code_at_other_addresses_is_the_same_entry() public {
        address otherTarget = makeAddr("second copy of the solo verifier");
        vm.etch(otherTarget, SOLO.code);
        Halo2EzklAdapterV4 otherAdapter = new Halo2EzklAdapterV4();
        VerifierEntry memory copy = _entry(address(otherAdapter), otherTarget, 1, OUTPUT_SIZE, soloGas, SOLO_VK_HASH);
        _assertSame(copy, soloEntry);

        VerifierRegistry fresh = new VerifierRegistry();
        assertEq(fresh.register(copy, address(otherAdapter), otherTarget), soloId, "same content, same id");
        assertEq(fresh.entryHash(soloId), registry.entryHash(soloId), "same entry");

        assertEq(registry.register(copy, address(otherAdapter), otherTarget), soloId, "registered again, same id");

        _assertSame(registry.entry(soloId), soloEntry);
        assertEq(registry.entryHash(soloId), keccak256(abi.encode(soloEntry)));
    }

    // ── What the id commits to ──────────────────────────────────────────────────────────────────

    function test_always_true_and_always_false_adapters_have_distinct_ids() public {
        address yes = address(new AlwaysTrueAdapter());
        address no = address(new AlwaysFalseAdapter());
        // Identical in every field except the adapter, and both adapters report the same proof
        // system: the only thing that separates the ids is the adapter's code hash.
        VerifierEntry memory a = _entry(yes, SOLO, 1, OUTPUT_SIZE, soloGas, SOLO_VK_HASH);
        VerifierEntry memory b = _entry(no, SOLO, 1, OUTPUT_SIZE, soloGas, SOLO_VK_HASH);

        bytes32 idA = registry.register(a, yes, SOLO);
        bytes32 idB = registry.register(b, no, SOLO);

        assertTrue(idA != idB, "adapters with different code share an id");
        assertTrue(idA != soloId && idB != soloId);
        assertEq(idA, _id(TEST_PROOF_SYSTEM, a));
        assertEq(idB, _id(TEST_PROOF_SYSTEM, b));
        assertEq(registry.entry(idA).adapterCodeHash, yes.codehash);
        assertEq(registry.entry(idB).adapterCodeHash, no.codehash);
    }

    function test_every_field_changes_the_id() public {
        VerifierEntry memory e = soloEntry;
        bytes32 base = registry.computeId(EZKL, e);

        e.vkHash = keccak256("another key");
        assertTrue(registry.computeId(EZKL, e) != base, "vkHash");
        e = soloEntry;
        e.lanes = 2;
        assertTrue(registry.computeId(EZKL, e) != base, "lanes");
        e = soloEntry;
        e.outputSize = 352;
        assertTrue(registry.computeId(EZKL, e) != base, "outputSize");
        e = soloEntry;
        e.minVerifyGas = soloGas + 1;
        assertTrue(registry.computeId(EZKL, e) != base, "minVerifyGas");
        e = soloEntry;
        e.emptyLane = bytes32(uint256(1));
        assertTrue(registry.computeId(EZKL, e) != base, "emptyLane");
        e = soloEntry;
        e.targetCodeHash = K8.codehash;
        assertTrue(registry.computeId(EZKL, e) != base, "targetCodeHash");
        e = soloEntry;
        e.adapterCodeHash = keccak256("other adapter code");
        assertTrue(registry.computeId(EZKL, e) != base, "adapterCodeHash");
        assertTrue(registry.computeId(TEST_PROOF_SYSTEM, soloEntry) != base, "proofSystem");
    }

    /// An entry that differs only in the gas floor is a different verifier. Nobody can spoil an id for
    /// others by registering it first with a floor that is too low or too high.
    function test_gas_floor_is_part_of_the_id() public {
        VerifierEntry memory tooSmall = soloEntry;
        tooSmall.minVerifyGas = 1;
        bytes32 id = registry.register(tooSmall, address(adapterV4), SOLO);
        assertTrue(id != soloId);
        assertEq(registry.entry(soloId).minVerifyGas, soloGas);
        assertEq(registry.entry(id).minVerifyGas, 1);
    }

    // ── Code must be what the entry declares ────────────────────────────────────────────────────

    function test_wrong_adapter_code_hash_reverts() public {
        VerifierEntry memory e = soloEntry;
        e.vkHash = keccak256("fresh");
        e.adapterCodeHash = keccak256("not the adapter");
        vm.expectRevert(
            abi.encodeWithSelector(
                IVerifierRegistry.CodeHashMismatch.selector,
                address(adapterV4),
                e.adapterCodeHash,
                address(adapterV4).codehash
            )
        );
        registry.register(e, address(adapterV4), SOLO);
    }

    function test_wrong_target_code_hash_reverts() public {
        VerifierEntry memory e = soloEntry;
        e.vkHash = keccak256("fresh");
        e.targetCodeHash = K8.codehash;
        vm.expectRevert(
            abi.encodeWithSelector(IVerifierRegistry.CodeHashMismatch.selector, SOLO, K8.codehash, SOLO.codehash)
        );
        registry.register(e, address(adapterV4), SOLO);
    }

    function test_account_without_code_reverts() public {
        address empty = makeAddr("account without code");
        vm.deal(empty, 1); // make the account exist, so its code hash is the hash of empty code

        VerifierEntry memory e = soloEntry;
        e.vkHash = keccak256("fresh");
        e.targetCodeHash = empty.codehash;
        vm.expectRevert(abi.encodeWithSelector(IVerifierRegistry.NoCode.selector, empty));
        registry.register(e, address(adapterV4), empty);

        e = soloEntry;
        e.vkHash = keccak256("fresh");
        e.adapterCodeHash = empty.codehash;
        vm.expectRevert(abi.encodeWithSelector(IVerifierRegistry.NoCode.selector, empty));
        registry.register(e, empty, SOLO);
    }

    /// An account whose code is an EIP-7702 delegation designator keeps the same code hash while
    /// the code that runs is somebody else's. It must not be accepted as an adapter or a target.
    function test_delegated_account_reverts() public {
        address delegated = makeAddr("delegated account");
        vm.etch(delegated, abi.encodePacked(hex"ef0100", address(new AcceptAllTarget())));

        VerifierEntry memory e = soloEntry;
        e.vkHash = keccak256("fresh");
        e.targetCodeHash = delegated.codehash;
        vm.expectRevert(abi.encodeWithSelector(IVerifierRegistry.DelegatedAccount.selector, delegated));
        registry.register(e, address(adapterV4), delegated);

        e = soloEntry;
        e.vkHash = keccak256("fresh");
        e.adapterCodeHash = delegated.codehash;
        vm.expectRevert(abi.encodeWithSelector(IVerifierRegistry.DelegatedAccount.selector, delegated));
        registry.register(e, delegated, SOLO);
    }

    // ── Malformed entries ───────────────────────────────────────────────────────────────────────

    function test_target_hash_without_target_reverts() public {
        address a = address(new AlwaysTrueAdapter());
        VerifierEntry memory e = _entry(a, address(0), 1, 32, 100_000, bytes32(0));
        e.targetCodeHash = keccak256("something");
        vm.expectRevert(IVerifierRegistry.TargetHashWithoutTarget.selector);
        registry.register(e, a, address(0));

        e.targetCodeHash = bytes32(0);
        bytes32 id = registry.register(e, a, address(0));
        assertTrue(registry.exists(id), "an adapter that needs no target can be registered");
    }

    function test_zero_lanes_reverts() public {
        VerifierEntry memory e = soloEntry;
        e.lanes = 0;
        vm.expectRevert(IVerifierRegistry.ZeroLanes.selector);
        registry.register(e, address(adapterV4), SOLO);
    }

    function test_zero_verify_gas_reverts() public {
        VerifierEntry memory e = soloEntry;
        e.minVerifyGas = 0;
        vm.expectRevert(IVerifierRegistry.ZeroVerifyGas.selector);
        registry.register(e, address(adapterV4), SOLO);
    }
}
