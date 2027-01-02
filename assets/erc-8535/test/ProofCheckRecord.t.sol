// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Vm} from "forge-std/Vm.sol";
import {CheckBase} from "./CheckBase.sol";
import {IProofCheckRecord} from "../src/IProofCheckRecord.sol";
import {ProofCheckRecord} from "../src/ProofCheckRecord.sol";
import {ProofCheck, ProofStatus} from "../src/ProofCheck.sol";
import {AcceptAllTarget} from "./mocks/Mocks.sol";

contract ProofCheckRecordTest is CheckBase {
    ProofCheckRecord internal record;

    function setUp() public override {
        super.setUp();
        record = new ProofCheckRecord(registry);
    }

    function _key(bytes32 id, bytes32 commitment, bytes memory output, bytes memory proof)
        internal
        pure
        returns (bytes32)
    {
        return keccak256(abi.encode(id, commitment, keccak256(abi.encode(output, proof))));
    }

    function test_key_is_the_specified_hash() public view {
        bytes32 proofHash = keccak256(abi.encode(bytes("output"), bytes("proof")));
        assertEq(
            record.recordKey(soloId, bytes32(uint256(7)), proofHash),
            keccak256(abi.encode(soloId, bytes32(uint256(7)), proofHash))
        );
        assertEq(address(record.registry()), address(registry));
    }

    function test_records_valid_and_invalid_and_emits_the_output() public {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        bytes32 key = _key(soloId, c[0], o, p);
        vm.expectEmit(true, true, true, true, address(record));
        emit IProofCheckRecord.CheckRecorded(key, soloId, c[0], keccak256(abi.encode(o, p)), true, o);
        _assertStatus(record.recordCheck(soloId, address(adapterV4), SOLO, soloGas, c[0], o, p), ProofStatus.Valid);
        _assertStatus(record.recorded(key), ProofStatus.Valid);

        bytes memory wrong = bytes.concat(o);
        _setWord(wrong, 0, _word(wrong, 0) + 1);
        bytes32 wrongKey = _key(soloId, c[0], wrong, p);
        vm.expectEmit(true, true, true, true, address(record));
        emit IProofCheckRecord.CheckRecorded(wrongKey, soloId, c[0], keccak256(abi.encode(wrong, p)), false, wrong);
        _assertStatus(
            record.recordCheck(soloId, address(adapterV4), SOLO, soloGas, c[0], wrong, p), ProofStatus.Invalid
        );
        _assertStatus(record.recorded(wrongKey), ProofStatus.Invalid);
    }

    /// A relayer that has only the log can rebuild the key, read the record under it, and check
    /// that the output it was given is the one recorded.
    function test_the_key_can_be_rebuilt_from_the_log_alone() public {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        bytes memory wrong = bytes.concat(o);
        _setWord(wrong, 0, _word(wrong, 0) + 1);
        vm.recordLogs();
        record.recordCheck(soloId, address(adapterV4), SOLO, soloGas, c[0], o, p);
        record.recordCheck(soloId, address(adapterV4), SOLO, soloGas, c[0], wrong, p);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 2, "two records");
        for (uint256 i; i < 2; ++i) {
            Vm.Log memory l = logs[i];
            assertEq(l.emitter, address(record));
            assertEq(l.topics[0], IProofCheckRecord.CheckRecorded.selector);
            (bytes32 proofHash, bool valid, bytes memory output) = abi.decode(l.data, (bytes32, bool, bytes));
            // The key from the log alone: verifierId and inputCommitment from the topics, proofHash from the data.
            bytes32 rebuilt = record.recordKey(l.topics[2], l.topics[3], proofHash);
            assertEq(rebuilt, l.topics[1], "the log rebuilds its key");
            _assertStatus(record.recorded(rebuilt), valid ? ProofStatus.Valid : ProofStatus.Invalid);
            assertEq(proofHash, keccak256(abi.encode(output, p)), "the logged output is the recorded one");
        }
    }

    /// No record reads Unverifiable, the storage default, never Invalid. An unknown verifier
    /// records nothing.
    function test_an_unrecorded_key_is_unverifiable_never_invalid() public {
        _assertStatus(record.recorded(keccak256("never recorded")), ProofStatus.Unverifiable);

        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        bytes32 unknown = keccak256("unknown verifier");
        vm.recordLogs();
        _assertStatus(
            record.recordCheck(unknown, address(adapterV4), SOLO, soloGas, c[0], o, p), ProofStatus.Unverifiable
        );
        assertEq(vm.getRecordedLogs().length, 0, "nothing emitted");
        _assertStatus(record.recorded(_key(unknown, c[0], o, p)), ProofStatus.Unverifiable);
    }

    /// A check that cannot run stores nothing, so the same bytes can be presented again and
    /// recorded once they can be checked.
    function test_a_proof_can_be_presented_again_after_unverifiable() public {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        bytes32 key = _key(soloId, c[0], o, p);
        bytes memory code = SOLO.code;

        vm.etch(SOLO, address(new AcceptAllTarget()).code); // not the registered code
        vm.recordLogs();
        _assertStatus(
            record.recordCheck(soloId, address(adapterV4), SOLO, soloGas, c[0], o, p), ProofStatus.Unverifiable
        );
        assertEq(vm.getRecordedLogs().length, 0, "nothing emitted");
        _assertStatus(record.recorded(key), ProofStatus.Unverifiable);

        vm.etch(SOLO, code);
        _assertStatus(record.recordCheck(soloId, address(adapterV4), SOLO, soloGas, c[0], o, p), ProofStatus.Valid);
        _assertStatus(record.recorded(key), ProofStatus.Valid);
    }

    /// The commitment is part of the key: a valid record for one commitment says nothing about
    /// another, even with the same output and proof.
    function test_a_valid_record_for_another_commitment_has_another_key() public {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        _assertStatus(record.recordCheck(soloId, address(adapterV4), SOLO, soloGas, c[0], o, p), ProofStatus.Valid);
        bytes32 other = bytes32(uint256(c[0]) + 1);
        _assertStatus(record.recorded(_key(soloId, other, o, p)), ProofStatus.Unverifiable);
        _assertStatus(record.recordCheck(soloId, address(adapterV4), SOLO, soloGas, other, o, p), ProofStatus.Invalid);
        _assertStatus(record.recorded(_key(soloId, c[0], o, p)), ProofStatus.Valid);
    }

    /// Once recorded, a result is answered from storage, whatever the check would say now.
    function test_a_record_never_changes() public {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        bytes memory wrong = bytes.concat(o);
        _setWord(wrong, 0, _word(wrong, 0) + 1);
        _assertStatus(record.recordCheck(soloId, address(adapterV4), SOLO, soloGas, c[0], o, p), ProofStatus.Valid);
        _assertStatus(
            record.recordCheck(soloId, address(adapterV4), SOLO, soloGas, c[0], wrong, p), ProofStatus.Invalid
        );

        // The verifier now accepts everything, and the check would be Unverifiable anyway.
        vm.etch(SOLO, address(new AcceptAllTarget()).code);
        vm.recordLogs();
        _assertStatus(record.recordCheck(soloId, address(adapterV4), SOLO, soloGas, c[0], o, p), ProofStatus.Valid);
        _assertStatus(
            record.recordCheck(soloId, address(adapterV4), SOLO, soloGas, c[0], wrong, p), ProofStatus.Invalid
        );
        assertEq(vm.getRecordedLogs().length, 0, "answered from storage");
    }

    /// The copies and the gas are not in the key. A poor choice of either stores nothing and reverts or
    /// gives Unverifiable, and somebody else can record the same bytes with a good one.
    function test_the_choice_of_copies_and_gas_cannot_spoil_a_record() public {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _solo();
        bytes32 key = _key(soloId, c[0], o, p);
        address a = address(adapterV4);

        _assertStatus(record.recordCheck(soloId, a, K8, soloGas, c[0], o, p), ProofStatus.Unverifiable);
        _assertStatus(record.recordCheck(soloId, a, address(0), soloGas, c[0], o, p), ProofStatus.Unverifiable);
        vm.expectRevert(
            abi.encodeWithSelector(ProofCheck.GasBelowMinimum.selector, uint256(soloGas), uint256(soloGas) - 1)
        );
        record.recordCheck(soloId, a, SOLO, uint256(soloGas) - 1, c[0], o, p);
        _assertStatus(record.recorded(key), ProofStatus.Unverifiable);

        address otherCopy = makeAddr("second copy of the solo verifier");
        vm.etch(otherCopy, SOLO.code);
        _assertStatus(record.recordCheck(soloId, a, otherCopy, 2 * uint256(soloGas), c[0], o, p), ProofStatus.Valid);
        _assertStatus(record.recorded(key), ProofStatus.Valid);
        // Answered from storage, whatever the caller names now.
        _assertStatus(record.recordCheck(soloId, address(0), address(0), 0, c[0], o, p), ProofStatus.Valid);
    }

    /// The record checks one lane. A verifier with more lanes does not fit and is Invalid.
    function test_an_entry_with_more_than_one_lane_is_invalid() public {
        (bytes32[] memory c, bytes memory o, bytes memory p) = _k8();
        bytes memory firstLane = new bytes(OUTPUT_SIZE);
        for (uint256 j = 0; j < OUTPUT_SIZE / 32; j++) {
            _setWord(firstLane, j, _word(o, j));
        }
        _assertStatus(record.recordCheck(k8Id, address(adapterV4), K8, k8Gas, c[0], firstLane, p), ProofStatus.Invalid);
    }
}
