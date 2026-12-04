// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {VerifierEntry} from "../src/IVerifierRegistry.sol";
import {VerifierRegistry} from "../src/VerifierRegistry.sol";
import {Halo2EzklAdapterV2} from "../src/Halo2EzklAdapterV2.sol";

/// The two reference entries of the ERC's Test Cases, as test vectors for `computeId`.
///
/// The adapter's code hash is that of `Halo2EzklAdapterV2` compiled with this folder's
/// `foundry.toml`; the compiler settings are part of the vector. The verifiers are EZKL-generated
/// and live in the reference implementation's repository; here they appear only as the code
/// hashes and verifying-key hashes the entries declare.
contract ReferenceIdsTest is Test {
    bytes32 internal constant PROOF_SYSTEM = keccak256("halo2-kzg-bn254/ezkl");

    // keccak256 of each verifier's runtime bytecode, and of each circuit's verifying-key file.
    bytes32 internal constant SOLO_TARGET_CODE_HASH = 0x8cd0b80f6b67e187a9ee98478fdd1278b8e1b666d666d442920aaf911f485f49;
    bytes32 internal constant K8_TARGET_CODE_HASH = 0x471c8109f1a03375b17ae6afd421f5857346edf92bf37fce1c7b90a3e02d7ef1;
    bytes32 internal constant SOLO_VK_HASH = 0x13cff0426abe00c941934bdd6bb7757f2e703fb9f6862bf08a783eeca08b4ff2;
    bytes32 internal constant K8_VK_HASH = 0xdd03fb0c69e96cc02cbcc6bed8ef51665f934c01cddaf2a855bd1c7fce94675f;

    bytes32 internal constant SOLO_ID = 0x660e857f27694c13851bfd3b8558b8a8e7e76d5fc48b3b31f60f8fa3f086c1e1;
    bytes32 internal constant K8_ID = 0x81e1e6281df75ff6da92568a8f6448aa11150fed22cbf5396465a764cc83c286;

    function _entry(uint32 lanes, uint32 verifyGas, bytes32 adapterCodeHash, bytes32 targetCodeHash, bytes32 vkHash)
        internal
        pure
        returns (VerifierEntry memory)
    {
        return VerifierEntry({
            adapter: address(0),
            lanes: lanes,
            outputSize: 320,
            verifyGas: verifyGas,
            target: address(0),
            adapterCodeHash: adapterCodeHash,
            targetCodeHash: targetCodeHash,
            vkHash: vkHash,
            emptyLane: bytes32(0)
        });
    }

    function test_reference_ids() public {
        VerifierRegistry registry = new VerifierRegistry();
        Halo2EzklAdapterV2 adapter = new Halo2EzklAdapterV2();
        assertEq(adapter.proofSystem(), PROOF_SYSTEM);
        bytes32 adapterCodeHash = address(adapter).codehash;

        assertEq(
            registry.computeId(PROOF_SYSTEM, _entry(1, 645_000, adapterCodeHash, SOLO_TARGET_CODE_HASH, SOLO_VK_HASH)),
            SOLO_ID,
            "solo"
        );
        assertEq(
            registry.computeId(PROOF_SYSTEM, _entry(8, 712_000, adapterCodeHash, K8_TARGET_CODE_HASH, K8_VK_HASH)),
            K8_ID,
            "K=8"
        );
    }
}
