// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {IProofAdapter} from "../../src/IProofAdapter.sol";
import {IVerifierRegistry, VerifierEntry} from "../../src/IVerifierRegistry.sol";
import {ProofCheck, ProofStatus} from "../../src/ProofCheck.sol";

// ── Stand-ins for a system-specific verifier contract ("target") ────────────────────────────────
// Each answers every call the same way, whatever the calldata.

contract AcceptAllTarget {
    fallback() external {
        assembly {
            mstore(0, 1)
            return(0, 0x20)
        }
    }
}

contract RejectAllTarget {
    fallback() external {
        assembly {
            mstore(0, 0)
            return(0, 0x20)
        }
    }
}

contract RevertingTarget {
    fallback() external {
        assembly {
            revert(0, 0)
        }
    }
}

/// Reverts, and the revert data is a 32-byte 1.
contract RevertsWithTrueTarget {
    fallback() external {
        assembly {
            mstore(0, 1)
            revert(0, 0x20)
        }
    }
}

/// Consumes all the gas it is given.
contract GasBurnerTarget {
    fallback() external {
        assembly {
            invalid()
        }
    }
}

contract ReturnsTwoTarget {
    fallback() external {
        assembly {
            mstore(0, 2)
            return(0, 0x20)
        }
    }
}

/// Returns 64 bytes; the first word is 1.
contract ReturnsTwoWordsTarget {
    fallback() external {
        assembly {
            mstore(0, 1)
            mstore(0x20, 1)
            return(0, 0x40)
        }
    }
}

contract ReturnsNothingTarget {
    fallback() external {
        assembly {
            return(0, 0)
        }
    }
}

/// Accepts exactly one calldata, identified by its hash.
contract ExactCalldataTarget {
    bytes32 public expected;

    function expect(bytes32 calldataHash) external {
        expected = calldataHash;
    }

    fallback(bytes calldata data) external returns (bytes memory) {
        return abi.encode(keccak256(data) == expected);
    }
}

/// Accepts the proof whose first word is in its storage. A target must not read state; this one shows
/// why.
contract StatefulTarget {
    bytes32 private key;

    constructor(bytes32 key_) {
        key = key_;
    }

    function verifyProof(bytes calldata proof, uint256[] calldata) external view returns (bool) {
        return bytes32(proof) == key;
    }
}

// ── Stand-ins for an adapter ────────────────────────────────────────────────────────────────────

bytes32 constant TEST_PROOF_SYSTEM = keccak256("test/constant");

contract AlwaysTrueAdapter is IProofAdapter {
    function verify(address, bytes32, uint32, bytes32[] calldata, bytes calldata, bytes calldata)
        external
        pure
        returns (bool)
    {
        return true;
    }

    function proofSystem() external pure returns (bytes32) {
        return TEST_PROOF_SYSTEM;
    }
}

contract AlwaysFalseAdapter is IProofAdapter {
    function verify(address, bytes32, uint32, bytes32[] calldata, bytes calldata, bytes calldata)
        external
        pure
        returns (bool)
    {
        return false;
    }

    function proofSystem() external pure returns (bytes32) {
        return TEST_PROOF_SYSTEM;
    }
}

/// Adapters below answer `proofSystem()` properly, so they can be registered, and answer every
/// other call, `verify` included, from their fallback.
abstract contract RawAdapter {
    function proofSystem() external pure returns (bytes32) {
        return TEST_PROOF_SYSTEM;
    }
}

contract RevertingAdapter is RawAdapter {
    fallback() external {
        assembly {
            revert(0, 0)
        }
    }
}

contract RevertsWithTrueAdapter is RawAdapter {
    fallback() external {
        assembly {
            mstore(0, 1)
            revert(0, 0x20)
        }
    }
}

contract GasBurnerAdapter is RawAdapter {
    fallback() external {
        assembly {
            invalid()
        }
    }
}

contract ReturnsTwoAdapter is RawAdapter {
    fallback() external {
        assembly {
            mstore(0, 2)
            return(0, 0x20)
        }
    }
}

contract ReturnsTwoWordsAdapter is RawAdapter {
    fallback() external {
        assembly {
            mstore(0, 1)
            mstore(0x20, 1)
            return(0, 0x40)
        }
    }
}

contract ReturnsNothingAdapter is RawAdapter {
    fallback() external {
        assembly {
            return(0, 0)
        }
    }
}

