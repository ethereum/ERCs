// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {CheckBase} from "./CheckBase.sol";
import {VerifierEntry} from "../src/IVerifierRegistry.sol";
import {IProofAdapter} from "../src/IProofAdapter.sol";
import {ProofStatus} from "../src/ProofCheck.sol";
import {Halo2EzklAdapterV4} from "../src/Halo2EzklAdapterV4.sol";
import {AnswersFalseAdapter} from "./mocks/Mocks.sol";

// A verifier that runs out of gas must never read as Invalid. The exhaustion chains below are the
// probe's in the ERC's Test Cases:
// `d` counts the nested calls that forward all their gas, starting with the adapter's call to its
// target. Exhaustion at depth d leaves about gas * (1 - (63/64)^d) unspent: 1.1%, 3.0%, 4.5%,
// 6.0%, 7.5% for d = 1..5. The threshold is 1/16 (6.25%), so chains up to d = 4 read as
// Unverifiable, and d = 5 is the depth that must not be registered.

/// Leaf: burns every unit of gas it is given.
contract Looper {
    fallback() external {
        assembly {
            for {} 1 {} {}
        }
    }
}

/// Forwards all its gas to `next`, then reverts with no data whatever happened, as a generated
/// verifier does when an inner call fails.
contract Forwarder {
    address internal immutable next;

    constructor(address n) {
        next = n;
    }

    fallback() external {
        address n = next;
        assembly {
            calldatacopy(0, 0, calldatasize())
            pop(staticcall(gas(), n, 0, calldatasize(), 0, 0))
            revert(0, 0)
        }
    }
}

/// Forwards all its gas to a precompile with an input the gas cannot pay for (MODEXP) or that the
/// precompile rejects (ECPAIRING, a point off the curve), then reverts with no data. A precompile
/// given bad input consumes all the gas it was given, exactly like running out of gas.
contract PrecompileCaller {
    bool internal immutable pairing;

    constructor(bool p) {
        pairing = p;
    }

    fallback() external {
        bool p = pairing;
        assembly {
            let ptr := mload(0x40)
            switch p
            case 0 {
                // MODEXP, 1024-byte base, exponent and modulus, all bits set: far above any amount supplied here.
                mstore(ptr, 1024)
                mstore(add(ptr, 0x20), 1024)
                mstore(add(ptr, 0x40), 1024)
                let d := add(ptr, 0x60)
                for { let i := 0 } lt(i, 3072) { i := add(i, 0x20) } { mstore(add(d, i), not(0)) }
                pop(staticcall(gas(), 0x05, ptr, add(0x60, 3072), 0, 0x20))
            }
            default {
                // ECPAIRING with one pair whose G1 point (1, 3) is not on the curve.
                mstore(ptr, 1)
                mstore(add(ptr, 0x20), 3)
                for { let i := 0x40 } lt(i, 0xc0) { i := add(i, 0x20) } { mstore(add(ptr, i), 0) }
                pop(staticcall(gas(), 0x08, ptr, 0xc0, 0, 0x20))
            }
            revert(0, 0)
        }
    }
}

/// An adapter that spends gas until `keep` is left, then answers `false`.
contract LeaveGasAdapter {
    uint256 internal immutable keep;

    constructor(uint256 k) {
        keep = k;
    }

    function proofSystem() external pure returns (bytes32) {
        return keccak256("test/leave-gas");
    }

    fallback() external {
        uint256 k = keep;
        assembly {
            for {} gt(gas(), k) {} {}
            mstore(0, 0)
            return(0, 0x20)
        }
    }
}

/// A target that spends gas until `keep` is left, then reverts with no data (a generated verifier's
/// rejection).
contract LeaveGasTarget {
    uint256 internal immutable keep;

    constructor(uint256 k) {
        keep = k;
    }

    fallback() external {
        uint256 k = keep;
        assembly {
            for {} gt(gas(), k) {} {}
            revert(0, 0)
        }
    }
}

