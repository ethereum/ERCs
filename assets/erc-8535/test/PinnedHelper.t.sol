// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Vm, VmSafe} from "forge-std/Vm.sol";
import {CheckBase} from "./CheckBase.sol";
import {VerifierEntry} from "../src/IVerifierRegistry.sol";
import {IProofAdapter} from "../src/IProofAdapter.sol";
import {ProofStatus} from "../src/ProofCheck.sol";
import {TEST_PROOF_SYSTEM} from "./mocks/Mocks.sol";

/// The helper: decides whether `proof` belongs to the statement with this digest.
contract Helper {
    function accepts(bytes32 digest, bytes calldata proof) external pure returns (bool) {
        return proof.length == 32 && bytes32(proof) == keccak256(abi.encode("helper", digest));
    }
}

/// What another chain may hold at the helper's address: code that accepts everything.
contract OtherHelper {
    function accepts(bytes32, bytes calldata) external pure returns (bool) {
        return true;
    }
}

/// A target that leaves its decision to a helper at an immutable address, called with all of its gas.
/// It rejects by reverting with no data, as a generated verifier does. Its code hash fixes the
/// helper's address, not the helper's code.
contract HelperCallingTarget {
    address internal immutable helper;

    constructor(address helper_) {
        helper = helper_;
    }

    function verifyDigest(bytes32 digest, bytes calldata proof) external view returns (bool) {
        (bool success, bytes memory ret) = helper.staticcall(abi.encodeCall(Helper.accepts, (digest, proof)));
        if (!success || ret.length != 32 || abi.decode(ret, (uint256)) != 1) {
            assembly {
                revert(0, 0)
            }
        }
        return true;
    }
}

/// The same target with the helper's address in storage, written only by the constructor. Storage is not
/// part of the code, so copies with different helpers have the same code hash. It reads its own storage,
/// which the Adapter section forbids. Must not be registered.
contract StorageHelperTarget {
    address internal helper;

    constructor(address helper_) {
        helper = helper_;
    }

    function verifyDigest(bytes32 digest, bytes calldata proof) external view returns (bool) {
        (bool success, bytes memory ret) = helper.staticcall(abi.encodeCall(Helper.accepts, (digest, proof)));
        if (!success || ret.length != 32 || abi.decode(ret, (uint256)) != 1) {
            assembly {
                revert(0, 0)
            }
        }
        return true;
    }
}

/// The same decision as `Helper`, in a library. Solidity calls a library's external functions with
/// DELEGATECALL.
library LinkedHelper {
    function accepts(bytes32 digest, bytes calldata proof) external pure returns (bool) {
        return proof.length == 32 && bytes32(proof) == keccak256(abi.encode("helper", digest));
    }
}

/// A target split into a contract and a linked library, whose address the linker puts in its code.
contract LibraryCallingTarget {
    function verifyDigest(bytes32 digest, bytes calldata proof) external pure returns (bool) {
        if (!LinkedHelper.accepts(digest, proof)) {
            assembly {
                revert(0, 0)
            }
        }
        return true;
    }
}

/// The same library with a function that is neither view nor pure, so that solc refuses direct calls to
/// it: the code compares ADDRESS with the library's own address, with or without `via_ir`. For a view or
/// pure function solc emits that comparison only without `via_ir`.
library GuardedLibrary {
    function accepts(bytes32 digest, bytes calldata proof) external returns (bool) {
        return proof.length == 32 && bytes32(proof) == keccak256(abi.encode("helper", digest));
    }
}

contract GuardedLibraryCallingTarget {
    function verifyDigest(bytes32 digest, bytes calldata proof) external returns (bool) {
        if (!GuardedLibrary.accepts(digest, proof)) {
            assembly {
                revert(0, 0)
            }
        }
        return true;
    }
}

