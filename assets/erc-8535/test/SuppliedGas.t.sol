// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {CheckBase} from "./CheckBase.sol";
import {VerifierEntry} from "../src/IVerifierRegistry.sol";
import {ProofCheck, ProofStatus} from "../src/ProofCheck.sol";
import {AnswersFalseAdapter, ProofCheckHarness} from "./mocks/Mocks.sol";

/// Burns the gas written into its code. At a fixed address it plays a precompile: other code there is
/// another price, and no code hash an entry holds changes.
contract Toll {
    uint256 private immutable amount;

    constructor(uint256 amount_) {
        amount = amount_;
    }

    fallback() external {
        uint256 start = gasleft();
        uint256 a = amount;
        while (start - gasleft() < a) {}
    }
}

/// Pays the toll, then asks the verifier, with all its gas both times. Rejects as the verifier does, by
/// reverting with no data.
contract TolledVerifier {
    address private immutable toll;
    address private immutable verifier;

    constructor(address toll_, address verifier_) {
        toll = toll_;
        verifier = verifier_;
    }

    fallback() external {
        (address t, address v) = (toll, verifier);
        assembly {
            if iszero(staticcall(gas(), t, 0, 0, 0, 0)) { revert(0, 0) }
            calldatacopy(0, 0, calldatasize())
            if iszero(staticcall(gas(), v, 0, calldatasize(), 0, 0x20)) { revert(0, 0) }
            return(0, 0x20)
        }
    }
}

/// Passes the call on with all its gas, and the answer back. Stacked to make a deeper call chain.
contract Relay {
    address private immutable next;

    constructor(address next_) {
        next = next_;
    }

    fallback() external {
        address n = next;
        assembly {
            calldatacopy(0, 0, calldatasize())
            if iszero(staticcall(gas(), n, 0, calldatasize(), 0, 0x20)) { revert(0, 0) }
            return(0, 0x20)
        }
    }
}

