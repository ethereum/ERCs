// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

/// @title ATB Merkle
/// @notice The commitment used for journal, trial balance and quantity roots (Section 11):
///         leaves in the order the specification fixes, pairs hashed as keccak256(min || max),
///         an odd node promoted unchanged to the next level, the empty list committing to zero.
library ATBMerkle {
    function root(bytes32[] memory leaves) internal pure returns (bytes32) {
        uint256 n = leaves.length;
        if (n == 0) return bytes32(0);
        while (n > 1) {
            uint256 m = (n + 1) / 2;
            for (uint256 i = 0; i < m; i++) {
                uint256 l = 2 * i;
                uint256 r = l + 1;
                if (r < n) {
                    leaves[i] = pair(leaves[l], leaves[r]);
                } else {
                    leaves[i] = leaves[l];
                }
            }
            n = m;
        }
        return leaves[0];
    }

    function pair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a));
    }

    /// @notice Verifies an inclusion proof produced for `root` by the same construction.
    function verify(bytes32[] memory proof, bytes32 expected, bytes32 leaf) internal pure returns (bool) {
        bytes32 h = leaf;
        for (uint256 i = 0; i < proof.length; i++) {
            h = pair(h, proof[i]);
        }
        return h == expected;
    }
}
