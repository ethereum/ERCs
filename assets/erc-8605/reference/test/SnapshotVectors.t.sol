// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";

/// @dev Test vector for the Agent Handover snapshot. The expected values were computed with `cast keccak` / `cast abi-encode`
///      from the formulas in the draft, not with this contract's code. An implementation in any language must reproduce them.
///      Inputs: chainid 4663, sale 0x1111..1111, agentId 7, control token 0x2222..2222 id 99, controller 0x3333..3333,
///      ERC-8004 token owner 0x4444..4444, bindingHash 0x..ab, epoch 2, operatorChanges 3, agent wallet 0x4444..4444,
///      tokenURI returns the ABI-encoded string "ipfs://good", one listed key "k" whose getMetadata returns the ABI-encoded bytes 0xdeadbeef,
///      markets [0x1111..1111, 0x2222..2222] reporting 0 and 1 open jobs, listing (seller 0x3333..3333, token 0x2222..2222,
///      price 1000000, expiresAt 1800086400, onlyBuyer 0).
contract SnapshotVectorsTest is Test {
    address constant A = 0x1111111111111111111111111111111111111111;
    address constant B = 0x2222222222222222222222222222222222222222;
    address constant C = 0x3333333333333333333333333333333333333333;
    address constant D = 0x4444444444444444444444444444444444444444;

    function test_snapshot_vector() public pure {
        bytes32 who = keccak256(abi.encode(uint256(4663), A, uint256(7), B, uint256(99), C, D, bytes32(uint256(0xab))));
        bytes32 uri = keccak256(abi.encode("ipfs://good"));
        bytes32 mv = keccak256(abi.encode(hex"deadbeef"));
        bytes32 meta = keccak256(abi.encode(bytes32(0), "k", mv));
        bytes32 state = keccak256(abi.encode(uint256(2), uint256(3), D, uri, meta));
        address[] memory ms = new address[](2); ms[0] = A; ms[1] = B;
        uint256[] memory open = new uint256[](2); open[1] = 1;
        uint256[] memory det = new uint256[](2); det[0] = 2;
        bytes32 work = keccak256(abi.encode(ms, open, det));
        bytes32 listing = keccak256(abi.encode(C, B, uint256(1_000_000), uint64(1_800_086_400), address(0)));
        assertEq(who, 0x6dcf85fcb29c2e1d37f7324ffd4fadf5f2483445a7ef1acf948bcacde13da4d4); assertEq(uri, 0xd2392feace0f736f9b1e50039fbbb61b73d09207532571e310ff0d7c46a77138); assertEq(meta, 0x0712bd3931624a4c6bd6fc6d6cf050f78fbae50fa72b62e5264fe87d0c118992); assertEq(state, 0x3d405c89dbb5ec2c712a50779b195527809f430e38709574352a116f7dcf36f9); assertEq(listing, 0x807d9c4091b896e03122529406b298c7834027480acbe0f071dd2a71e1d8690f);
        assertEq(work, 0xf0e96f39232bb2c4b79653a9ac9b9d34c03fda20c820e59a1133b9ed02d2043d);
        assertEq(keccak256(abi.encode(who, state, work, listing)), 0x2e929af8b33d7ec3e83b7966bae6db1635b0517292dba499e53c066389a3f3a4);
    }
}