/// The gas of a check comes from the caller, at or above the entry's floor.
contract SuppliedGasTest is CheckBase {
    struct Case {
        bytes32 id;
        VerifierEntry e;
        address a;
        address t;
        bytes32[] c;
        bytes o;
        bytes p;
    }

    struct Tally {
        uint256 valid;
        uint256 invalid;
        uint256 unverifiable;
        uint256 typedReverts; // InsufficientGasForVerifier
        uint256 bareReverts; // the caller ran out of gas around the check
    }

    address internal answersFalse; // only step 6 stands between its exhaustion and Invalid

    function setUp() public override {
        super.setUp();
        answersFalse = address(new AnswersFalseAdapter());
    }

    function _register(address a, address t, uint32 floor) internal returns (Case memory k) {
        (k.a, k.t) = (a, t);
        k.e = _entry(a, t, 1, OUTPUT_SIZE, floor, keccak256("supplied gas"));
        k.id = registry.register(k.e, a, t);
        (k.c, k.o, k.p) = _solo();
    }

    function _at(Case memory k, uint256 verifyGas) internal view returns (ProofStatus) {
        return _check(k.id, k.e, k.a, k.t, verifyGas, k.c, k.o, k.p);
    }

    /// One check with `verifyGas` supplied, in a call that has `limit` gas.
    function _try(Case memory k, uint256 verifyGas, uint256 limit, Tally memory y) internal view {
        bytes memory call =
            abi.encodeCall(ProofCheckHarness.checkWithEntry, (k.id, k.e, k.a, k.t, verifyGas, k.c, k.o, k.p));
        (bool ok, bytes memory ret) = address(harness).staticcall{gas: limit}(call);
        if (!ok) {
            if (ret.length == 0) y.bareReverts++;
            else if (bytes4(ret) == ProofCheck.InsufficientGasForVerifier.selector) y.typedReverts++;
            else revert("unexpected revert");
            return;
        }
        ProofStatus s = abi.decode(ret, (ProofStatus));
        if (s == ProofStatus.Valid) y.valid++;
        else if (s == ProofStatus.Invalid) y.invalid++;
        else y.unverifiable++;
    }

    // ── The rules for the argument ──────────────────────────────────────────────────────────────

    function test_gas_below_the_floor_reverts() public {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        uint256 floor = soloGas;
        vm.expectRevert(abi.encodeWithSelector(ProofCheck.GasBelowMinimum.selector, floor, floor - 1));
        harness.checkWithEntry(soloId, soloEntry, address(adapterV3), SOLO, floor - 1, c, o, p);
        vm.expectRevert(abi.encodeWithSelector(ProofCheck.GasBelowMinimum.selector, floor, 0));
        harness.checkById(soloId, address(adapterV3), SOLO, 0, c, o, p);
        _assertStatus(_check(soloId, soloEntry, address(adapterV3), SOLO, floor, c, o, p), ProofStatus.Valid);
        _assertStatus(_check(soloId, soloEntry, address(adapterV3), SOLO, 5 * floor, c, o, p), ProofStatus.Valid);
    }

    function test_gas_that_cannot_be_forwarded_reverts_up_to_the_largest_value() public view {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        uint256[4] memory g = [uint256(2_000_000), type(uint64).max, type(uint256).max - 1, type(uint256).max];
        for (uint256 i = 0; i < g.length; i++) {
            (bool ok, bytes memory ret) = address(harness).staticcall{gas: 2_000_000}(
                abi.encodeCall(
                    ProofCheckHarness.checkWithEntry, (soloId, soloEntry, address(adapterV3), SOLO, g[i], c, o, p)
                )
            );
            assertFalse(ok);
            assertEq(bytes4(ret), ProofCheck.InsufficientGasForVerifier.selector);
        }
    }

    // ── A valid proof is never Invalid ──────────────────────────────────────────────────────────

    /// A floor of 1 lets the sweep starve the verifier at every amount.
    function test_no_supplied_amount_turns_a_valid_proof_invalid() public {
        for (uint256 i = 0; i < 2; i++) {
            Case memory k = _register(i == 0 ? address(adapterV3) : answersFalse, SOLO, 1);
            Tally memory y;
            for (uint256 g = 20_000; g < 900_000; g += 1_013) {
                _try(k, g, 3_000_000, y);
            }
            assertEq(y.invalid, 0, "a valid proof read as Invalid");
            assertTrue(y.valid > 100 && y.unverifiable > 100, "the sweep covers both sides");
            assertEq(y.typedReverts + y.bareReverts, 0);
        }
    }

    function test_no_supplied_amount_and_gas_limit_turn_a_valid_proof_invalid() public {
        uint256[4] memory g = [uint256(60_000), 450_000, 550_000, 900_000];
        for (uint256 i = 0; i < 2; i++) {
            Case memory k = _register(i == 0 ? address(adapterV3) : answersFalse, SOLO, 1);
            Tally memory y;
            for (uint256 j = 0; j < g.length; j++) {
                for (uint256 limit = 1_000; limit < 1_000_000; limit += 9_973) {
                    _try(k, g[j], limit, y);
                }
                // Finely around the point where the check starts to run.
                uint256 line = g[j] + g[j] / 63;
                for (uint256 limit = line; limit < line + 30_000; limit += 211) {
                    _try(k, g[j], limit, y);
                }
            }
            assertEq(y.invalid, 0, "a valid proof read as Invalid");
            assertTrue(y.valid > 0 && y.unverifiable > 0 && y.typedReverts > 0 && y.bareReverts > 0, "every regime");
        }
    }

    function testFuzz_a_valid_proof_is_never_invalid(uint256 verifyGas, uint256 limit, bool plain) public {
        Case memory k = _register(plain ? answersFalse : address(adapterV3), SOLO, 1);
        Tally memory y;
        _try(k, bound(verifyGas, 1, 2_000_000), bound(limit, 1_000, 3_000_000), y);
        assertEq(y.invalid, 0);
    }

    /// The other half: a wrong statement is never Valid, and is Invalid at 1.10 times the cost and at
    /// every larger amount.
    function test_a_real_rejection_is_invalid_with_enough_gas() public {
        for (uint256 i = 0; i < 2; i++) {
            Case memory k = _register(i == 0 ? address(adapterV3) : answersFalse, SOLO, 1);
            uint256 cost = _validPath(k.a, k.t, k.c, k.o, k.p);
            _setWord(k.o, 9, _word(k.o, 9) + 1);
            Tally memory y;
            for (uint256 g = 20_000; g < 900_000; g += 2_003) {
                _try(k, g, 3_000_000, y);
            }
            assertEq(y.valid, 0, "a wrong statement read as Valid");
            for (uint256 g = cost * 110 / 100; g < 12_000_000; g = g * 3 / 2) {
                _assertStatus(_at(k, g), ProofStatus.Invalid);
            }
        }
    }

    // ── Repricing ───────────────────────────────────────────────────────────────────────────────

    /// An entry sized as the ERC recommends, and then a verifier that costs half as much again, with no
    /// registered code changed. At the floor the valid proof is Unverifiable; with more gas, the same id
    /// gives Valid, and Invalid for a wrong statement.
    function test_after_a_repricing_more_gas_makes_a_valid_proof_checkable() public {
        address toll = makeAddr("toll");
        vm.etch(toll, address(new Toll(0)).code);
        address t = address(new TolledVerifier(toll, SOLO));
        address[2] memory adapters = [address(adapterV3), answersFalse];
        uint256[2] memory costs;
        Case[2] memory k;
        for (uint256 i = 0; i < 2; i++) {
            (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
            costs[i] = _validPath(adapters[i], t, c, o, p);
            k[i] = _register(adapters[i], t, _sized(costs[i]));
            _assertStatus(_at(k[i], k[i].e.minVerifyGas), ProofStatus.Valid);
        }

        bytes32 codeHash = t.codehash;
        vm.etch(toll, address(new Toll(costs[0] / 2)).code);
        assertEq(t.codehash, codeHash, "no registered code changed");

        for (uint256 i = 0; i < 2; i++) {
            _assertStatus(_at(k[i], k[i].e.minVerifyGas), ProofStatus.Unverifiable);
            uint256 cost = _validPath(k[i].a, t, k[i].c, k[i].o, k[i].p);
            assertApproxEqRel(cost, costs[i] * 3 / 2, 0.01e18, "half as much again");
            _assertStatus(_at(k[i], cost * 110 / 100), ProofStatus.Valid);

            Tally memory y;
            for (uint256 g = k[i].e.minVerifyGas; g < 1_200_000; g += 3_001) {
                _try(k[i], g, 3_000_000, y);
            }
            assertEq(y.invalid, 0, "a valid proof read as Invalid");
            assertTrue(y.valid > 0 && y.unverifiable > 0, "the sweep covers both sides");

            _setWord(k[i].o, 9, _word(k[i].o, 9) + 1);
            _assertStatus(_at(k[i], cost * 110 / 100), ProofStatus.Invalid);
        }
    }

    // ── The floor does not replace the depth rule ───────────────────────────────────────────────

    /// A target whose all-gas calls go five deep, which must not be registered. The floor keeps a
    /// presenter from starving it into Invalid at the price it was sized for. After a repricing it no
    /// longer does: a valid proof reads Invalid at the floor. At depth four the same steps give
    /// Unverifiable.
    function test_the_floor_protects_a_deeper_target_only_until_a_repricing() public {
        address toll = makeAddr("toll");
        for (uint256 depth = 4; depth <= 5; depth++) {
            vm.etch(toll, address(new Toll(0)).code);
            // The toll is the last call: adapter -> relays -> tolled verifier -> toll.
            address t = address(new TolledVerifier(toll, SOLO));
            for (uint256 d = 2; d < depth; d++) {
                t = address(new Relay(t));
            }
            (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
            Case memory k = _register(answersFalse, t, _sized(_validPath(answersFalse, t, c, o, p)));
            Tally memory y;
            for (uint256 g = k.e.minVerifyGas; g < 900_000; g += 9_973) {
                _try(k, g, 3_000_000, y);
            }
            assertEq(y.invalid + y.unverifiable, 0, "protected by the floor");

            vm.etch(toll, address(new Toll(1_000_000)).code);
            _assertStatus(_at(k, k.e.minVerifyGas), depth == 4 ? ProofStatus.Unverifiable : ProofStatus.Invalid);
        }
    }
}