/// An adapter for `HelperCallingTarget` and the two library-calling targets that does not look at the helper.
/// Must not be registered.
contract UnpinnedHelperAdapter is IProofAdapter {
    error TargetGasExhausted();

    function verify(
        address target,
        bytes32 vkHash,
        uint32 outputSize,
        bytes32[] calldata commitments,
        bytes calldata outputs,
        bytes calldata proof
    ) external view returns (bool ok) {
        uint256 gasAtStart = gasleft();
        _requireHelper();
        bytes32 digest = keccak256(abi.encode(vkHash, outputSize, commitments, outputs));
        (bool success, bytes memory ret) =
            target.staticcall(abi.encodeCall(HelperCallingTarget.verifyDigest, (digest, proof)));
        ok = success && ret.length == 32 && abi.decode(ret, (uint256)) == 1;
        if (!ok && gasleft() <= gasAtStart / 16) revert TargetGasExhausted();
    }

    function proofSystem() external pure returns (bytes32) {
        return TEST_PROOF_SYSTEM;
    }

    function _requireHelper() internal view virtual {}
}

/// The same adapter with the helper pinned: its address and code hash are immutables, so they are part
/// of the adapter's runtime code and of its code hash, and the hash is compared before the target is
/// called.
contract PinnedHelperAdapter is UnpinnedHelperAdapter {
    error HelperCodeMismatch(address helper, bytes32 expected, bytes32 actual);

    address internal immutable helper;
    bytes32 internal immutable helperCodeHash;

    constructor(address helper_, bytes32 helperCodeHash_) {
        helper = helper_;
        helperCodeHash = helperCodeHash_;
    }

    function _requireHelper() internal view override {
        bytes32 actual = helper.codehash;
        if (actual != helperCodeHash) revert HelperCodeMismatch(helper, helperCodeHash, actual);
    }
}

