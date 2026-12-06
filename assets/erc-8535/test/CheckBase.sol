// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IProofAdapter} from "../src/IProofAdapter.sol";
import {VerifierEntry} from "../src/IVerifierRegistry.sol";
import {VerifierRegistry} from "../src/VerifierRegistry.sol";
import {Halo2EzklAdapterV4} from "../src/Halo2EzklAdapterV4.sol";
import {ProofStatus} from "../src/ProofCheck.sol";
import {MockVerifier, ProofCheckHarness} from "./mocks/Mocks.sol";

/// Shared setup: the registry, the EZKL adapter, and two mock verifiers registered behind it, a
/// solo circuit (one lane) and a K=8 circuit (eight lanes), each with ten outputs per lane.
///
/// The mocks stand in for EZKL-generated verifiers; tests on real proofs live in the reference
/// implementation's repository. Each entry's floor is sized as the ERC recommends: 1.10 times the gas
/// the adapter uses on a valid proof as the first call in a transaction, rounded up to a thousand.
/// Checks supply exactly the floor unless a test says otherwise.
abstract contract CheckBase is Test {
    uint32 internal constant OUTPUT_SIZE = 320; // 10 field elements per lane
    uint256 internal constant SOLO_WORK = 500_000; // gas a mock verifier spends before deciding
    uint256 internal constant K8_WORK = 560_000;

    bytes32 internal constant SOLO_KEY = keccak256("solo");
    bytes32 internal constant K8_KEY = keccak256("k8");

    bytes32 internal constant SOLO_VK_HASH = keccak256("mock solo verifying key");
    bytes32 internal constant K8_VK_HASH = keccak256("mock K=8 verifying key");

    VerifierRegistry internal registry;
    Halo2EzklAdapterV4 internal adapterV4;
    ProofCheckHarness internal harness;
    MockVerifier internal soloVerifier;
    MockVerifier internal k8Verifier;
    address internal SOLO;
    address internal K8;

    uint32 internal soloGas;
    uint32 internal k8Gas;
    VerifierEntry internal soloEntry;
    VerifierEntry internal k8Entry;
    bytes32 internal soloId;
    bytes32 internal k8Id;

    function setUp() public virtual {
        registry = new VerifierRegistry();
        adapterV4 = new Halo2EzklAdapterV4();
        harness = new ProofCheckHarness(registry);
        soloVerifier = new MockVerifier(SOLO_KEY, SOLO_WORK);
        k8Verifier = new MockVerifier(K8_KEY, K8_WORK);
        SOLO = address(soloVerifier);
        K8 = address(k8Verifier);

        // Everything was just touched, so these are warm calls; a first call costs 5,000 more
        // (2,500 for each cold account, EIP-2929).
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        soloGas = _sized(_validPath(address(adapterV4), SOLO, c, o, p) + 5_000);
        (c, o, p) = _k8();
        k8Gas = _sized(_validPath(address(adapterV4), K8, c, o, p) + 5_000);

        soloEntry = _entry(address(adapterV4), SOLO, 1, OUTPUT_SIZE, soloGas, SOLO_VK_HASH);
        k8Entry = _entry(address(adapterV4), K8, 8, OUTPUT_SIZE, k8Gas, K8_VK_HASH);
        soloId = registry.register(soloEntry, address(adapterV4), SOLO);
        k8Id = registry.register(k8Entry, address(adapterV4), K8);
    }

    function _sized(uint256 firstCall) internal pure returns (uint32) {
        return uint32((firstCall * 110 / 100 + 999) / 1_000 * 1_000);
    }

    /// The entry for the code at `adapter_` and `target`. The addresses themselves are not in it.
    function _entry(
        address adapter_,
        address target,
        uint32 lanes,
        uint32 outputSize,
        uint32 minVerifyGas,
        bytes32 vkHash
    ) internal view returns (VerifierEntry memory) {
        return VerifierEntry({
            lanes: lanes,
            outputSize: outputSize,
            minVerifyGas: minVerifyGas,
            adapterCodeHash: adapter_.codehash,
            targetCodeHash: target == address(0) ? bytes32(0) : target.codehash,
            vkHash: vkHash,
            emptyLane: bytes32(0)
        });
    }

    /// A statement with `lanes` lanes: commitment `i + 1` for lane `i`, and outputs that are small
    /// field elements; the proof is the one a mock with `key` accepts. Computed here, without
    /// calling the mock, so that tests can measure a first call to it.
    function _statement(bytes32 key, uint256 lanes)
        internal
        pure
        returns (bytes32[] memory commitments, bytes memory outputs, bytes memory proof)
    {
        uint256 n = lanes * OUTPUT_SIZE / 32;
        uint256[] memory instances = new uint256[](lanes + n);
        commitments = new bytes32[](lanes);
        for (uint256 i = 0; i < lanes; i++) {
            commitments[i] = bytes32(i + 1);
            instances[i] = i + 1;
        }
        outputs = new bytes(n * 32);
        for (uint256 j = 0; j < n; j++) {
            instances[lanes + j] = 1_000 + j;
            _setWord(outputs, j, 1_000 + j);
        }
        proof = abi.encode(keccak256(abi.encode(key, instances)));
    }

    function _solo() internal pure returns (bytes32[] memory, bytes memory, bytes memory) {
        return _statement(SOLO_KEY, 1);
    }

    function _k8() internal pure returns (bytes32[] memory, bytes memory, bytes memory) {
        return _statement(K8_KEY, 8);
    }

    /// Gas one adapter call uses on a valid proof; fails the test if the proof is not accepted.
    function _validPath(address a, address t, bytes32[] memory c, bytes memory o, bytes memory p)
        internal
        view
        returns (uint256 used)
    {
        uint256 word;
        (used, word) = _usedAny(a, t, c, o, p);
        assertEq(word, 1, "valid proof accepted");
    }

    /// The `vkHash` a check passes with target `t`: that of the entry that names it.
    function _vkHash(address t) internal view returns (bytes32) {
        return t == K8 ? K8_VK_HASH : SOLO_VK_HASH;
    }

    /// Gas used by one adapter call, and the word it answered.
    function _usedAny(address a, address t, bytes32[] memory c, bytes memory o, bytes memory p)
        internal
        view
        returns (uint256 used, uint256 word)
    {
        bytes memory cd = abi.encodeCall(IProofAdapter.verify, (t, _vkHash(t), OUTPUT_SIZE, c, o, p));
        uint256 before;
        uint256 afterCall;
        bool ok;
        assembly ("memory-safe") {
            mstore(0x00, 0)
            before := gas()
            ok := staticcall(2000000, a, add(cd, 0x20), mload(cd), 0x00, 0x20)
            afterCall := gas()
            word := mload(0x00)
        }
        assertTrue(ok, "answered");
        used = before - afterCall;
    }

    /// Overwrite one 32-byte word of `data`.
    function _setWord(bytes memory data, uint256 index, uint256 value) internal pure {
        assembly ("memory-safe") {
            mstore(add(add(data, 0x20), mul(index, 0x20)), value)
        }
    }

    function _word(bytes memory data, uint256 index) internal pure returns (uint256 value) {
        assembly ("memory-safe") {
            value := mload(add(add(data, 0x20), mul(index, 0x20)))
        }
    }

    /// Check through both entry points, which must agree; the common answer is returned.
    function _check(
        bytes32 id,
        VerifierEntry memory e,
        address adapter_,
        address target,
        uint256 verifyGas,
        bytes32[] memory c,
        bytes memory o,
        bytes memory p
    ) internal view returns (ProofStatus status) {
        status = harness.checkWithEntry(id, e, adapter_, target, verifyGas, c, o, p);
        _assertStatus(harness.checkById(id, adapter_, target, verifyGas, c, o, p), status);
    }

    function _assertStatus(ProofStatus actual, ProofStatus expected) internal pure {
        assertEq(uint8(actual), uint8(expected), "proof status");
    }
}
