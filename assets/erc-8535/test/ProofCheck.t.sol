// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {CheckBase} from "./CheckBase.sol";
import {VerifierEntry} from "../src/IVerifierRegistry.sol";
import {Halo2EzklAdapterV4} from "../src/Halo2EzklAdapterV4.sol";
import {ProofCheck, ProofStatus} from "../src/ProofCheck.sol";
import {
    AcceptAllTarget,
    RevertingTarget,
    RevertsWithTrueTarget,
    GasBurnerTarget,
    ReturnsTwoTarget,
    ReturnsTwoWordsTarget,
    ReturnsNothingTarget,
    StatefulTarget,
    AlwaysTrueAdapter,
    VkHashEchoAdapter,
    AlwaysFalseAdapter,
    RevertingAdapter,
    RevertsWithTrueAdapter,
    GasBurnerAdapter,
    ReturnsTwoAdapter,
    ReturnsTwoWordsAdapter,
    ReturnsNothingAdapter,
    GasGaugeAdapter,
    ProofCheckHarness
} from "./mocks/Mocks.sol";

contract ProofCheckTest is CheckBase {
    /// Register the code at `a` and `t`, and run the solo statement against it at the floor.
    function _registerAndCheck(address a, address t, uint32 minVerifyGas, bytes32 vkHash)
        internal
        returns (ProofStatus status)
    {
        VerifierEntry memory e = _entry(a, t, 1, OUTPUT_SIZE, minVerifyGas, vkHash);
        bytes32 id = registry.register(e, a, t);
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        return _check(id, e, a, t, minVerifyGas, c, o, p);
    }

    // ── Proofs against the mock verifiers ───────────────────────────────────────────────────────

    function test_valid_solo_proof_is_valid() public view {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        _assertStatus(
            harness.checkWithEntry(soloId, soloEntry, address(adapterV4), SOLO, soloGas, c, o, p), ProofStatus.Valid
        );
        _assertStatus(harness.checkById(soloId, address(adapterV4), SOLO, soloGas, c, o, p), ProofStatus.Valid);
    }

    function test_valid_k8_proof_is_valid() public view {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _k8();
        _assertStatus(harness.checkWithEntry(k8Id, k8Entry, address(adapterV4), K8, k8Gas, c, o, p), ProofStatus.Valid);
        _assertStatus(harness.checkById(k8Id, address(adapterV4), K8, k8Gas, c, o, p), ProofStatus.Valid);
    }

    function test_wrong_output_is_invalid_and_does_not_revert() public view {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        _setWord(o, 0, _word(o, 0) + 1);
        _assertStatus(
            harness.checkWithEntry(soloId, soloEntry, address(adapterV4), SOLO, soloGas, c, o, p), ProofStatus.Invalid
        );
        _assertStatus(harness.checkById(soloId, address(adapterV4), SOLO, soloGas, c, o, p), ProofStatus.Invalid);
    }

    function test_tampered_proof_is_invalid_and_does_not_revert() public view {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _k8();
        p[7] = bytes1(uint8(p[7]) ^ 0x80);
        _assertStatus(
            harness.checkWithEntry(k8Id, k8Entry, address(adapterV4), K8, k8Gas, c, o, p), ProofStatus.Invalid
        );
        _assertStatus(harness.checkById(k8Id, address(adapterV4), K8, k8Gas, c, o, p), ProofStatus.Invalid);
    }

    function test_proof_checked_against_the_other_circuit_is_invalid() public view {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        (,, bytes memory k8Proof) = _k8();
        _assertStatus(
            harness.checkWithEntry(soloId, soloEntry, address(adapterV4), SOLO, soloGas, c, o, k8Proof),
            ProofStatus.Invalid
        );
        (c, o,) = _k8();
        _assertStatus(
            harness.checkWithEntry(k8Id, k8Entry, address(adapterV4), K8, k8Gas, c, o, p), ProofStatus.Invalid
        );
    }

    /// The zero value is Unverifiable: a status nobody set means "nothing was decided", never
    /// acceptance and never a rejection. Valid is 1, the adapter's success word.
    function test_zero_value_of_the_status_is_unverifiable() public pure {
        ProofStatus unset;
        assertEq(uint8(unset), uint8(ProofStatus.Unverifiable));
        assertEq(uint8(ProofStatus.Unverifiable), 0);
        assertEq(uint8(ProofStatus.Valid), 1);
        assertEq(uint8(ProofStatus.Invalid), 2);
    }

    // ── Unverifiable ────────────────────────────────────────────────────────────────────────────

    function test_unknown_id_is_unverifiable() public view {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        bytes32 unknown = keccak256("unknown");
        _assertStatus(
            harness.checkWithEntry(unknown, soloEntry, address(adapterV4), SOLO, soloGas, c, o, p),
            ProofStatus.Unverifiable
        );
        _assertStatus(harness.checkById(unknown, address(adapterV4), SOLO, soloGas, c, o, p), ProofStatus.Unverifiable);
    }

    /// The caller supplies the entry on the cheap path. Anything other than the registered entry
    /// must be refused, in particular the registered id paired with an adapter that says yes.
    function test_supplied_entry_that_is_not_the_registered_one_is_unverifiable() public {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        _setWord(o, 0, _word(o, 0) + 1); // a statement the verifier rejects

        VerifierEntry memory forged = soloEntry;
        address yes = address(new AlwaysTrueAdapter());
        forged.adapterCodeHash = yes.codehash;
        _assertStatus(harness.checkWithEntry(soloId, forged, yes, SOLO, soloGas, c, o, p), ProofStatus.Unverifiable);

        forged = soloEntry;
        address acceptAll = address(new AcceptAllTarget());
        forged.targetCodeHash = acceptAll.codehash;
        _assertStatus(
            harness.checkWithEntry(soloId, forged, address(adapterV4), acceptAll, soloGas, c, o, p),
            ProofStatus.Unverifiable
        );

        forged = soloEntry;
        forged.minVerifyGas = 1;
        _assertStatus(
            harness.checkWithEntry(soloId, forged, address(adapterV4), SOLO, 1, c, o, p), ProofStatus.Unverifiable
        );

        // A registered entry presented under another registered id.
        (c, o, p) = _solo();
        _assertStatus(
            harness.checkWithEntry(k8Id, soloEntry, address(adapterV4), SOLO, soloGas, c, o, p),
            ProofStatus.Unverifiable
        );
    }

    function test_target_whose_code_changed_is_unverifiable() public {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        _setWord(o, 0, _word(o, 0) + 1); // a statement the verifier rejects
        vm.etch(SOLO, address(new AcceptAllTarget()).code);
        _assertStatus(
            harness.checkWithEntry(soloId, soloEntry, address(adapterV4), SOLO, soloGas, c, o, p),
            ProofStatus.Unverifiable
        );
        _assertStatus(harness.checkById(soloId, address(adapterV4), SOLO, soloGas, c, o, p), ProofStatus.Unverifiable);
    }

    function test_adapter_whose_code_changed_is_unverifiable() public {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        _setWord(o, 0, _word(o, 0) + 1);
        vm.etch(address(adapterV4), address(new AlwaysTrueAdapter()).code);
        _assertStatus(
            harness.checkWithEntry(soloId, soloEntry, address(adapterV4), SOLO, soloGas, c, o, p),
            ProofStatus.Unverifiable
        );
        _assertStatus(harness.checkById(soloId, address(adapterV4), SOLO, soloGas, c, o, p), ProofStatus.Unverifiable);
    }

    function test_target_whose_code_was_removed_is_unverifiable() public {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        vm.etch(SOLO, "");
        _assertStatus(
            harness.checkWithEntry(soloId, soloEntry, address(adapterV4), SOLO, soloGas, c, o, p),
            ProofStatus.Unverifiable
        );
        _assertStatus(harness.checkById(soloId, address(adapterV4), SOLO, soloGas, c, o, p), ProofStatus.Unverifiable);
    }

    // ── The copies come from the caller ─────────────────────────────────────────────────────────

    /// Any live copy of the registered code serves.
    function test_any_copy_of_the_registered_code_gives_the_same_answer() public {
        address otherTarget = makeAddr("second copy of the solo verifier");
        vm.etch(otherTarget, SOLO.code);
        address otherAdapter = address(new Halo2EzklAdapterV4());
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        _assertStatus(_check(soloId, soloEntry, otherAdapter, otherTarget, soloGas, c, o, p), ProofStatus.Valid);
        _setWord(o, 0, _word(o, 0) + 1);
        _assertStatus(_check(soloId, soloEntry, otherAdapter, otherTarget, soloGas, c, o, p), ProofStatus.Invalid);
    }

    /// Anything but a live copy of the registered code says nothing about the proof: never Valid, never
    /// Invalid, and decided before the gas rules.
    function test_addresses_without_the_registered_code_are_unverifiable() public {
        address a = address(adapterV4);
        address none = makeAddr("no account");
        address empty = makeAddr("account without code");
        vm.deal(empty, 1);
        address delegated = makeAddr("delegated to the solo verifier");
        vm.etch(delegated, abi.encodePacked(hex"ef0100", SOLO));
        address delegatedAdapter = makeAddr("delegated to the adapter");
        vm.etch(delegatedAdapter, abi.encodePacked(hex"ef0100", a));
        address yes = address(new AlwaysTrueAdapter());
        address acceptAll = address(new AcceptAllTarget());

        address[2][11] memory pairs = [
            [a, K8],
            [a, acceptAll],
            [a, none],
            [a, empty],
            [a, address(0)],
            [a, delegated],
            [yes, SOLO],
            [none, SOLO],
            [empty, SOLO],
            [address(0), SOLO],
            [delegatedAdapter, SOLO]
        ];
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        for (uint256 i = 0; i < pairs.length; i++) {
            _assertStatus(
                _check(soloId, soloEntry, pairs[i][0], pairs[i][1], soloGas, c, o, p), ProofStatus.Unverifiable
            );
            _assertStatus(_check(soloId, soloEntry, pairs[i][0], pairs[i][1], 0, c, o, p), ProofStatus.Unverifiable);
        }
    }

    /// An entry without a target takes address(0) and nothing else. An account that does not exist has
    /// code hash 0 too, so comparing hashes would let a caller pass any such address to the adapter.
    function test_an_entry_without_a_target_takes_address_zero_only() public {
        address a = address(new AlwaysTrueAdapter());
        VerifierEntry memory e = _entry(a, address(0), 1, OUTPUT_SIZE, 100_000, bytes32(0));
        bytes32 id = registry.register(e, a, address(0));
        address none = makeAddr("no account");
        assertEq(none.codehash, bytes32(0));
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        _assertStatus(_check(id, e, a, address(0), 100_000, c, o, p), ProofStatus.Valid);
        _assertStatus(_check(id, e, a, none, 100_000, c, o, p), ProofStatus.Unverifiable);
        _assertStatus(_check(id, e, a, SOLO, 100_000, c, o, p), ProofStatus.Unverifiable);
    }

    /// The check hands the adapter the entry's `vkHash`, so an adapter whose verifier serves many keys
    /// can pass it on as the key, and the identifier binds that key.
    function test_the_adapter_receives_the_entry_vk_hash() public {
        address a = address(new VkHashEchoAdapter());
        bytes32 key = keccak256("a program key");
        VerifierEntry memory e = _entry(a, address(0), 1, OUTPUT_SIZE, 100_000, key);
        bytes32 id = registry.register(e, a, address(0));
        VerifierEntry memory other = _entry(a, address(0), 1, OUTPUT_SIZE, 100_000, keccak256("another program key"));
        bytes32 otherId = registry.register(other, a, address(0));
        assertTrue(id != otherId);
        (bytes32[] memory c, bytes memory o,) = _solo();
        _assertStatus(_check(id, e, a, address(0), 100_000, c, o, abi.encode(key)), ProofStatus.Valid);
        _assertStatus(_check(otherId, other, a, address(0), 100_000, c, o, abi.encode(key)), ProofStatus.Invalid);
    }

    /// Why a target must read no state. The presenter chooses the copy, so it can deploy one whose
    /// storage accepts anything: same code hash, forged Valid.
    function test_a_target_that_reads_storage_can_be_forged_which_is_why_it_must_not_be_registered() public {
        address a = address(adapterV4);
        address honest = address(new StatefulTarget(keccak256("honest key")));
        VerifierEntry memory e = _entry(a, honest, 1, OUTPUT_SIZE, 100_000, bytes32(0));
        bytes32 id = registry.register(e, a, honest);
        (bytes32[] memory c, bytes memory o,) = _solo();
        bytes memory forged = abi.encode("anything");
        _assertStatus(_check(id, e, a, honest, 100_000, c, o, forged), ProofStatus.Invalid);
        address presenters = address(new StatefulTarget(bytes32(forged)));
        assertEq(presenters.codehash, honest.codehash);
        _assertStatus(_check(id, e, a, presenters, 100_000, c, o, forged), ProofStatus.Valid);
    }

    // ── Shape, checked before any adapter is asked ──────────────────────────────────────────────

    function test_arguments_that_do_not_fit_the_entry_are_invalid() public {
        // An adapter that accepts anything: only the library's own check can refuse.
        address a = address(new AlwaysTrueAdapter());
        VerifierEntry memory e = _entry(a, address(0), 8, OUTPUT_SIZE, 100_000, bytes32(0));
        bytes32 id = registry.register(e, a, address(0));

        (bytes32[] memory c8, bytes memory o8, bytes memory p) = _k8();
        _assertStatus(_check(id, e, a, address(0), 100_000, c8, o8, p), ProofStatus.Valid);

        (bytes32[] memory c1, bytes memory o1,) = _solo();
        _assertStatus(_check(id, e, a, address(0), 100_000, c1, o1, p), ProofStatus.Invalid);
        _assertStatus(_check(id, e, a, address(0), 100_000, c8, o1, p), ProofStatus.Invalid);
        _assertStatus(_check(id, e, a, address(0), 100_000, c1, o8, p), ProofStatus.Invalid);
        _assertStatus(_check(id, e, a, address(0), 100_000, c8, new bytes(o8.length + 32), p), ProofStatus.Invalid);
        // The shape is decided before the gas is looked at.
        _assertStatus(_check(id, e, a, address(0), 0, c1, o1, p), ProofStatus.Invalid);
    }

    // ── Adapters and targets that misbehave ─────────────────────────────────────────────────────

    function test_always_true_adapter_is_valid_and_always_false_is_invalid() public {
        _assertStatus(_registerAndCheck(address(new AlwaysTrueAdapter()), SOLO, 100_000, bytes32(0)), ProofStatus.Valid);
        _assertStatus(
            _registerAndCheck(address(new AlwaysFalseAdapter()), SOLO, 100_000, bytes32(0)), ProofStatus.Invalid
        );
    }

    /// None of these answers is a definite rejection, so all are Unverifiable.
    function test_misbehaving_adapters_never_give_valid() public {
        address[6] memory bad = [
            address(new RevertingAdapter()),
            address(new RevertsWithTrueAdapter()),
            address(new GasBurnerAdapter()),
            address(new ReturnsTwoAdapter()),
            address(new ReturnsTwoWordsAdapter()),
            address(new ReturnsNothingAdapter())
        ];
        for (uint256 i = 0; i < bad.length; i++) {
            _assertStatus(_registerAndCheck(bad[i], SOLO, 100_000, bytes32(uint256(i))), ProofStatus.Unverifiable);
        }
    }

    /// Adapter V4 turns each cheap failure into `false`, which leaves gas to spare and is a
    /// rejection; the burner exhausts the gas, the adapter reverts, and the check answers
    /// Unverifiable.
    function test_misbehaving_targets_behind_the_ezkl_adapter_never_give_valid() public {
        address[6] memory bad = [
            address(new RevertingTarget()),
            address(new RevertsWithTrueTarget()),
            address(new GasBurnerTarget()),
            address(new ReturnsTwoTarget()),
            address(new ReturnsTwoWordsTarget()),
            address(new ReturnsNothingTarget())
        ];
        for (uint256 i = 0; i < bad.length; i++) {
            _assertStatus(
                _registerAndCheck(address(adapterV4), bad[i], 100_000, bytes32(uint256(i))),
                i == 2 ? ProofStatus.Unverifiable : ProofStatus.Invalid
            );
        }
    }

    /// An adapter is given the supplied gas and no more, however much the transaction carries.
    function test_adapter_cannot_spend_more_than_the_supplied_gas() public {
        address a = address(new GasBurnerAdapter());
        VerifierEntry memory e = _entry(a, SOLO, 1, OUTPUT_SIZE, 100_000, bytes32(0));
        bytes32 id = registry.register(e, a, SOLO);
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();

        _assertStatus(
            harness.checkWithEntry{gas: 5_000_000}(id, e, a, SOLO, 100_000, c, o, p), ProofStatus.Unverifiable
        );
        uint256 used = vm.lastCallGas().gasTotalUsed;
        emit log_named_uint("gas used with 100,000 supplied and an adapter that burns everything", used);
        assertLt(used, 150_000);
    }

    // ── Gas: the submitter cannot turn a valid proof into an invalid one ─────────────────────────

    function test_insufficient_gas_reverts_with_a_typed_error() public view {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        bytes memory call = abi.encodeCall(
            ProofCheckHarness.checkWithEntry, (soloId, soloEntry, address(adapterV4), SOLO, soloGas, c, o, p)
        );

        // Enough to reach the check, not enough to hand over the supplied amount in full.
        (bool ok, bytes memory ret) = address(harness).staticcall{gas: soloGas}(call);
        assertFalse(ok, "ran the verifier short of gas");
        assertEq(bytes4(ret), ProofCheck.InsufficientGasForVerifier.selector);

        call = abi.encodeCall(ProofCheckHarness.checkById, (soloId, address(adapterV4), SOLO, soloGas, c, o, p));
        (ok, ret) = address(harness).staticcall{gas: soloGas}(call);
        assertFalse(ok, "ran the verifier short of gas");
        assertEq(bytes4(ret), ProofCheck.InsufficientGasForVerifier.selector);
    }

    /// Sweep the gas given to a check of a valid proof. Every attempt must end in one of two ways:
    /// the call reverts, or the status is Valid. `Invalid` must never appear.
    function test_no_gas_amount_turns_a_valid_proof_invalid() public view {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        bytes memory call = abi.encodeCall(
            ProofCheckHarness.checkWithEntry, (soloId, soloEntry, address(adapterV4), SOLO, soloGas, c, o, p)
        );
        uint256 valid;
        uint256 typedReverts;
        for (uint256 g = 20_000; g <= 700_000; g += 9_973) {
            (bool ok, bytes memory ret) = address(harness).staticcall{gas: g}(call);
            if (ok) {
                _assertStatus(abi.decode(ret, (ProofStatus)), ProofStatus.Valid);
                valid++;
            } else {
                assertTrue(
                    ret.length == 0 || bytes4(ret) == ProofCheck.InsufficientGasForVerifier.selector,
                    "unexpected revert"
                );
                if (ret.length != 0) typedReverts++;
            }
        }
        assertGt(valid, 0, "sweep never reached a successful check");
        assertGt(typedReverts, 0, "sweep never hit the gas rule");
    }

    /// The same sweep with an adapter that accepts only if it was started with the whole supplied
    /// amount, to the unit of gas, in steps fine enough to land on the boundary. If the library ever
    /// hands over less without reverting, the status is Invalid. The floor is far lower, so what the
    /// adapter gets is the supplied amount and not the floor.
    function test_adapter_always_receives_the_supplied_gas_in_full() public {
        // Large enough that the 64/63 term (supplied / 63) is far bigger than the fixed margin,
        // so dropping either one is visible.
        uint32 supplied = 3_000_000;
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();

        // Calibrate: how much gas does the gauge spend before it looks at its gas?
        uint256 probeThreshold = supplied - 1_000;
        address probe = address(new GasGaugeAdapter(probeThreshold));
        uint256 g = probeThreshold;
        while (true) {
            (bool reached, bytes memory answer) = probe.staticcall{gas: g}(hex"00000000");
            if (reached && abi.decode(answer, (uint256)) == 1) break;
            g++;
        }
        uint256 spentBeforeLooking = g - probeThreshold;
        assertLt(spentBeforeLooking, 200, "calibration");

        // This gauge says yes if and only if it was started with at least `supplied` gas.
        address gauge = address(new GasGaugeAdapter(supplied - spentBeforeLooking));
        (bool ok, bytes memory ret) = gauge.staticcall{gas: supplied}(hex"00000000");
        assertTrue(ok && abi.decode(ret, (uint256)) == 1, "gauge accepts the exact amount");
        (ok, ret) = gauge.staticcall{gas: supplied - 1}(hex"00000000");
        assertTrue(ok && abi.decode(ret, (uint256)) == 0, "gauge refuses one unit less");

        VerifierEntry memory e = _entry(gauge, address(0), 1, OUTPUT_SIZE, 50_000, bytes32(0));
        bytes32 id = registry.register{gas: 5_000_000}(e, gauge, address(0));
        bytes memory call =
            abi.encodeCall(ProofCheckHarness.checkWithEntry, (id, e, gauge, address(0), supplied, c, o, p));

        uint256 valid;
        uint256 typedReverts;
        for (g = supplied; g <= uint256(supplied) + supplied / 63 + 30_000; g += 23) {
            (ok, ret) = address(harness).staticcall{gas: g}(call);
            if (ok) {
                _assertStatus(abi.decode(ret, (ProofStatus)), ProofStatus.Valid);
                valid++;
            } else {
                assertEq(bytes4(ret), ProofCheck.InsufficientGasForVerifier.selector, "unexpected revert");
                typedReverts++;
            }
        }
        assertGt(valid, 0, "sweep never reached a successful check");
        assertGt(typedReverts, 0, "sweep never hit the gas rule");
    }
}