/// The ERC's Adapter section: a target may call a helper contract only if the adapter pins the helper
/// by address and code hash. Another chain is stood in for by changing the code at the helper's
/// address; the registry, the entry, the adapter and the target stay as they are.
contract PinnedHelperTest is CheckBase {
    uint32 internal constant GAS = 200_000;

    address internal helper;
    address internal target;
    address internal pinned;
    address internal unpinned;

    function setUp() public override {
        super.setUp();
        helper = address(new Helper());
        target = address(new HelperCallingTarget(helper));
        pinned = address(new PinnedHelperAdapter(helper, helper.codehash));
        unpinned = address(new UnpinnedHelperAdapter());
    }

    /// The solo statement, and the proof the helper accepts for it.
    function _statementAndProof() internal pure returns (bytes32[] memory c, bytes memory o, bytes memory p) {
        (c, o,) = _solo();
        bytes32 digest = keccak256(abi.encode(SOLO_VK_HASH, OUTPUT_SIZE, c, o));
        p = abi.encode(keccak256(abi.encode("helper", digest)));
    }

    function _register(address adapter_, address target_) internal returns (bytes32 id, VerifierEntry memory e) {
        e = _entry(adapter_, target_, 1, OUTPUT_SIZE, GAS, SOLO_VK_HASH);
        id = registry.register(e, adapter_, target_);
    }

    /// Check a true statement, a wrong output, a wrong proof and a proof of the wrong length.
    function _assertAnswers(address adapter_, address target_, ProofStatus onTrue, ProofStatus onFalse) internal {
        (bytes32 id, VerifierEntry memory e) = _register(adapter_, target_);
        (bytes32[] memory c, bytes memory o, bytes memory p) = _statementAndProof();
        bytes memory wrong = bytes.concat(o);
        _setWord(wrong, 9, _word(wrong, 9) + 1);
        _assertStatus(_check(id, e, adapter_, target_, GAS, c, o, p), onTrue);
        _assertStatus(_check(id, e, adapter_, target_, GAS, c, wrong, p), onFalse);
        _assertStatus(_check(id, e, adapter_, target_, GAS, c, o, abi.encode(uint256(1))), onFalse);
        _assertStatus(_check(id, e, adapter_, target_, GAS, c, o, hex"00"), onFalse);
    }

    /// Whether `account`'s code was run with DELEGATECALL since `vm.startStateDiffRecording`.
    function _ranWithDelegatecall(address account) internal returns (bool found) {
        Vm.AccountAccess[] memory accesses = vm.stopAndReturnStateDiff();
        for (uint256 i = 0; i < accesses.length; i++) {
            if (accesses[i].account == account && accesses[i].kind == VmSafe.AccountAccessKind.DelegateCall) {
                found = true;
            }
        }
    }

    function test_a_pinned_helper_gives_valid_and_invalid() public {
        _assertAnswers(pinned, target, ProofStatus.Valid, ProofStatus.Invalid);
    }

    /// The identifier is the same as with the right helper, because neither the adapter's code nor the
    /// target's has changed: only the adapter's comparison can notice.
    function test_other_code_at_the_helper_address_is_unverifiable() public {
        (bytes32 id,) = _register(pinned, target);
        vm.etch(helper, type(OtherHelper).runtimeCode);
        (bytes32 idWithOtherHelper,) = _register(pinned, target);
        assertEq(idWithOtherHelper, id, "same identifier");
        _assertAnswers(pinned, target, ProofStatus.Unverifiable, ProofStatus.Unverifiable);
    }

    /// Both forms of a missing helper: an account that does not exist (code hash 0), and one that exists
    /// and has no code (the hash of empty code).
    function test_a_missing_helper_is_unverifiable() public {
        address nowhere = makeAddr("a helper that was never deployed");
        assertEq(nowhere.codehash, bytes32(0));
        address t = address(new HelperCallingTarget(nowhere));
        address a = address(new PinnedHelperAdapter(nowhere, helper.codehash));
        _assertAnswers(a, t, ProofStatus.Unverifiable, ProofStatus.Unverifiable);

        vm.deal(nowhere, 1);
        assertEq(nowhere.codehash, keccak256(""));
        _assertAnswers(a, t, ProofStatus.Unverifiable, ProofStatus.Unverifiable);
    }

    function test_the_adapter_reverts_with_the_helper_that_does_not_match() public {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _statementAndProof();
        bytes memory call = abi.encodeCall(IProofAdapter.verify, (target, SOLO_VK_HASH, OUTPUT_SIZE, c, o, p));
        bytes32 expected = helper.codehash;
        vm.etch(helper, type(OtherHelper).runtimeCode);
        (bool ok, bytes memory ret) = pinned.staticcall{gas: GAS}(call);
        assertFalse(ok);
        assertEq(
            ret,
            abi.encodeWithSelector(
                PinnedHelperAdapter.HelperCodeMismatch.selector,
                helper,
                expected,
                keccak256(type(OtherHelper).runtimeCode)
            )
        );
    }

    /// DELEGATECALL counts as a call to the contract that holds the code, so a linked library is a helper
    /// like any other: allowed when the adapter pins it.
    function test_a_pinned_library_run_with_delegatecall() public {
        address library_ = address(LinkedHelper);
        address t = address(new LibraryCallingTarget());
        address a = address(new PinnedHelperAdapter(library_, library_.codehash));
        (bytes32 id,) = _register(a, t);

        vm.startStateDiffRecording();
        _assertAnswers(a, t, ProofStatus.Valid, ProofStatus.Invalid);
        assertTrue(_ranWithDelegatecall(library_), "the target runs the library with DELEGATECALL");

        vm.etch(library_, type(OtherHelper).runtimeCode);
        (bytes32 idWithOtherLibrary,) = _register(a, t);
        assertEq(idWithOtherLibrary, id, "same identifier");
        _assertAnswers(unpinned, t, ProofStatus.Valid, ProofStatus.Valid);
        _assertAnswers(a, t, ProofStatus.Unverifiable, ProofStatus.Unverifiable);
    }

    /// A library whose code compares ADDRESS with its own address. The first assertion fails if the compiler
    /// leaves that comparison out, so the test cannot pass without it.
    function test_a_pinned_library_that_compares_its_own_address() public {
        address library_ = address(GuardedLibrary);
        assertTrue(_comparesOwnAddress(library_), "the library compares ADDRESS with its own address");
        (bool ok,) = library_.call(abi.encodeCall(Helper.accepts, (bytes32(0), "")));
        assertFalse(ok, "a direct call is refused");

        address t = address(new GuardedLibraryCallingTarget());
        address a = address(new PinnedHelperAdapter(library_, library_.codehash));
        _assertAnswers(a, t, ProofStatus.Valid, ProofStatus.Invalid);

        vm.etch(library_, type(OtherHelper).runtimeCode);
        _assertAnswers(a, t, ProofStatus.Unverifiable, ProofStatus.Unverifiable);
    }

    /// Whether the code at `account` has solc's library guard: ADDRESS (0x30) and EQ (0x14) next to a push of
    /// `account` itself, as PUSH20 without `via_ir` and as PUSH32 with it.
    function _comparesOwnAddress(address account) internal view returns (bool) {
        return _contains(account.code, abi.encodePacked(hex"73", account, hex"3014"))
            || _contains(account.code, abi.encodePacked(hex"307f", abi.encode(account), hex"14"));
    }

    function _contains(bytes memory data, bytes memory part) internal pure returns (bool) {
        for (uint256 i = 0; i + part.length <= data.length; i++) {
            uint256 j = 0;
            while (j < part.length && data[i + j] == part[j]) j++;
            if (j == part.length) return true;
        }
        return false;
    }

    /// Why the rule exists: behind the same adapter without the comparison, the right helper gives the
    /// right answers, other code at its address makes false statements read Valid, and a missing helper
    /// makes a valid proof read Invalid.
    function test_an_immutable_address_alone_is_not_enough() public {
        _assertAnswers(unpinned, target, ProofStatus.Valid, ProofStatus.Invalid);

        address t = address(new HelperCallingTarget(makeAddr("a helper that was never deployed")));
        _assertAnswers(unpinned, t, ProofStatus.Invalid, ProofStatus.Invalid);

        vm.etch(helper, type(OtherHelper).runtimeCode);
        _assertAnswers(unpinned, target, ProofStatus.Valid, ProofStatus.Valid);
    }

    /// Rationale, Helpers are pinned by code hash: a helper address in storage is not fixed by the code
    /// hash. Two copies with different helpers have the same code hash and so the same identifier, and the
    /// presenter chooses the copy. The adapter's comparison does not help: the helper it pins is intact,
    /// and the other copy calls another contract.
    function test_a_helper_address_in_storage_is_not_fixed_by_the_code_hash() public {
        address honest = address(new StorageHelperTarget(helper));
        address forged = address(new StorageHelperTarget(address(new OtherHelper())));
        assertEq(forged.codehash, honest.codehash, "same code hash");
        (bytes32 id,) = _register(pinned, honest);
        (bytes32 idOfForged,) = _register(pinned, forged);
        assertEq(idOfForged, id, "same identifier");

        _assertAnswers(pinned, honest, ProofStatus.Valid, ProofStatus.Invalid);
        _assertAnswers(pinned, forged, ProofStatus.Valid, ProofStatus.Valid);
    }

    /// An immutable address is part of the runtime code: two copies with different helpers have different
    /// code hashes, and so different identifiers. The code at the address is not fixed, which is what the
    /// adapter's comparison is for.
    function test_an_immutable_helper_address_is_fixed_by_the_code_hash() public {
        address withOther = address(new HelperCallingTarget(address(new OtherHelper())));
        assertNotEq(withOther.codehash, target.codehash, "different code hashes");
        (bytes32 id,) = _register(pinned, target);
        (bytes32 idWithOther,) = _register(pinned, withOther);
        assertNotEq(idWithOther, id, "different identifiers");
    }
}