contract OutOfGasClassificationTest is CheckBase {
    uint32 internal constant PROBE_GAS = 600_000;

    AnswersFalseAdapter internal answersFalse;

    function setUp() public override {
        super.setUp();
        answersFalse = new AnswersFalseAdapter();
    }

    /// Register `target` behind `adapter_` with the probe's gas and check the solo statement.
    function _checkTarget(address adapter_, address target) internal returns (ProofStatus) {
        VerifierEntry memory e = _entry(adapter_, target, 1, OUTPUT_SIZE, PROBE_GAS, bytes32(0));
        bytes32 id = registry.register(e, adapter_, target);
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        return _check(id, e, adapter_, target, PROBE_GAS, c, o, p);
    }

    function _chains() internal returns (address[7] memory t, string[7] memory label) {
        address leaf = address(new Looper());
        address modexp = address(new PrecompileCaller(false));
        address pairing = address(new PrecompileCaller(true));
        address d3 = address(new Forwarder(modexp));
        address d4 = address(new Forwarder(d3));
        t = [leaf, address(new Forwarder(leaf)), modexp, pairing, d3, d4, address(new Forwarder(d4))];
        label = [
            "d=1 target loops",
            "d=2 target -> loop",
            "d=2 target -> MODEXP out of gas",
            "d=2 target -> ECPAIRING, point off the curve",
            "d=3 target -> helper -> MODEXP",
            "d=4 target -> helper -> helper -> MODEXP",
            "d=5 target -> helper x3 -> MODEXP"
        ];
    }

    // ── Exhaustion chains (the probe's cases) ───────────────────────────────────────────────────

    /// Behind an adapter that answers `false` for all of them: the check alone must read every
    /// chain up to d = 4, and both precompile cases, as Unverifiable.
    function test_exhaustion_to_depth_4_is_unverifiable_behind_an_adapter_that_answers_false() public {
        (address[7] memory t, string[7] memory label) = _chains();
        for (uint256 i = 0; i < 6; i++) {
            assertEq(uint8(_checkTarget(address(answersFalse), t[i])), uint8(ProofStatus.Unverifiable), label[i]);
        }
    }

    function test_exhaustion_to_depth_4_is_unverifiable_behind_adapter_v4() public {
        (address[7] memory t, string[7] memory label) = _chains();
        for (uint256 i = 0; i < 6; i++) {
            assertEq(uint8(_checkTarget(address(adapterV4), t[i])), uint8(ProofStatus.Unverifiable), label[i]);
        }
    }

    /// Adapter V4 itself reverts for every chain up to d = 4 instead of answering `false`.
    function test_adapter_v4_reverts_on_exhaustion_to_depth_4() public {
        (address[7] memory t, string[7] memory label) = _chains();
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        bytes memory call;
        for (uint256 i = 0; i < 6; i++) {
            call = abi.encodeCall(IProofAdapter.verify, (t[i], SOLO_VK_HASH, OUTPUT_SIZE, c, o, p));
            (bool ok, bytes memory ret) = address(adapterV4).staticcall{gas: PROBE_GAS}(call);
            assertFalse(ok, label[i]);
            assertEq(bytes4(ret), Halo2EzklAdapterV4.TargetGasExhausted.selector, label[i]);
        }
    }

    /// d = 5 leaves about 7.5% unspent, over the 1/16 line: it reads as a rejection. This is the
    /// depth that must not be registered, and the reason for that rule.
    function test_depth_5_reads_as_a_rejection_which_is_why_it_must_not_be_registered() public {
        (address[7] memory t,) = _chains();
        _assertStatus(_checkTarget(address(answersFalse), t[6]), ProofStatus.Invalid);
        _assertStatus(_checkTarget(address(adapterV4), t[6]), ProofStatus.Invalid);
    }

    // ── The 1/16 boundary ───────────────────────────────────────────────────────────────────────

    /// An adapter that answers `false` with `keep` gas left. Sweeping `keep` across 1/16 of the supplied gas,
    /// the answer must turn from Unverifiable to Invalid exactly once, within a few hundred gas of
    /// the line: below it, a `false` cannot be told from exhaustion.
    function test_check_boundary_is_one_sixteenth_of_the_supplied_gas() public {
        // The floor is a tenth of it: the line follows the supplied amount, not the floor.
        uint256 supplied = PROBE_GAS;
        uint256 line = supplied / 16;
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        uint256 flip;
        for (uint256 keep = line - 2_000; keep <= line + 2_000; keep += 25) {
            address a = address(new LeaveGasAdapter(keep));
            VerifierEntry memory e = _entry(a, address(0), 1, OUTPUT_SIZE, PROBE_GAS / 10, 0);
            ProofStatus s = _check(registry.register(e, a, address(0)), e, a, address(0), supplied, c, o, p);
            if (flip == 0) {
                if (s == ProofStatus.Invalid) flip = keep;
                else _assertStatus(s, ProofStatus.Unverifiable);
            } else {
                _assertStatus(s, ProofStatus.Invalid);
            }
        }
        emit log_named_uint("supplied gas / 16", line);
        emit log_named_uint("least gas left at which a false reads as Invalid", flip);
        assertGt(flip, 0, "never Invalid");
        assertApproxEqAbs(flip, line, 300, "flip point");
    }

    /// The same sweep one level down: a target that rejects with `keep` gas left behind adapter V4.
    /// The adapter keeps 1/64 of its gas back from the call, so its line sits lower by about that
    /// much; what matters is that it flips once, from a revert to `false`, near 1/16 of its gas.
    function test_adapter_v4_boundary_is_one_sixteenth_of_its_gas() public {
        uint256 supplied = PROBE_GAS;
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        uint256 flip;
        uint256 start = supplied / 16 - supplied / 64 - 2_000;
        for (uint256 keep = start; keep <= supplied / 16 + 1_000; keep += 25) {
            bytes memory call = abi.encodeCall(
                IProofAdapter.verify, (address(new LeaveGasTarget(keep)), SOLO_VK_HASH, OUTPUT_SIZE, c, o, p)
            );
            (bool ok, bytes memory ret) = address(adapterV4).staticcall{gas: supplied}(call);
            if (flip == 0) {
                if (ok) {
                    flip = keep;
                    assertFalse(abi.decode(ret, (bool)), "false, not true");
                } else {
                    assertEq(bytes4(ret), Halo2EzklAdapterV4.TargetGasExhausted.selector, "typed revert");
                }
            } else {
                assertTrue(ok, "once false, always false above");
                assertFalse(abi.decode(ret, (bool)), "false, not true");
            }
        }
        emit log_named_uint("supplied gas / 16", supplied / 16);
        emit log_named_uint("least gas the target leaves at which adapter v4 answers false", flip);
        assertGt(flip, start, "the sweep must start in the revert region");
        assertGt(flip, supplied / 16 - supplied / 64 - 1_000, "flip point, low side");
        assertLt(flip, supplied / 16, "flip point, high side");
    }

    // ── A verifier that rejects late ────────────────────────────────────────────────────────────
    // The mock verifiers spend most of their gas before they decide, as a generated verifier
    // reaches its final pairing, so a wrong statement leaves about as little gas as a valid one.

    /// Gas only 2% over the valid path: a valid proof is Valid and an early rejection is Invalid, but a
    /// late rejection leaves less than 1/16 of it and reads Unverifiable, behind either adapter.
    /// Fail-safe, and the same entry reports the rejection once the caller supplies 1.10 times.
    function test_a_late_rejection_with_tight_gas_is_unverifiable_and_with_more_invalid() public {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        uint256 warm = _validPath(address(adapterV4), SOLO, c, o, p);
        uint32 tight = uint32(warm * 102 / 100);
        address[2] memory adapters = [address(adapterV4), address(answersFalse)];
        for (uint256 k = 0; k < 2; k++) {
            VerifierEntry memory e = _entry(adapters[k], SOLO, 1, OUTPUT_SIZE, tight, SOLO_VK_HASH);
            address a = adapters[k];
            bytes32 id = registry.register(e, a, SOLO);
            _assertStatus(_check(id, e, a, SOLO, tight, c, o, p), ProofStatus.Valid);
            bytes memory wrong = bytes.concat(o);
            _setWord(wrong, 9, _word(wrong, 9) + 1);
            _assertStatus(_check(id, e, a, SOLO, tight, c, wrong, p), ProofStatus.Unverifiable);
            _assertStatus(_check(id, e, a, SOLO, tight, c, o, bytes.concat(p, hex"00")), ProofStatus.Invalid);
            _assertStatus(_check(id, e, a, SOLO, warm * 110 / 100, c, wrong, p), ProofStatus.Invalid);
        }
    }

    /// At 1.10 times the valid path as a first call, as the entries in setUp are sized, every
    /// rejection, late or early, reads Invalid.
    function test_at_1_10_times_the_valid_path_every_rejection_is_invalid() public view {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        _assertStatus(_check(soloId, soloEntry, address(adapterV4), SOLO, soloGas, c, o, p), ProofStatus.Valid);
        bytes memory wrong = bytes.concat(o);
        _setWord(wrong, 9, _word(wrong, 9) + 1);
        _assertStatus(_check(soloId, soloEntry, address(adapterV4), SOLO, soloGas, c, wrong, p), ProofStatus.Invalid);
        _assertStatus(
            _check(soloId, soloEntry, address(adapterV4), SOLO, soloGas, c, o, bytes.concat(p, hex"00")),
            ProofStatus.Invalid
        );

        (c, o, p) = _k8();
        _assertStatus(_check(k8Id, k8Entry, address(adapterV4), K8, k8Gas, c, o, p), ProofStatus.Valid);
        wrong = bytes.concat(o);
        _setWord(wrong, wrong.length / 32 - 1, _word(wrong, wrong.length / 32 - 1) + 1);
        _assertStatus(_check(k8Id, k8Entry, address(adapterV4), K8, k8Gas, c, wrong, p), ProofStatus.Invalid);
        _assertStatus(
            _check(k8Id, k8Entry, address(adapterV4), K8, k8Gas, c, o, bytes.concat(p, hex"00")), ProofStatus.Invalid
        );
    }

    /// A valid proof with too little gas supplied, through both adapters: whatever the shortfall, the
    /// check never answers Invalid.
    function test_a_valid_proof_short_of_gas_is_never_invalid() public {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        uint256 n;
        for (uint32 a = 300_000; a < SOLO_WORK; a += 7_500) {
            for (uint256 k = 0; k < 2; k++) {
                address ad = k == 0 ? address(answersFalse) : address(adapterV4);
                VerifierEntry memory e = _entry(ad, SOLO, 1, OUTPUT_SIZE, a, SOLO_VK_HASH);
                ProofStatus s = _check(registry.register(e, ad, SOLO), e, ad, SOLO, a, c, o, p);
                assertTrue(s != ProofStatus.Invalid, "a valid proof read as Invalid");
                if (s == ProofStatus.Unverifiable) n++;
            }
        }
        assertGt(n, 50, "the sweep must reach exhaustion");
    }

    /// When the verifier runs out of gas inside it, adapter V4 reverts with a typed error, where
    /// an adapter that answers `false` does just that.
    function test_adapter_v4_reverts_when_the_verifier_runs_out_of_gas() public view {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        bytes memory call = abi.encodeCall(IProofAdapter.verify, (SOLO, SOLO_VK_HASH, OUTPUT_SIZE, c, o, p));
        (bool ok, bytes memory ret) = address(adapterV4).staticcall{gas: 400_000}(call);
        assertFalse(ok);
        assertEq(bytes4(ret), Halo2EzklAdapterV4.TargetGasExhausted.selector);
        assertFalse(
            answersFalse.verify{gas: 400_000}(SOLO, SOLO_VK_HASH, OUTPUT_SIZE, c, o, p), "the other adapter: false"
        );
    }

    // ── Sizing an entry ─────────────────────────────────────────────────────────────────────────

    /// The first call in a transaction costs 5,000 more than a repeat with the same arguments: the
    /// EIP-2929 surcharge for a cold account, 2,500 for the adapter and 2,500 for the target. A
    /// check reads both code hashes before the call, so inside a check both are warm. Floors are sized
    /// at 1.10 times the cold first call.
    function test_first_call_surcharge_is_eip2929_and_entries_are_sized_over_it() public view {
        // The adapter and the verifier were created in setUp, so they are cold here.
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        uint256 cold = _validPath(address(adapterV4), SOLO, c, o, p);
        uint256 warm = _validPath(address(adapterV4), SOLO, c, o, p);
        assertEq(cold - warm, 5_000, "adapter and target cold");
        assertGe(uint256(soloGas) * 100, cold * 110, "entry >= 1.10 x first call");
    }

    /// Warming the two accounts with EXTCODEHASH, as the check does, removes the surcharge.
    function test_extcodehash_removes_the_first_call_surcharge() public view {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        assertTrue(address(adapterV4).codehash != bytes32(0) && SOLO.codehash != bytes32(0));
        uint256 first = _validPath(address(adapterV4), SOLO, c, o, p);
        uint256 repeat = _validPath(address(adapterV4), SOLO, c, o, p);
        assertEq(first, repeat);
    }
}