/// Answers every call, `proofSystem()` included, with 1 if it had at least `threshold` gas left
/// when it looked, and 0 otherwise. It has no functions, so every call takes the same path to
/// that look. Used to observe how much gas a caller really hands over.
contract GasGaugeAdapter {
    uint256 private immutable threshold;

    constructor(uint256 threshold_) {
        threshold = threshold_;
    }

    fallback() external {
        uint256 t = threshold;
        assembly {
            mstore(0, iszero(lt(gas(), t)))
            return(0, 0x20)
        }
    }
}

// ── A stand-in for a generated Halo2 verifier ───────────────────────────────────────────────────

/// Has the interface of an EZKL-generated verifier, `verifyProof(bytes proof, uint256[] instances)`,
/// and fails the way one does: it rejects by reverting with no data. A proof is valid if and only
/// if it is the single word `keccak256(abi.encode(key, instances))`, so a proof made for one mock
/// does not verify on another. A proof of the wrong length is rejected at once (an early
/// rejection); any other call first spends `work` gas, as a real verifier spends most of its gas
/// before its final pairing, so a wrong statement is rejected late.
contract MockVerifier {
    bytes32 public immutable key;
    uint256 public immutable work;

    constructor(bytes32 key_, uint256 work_) {
        key = key_;
        work = work_;
    }

    function verifyProof(bytes calldata proof, uint256[] calldata instances) external view returns (bool) {
        if (proof.length != 32) _reject();
        uint256 start = gasleft();
        while (start - gasleft() < work) {}
        if (bytes32(proof) != keccak256(abi.encode(key, instances))) _reject();
        return true;
    }

    function _reject() private pure {
        assembly {
            revert(0, 0)
        }
    }
}

/// An adapter that does not follow the Adapter section's revert recommendation: it calls its
/// target with all its gas and answers `false` whenever the target did not return exactly a 32-byte
/// `1`, even when the target ran out of gas. Only the check's step 6 stands between its exhaustion
/// and `Invalid`.
contract AnswersFalseAdapter is IProofAdapter {
    function verify(
        address target,
        bytes32,
        uint32,
        bytes32[] calldata commitments,
        bytes calldata outputs,
        bytes calldata proof
    ) external view returns (bool ok) {
        uint256 n = outputs.length / 32;
        uint256[] memory instances = new uint256[](commitments.length + n);
        for (uint256 i = 0; i < commitments.length; i++) {
            instances[i] = uint256(commitments[i]);
        }
        for (uint256 j = 0; j < n; j++) {
            instances[commitments.length + j] = uint256(bytes32(outputs[j * 32:j * 32 + 32]));
        }
        (bool success, bytes memory ret) =
            target.staticcall(abi.encodeWithSignature("verifyProof(bytes,uint256[])", proof, instances));
        ok = success && ret.length == 32 && abi.decode(ret, (uint256)) == 1;
    }

    function proofSystem() external pure returns (bytes32) {
        return TEST_PROOF_SYSTEM;
    }
}

// ── The library under test, made callable ───────────────────────────────────────────────────────

contract ProofCheckHarness {
    IVerifierRegistry public immutable registry;

    constructor(IVerifierRegistry registry_) {
        registry = registry_;
    }

    function checkWithEntry(
        bytes32 verifierId,
        VerifierEntry calldata e,
        address adapter,
        address target,
        uint256 verifyGas,
        bytes32[] calldata commitments,
        bytes calldata outputs,
        bytes calldata proof
    ) external view returns (ProofStatus) {
        return ProofCheck.check(registry, verifierId, e, adapter, target, verifyGas, commitments, outputs, proof);
    }

    function checkById(
        bytes32 verifierId,
        address adapter,
        address target,
        uint256 verifyGas,
        bytes32[] calldata commitments,
        bytes calldata outputs,
        bytes calldata proof
    ) external view returns (ProofStatus) {
        return ProofCheck.check(registry, verifierId, adapter, target, verifyGas, commitments, outputs, proof);
    }
}

/// Answers whether the first word of the proof equals the `vkHash` it was given, so a test can see
/// which `vkHash` the check passed.
contract VkHashEchoAdapter is IProofAdapter {
    function verify(address, bytes32 vkHash, uint32, bytes32[] calldata, bytes calldata, bytes calldata proof)
        external
        pure
        returns (bool)
    {
        return proof.length >= 32 && bytes32(proof[:32]) == vkHash;
    }

    function proofSystem() external pure returns (bytes32) {
        return TEST_PROOF_SYSTEM;
    }
}
