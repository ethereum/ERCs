// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

/// Winternitz one-time signatures over keccak256 (reference implementation): the hash-based scheme inside
/// XMSS/LMS (NIST SP 800-208). Its security rests only on keccak256, which quantum computers are not known to break
/// (Grover's search leaves ~128-bit security on a 256-bit hash).
///
/// Parameters: n = 32 bytes, w = 16. A 32-byte message digest is read as 64 base-16 digits (high nibble first); the
/// checksum sum(15 - d) (at most 960) adds 3 more digits, so a signature is 67 chain values (2,144 bytes).
///
/// The chain step is a tweakable hash: step s of chain j under context `ctx` is
///   keccak256(ctx || uint8(j) || uint8(s) || x)            (32 + 1 + 1 + 32 = 66 bytes)
/// where `ctx` names one key (the vault, its owner and the key's index), so no two positions in any key ever share a
/// hash input: a forger can't reuse work across chains, steps or keys.
///   secret chain start: anything 32 bytes (the signer derives it from its phrase; the contract never sees it)
///   public chain end   pk[j] = step 0..14 applied to sk[j]
///   signature          sig[j] = steps 0..d_j-1 applied to sk[j]
///   public key hash    keccak256(pk[0] || ... || pk[66])
/// Verifying finishes every chain from sig[j] (steps d_j..14) and hashes the ends: the result equals the stored
/// public key hash only for a genuine signature of that exact message.
///
/// A key signs ONE message. Signing two different messages with the same key leaks enough to forge, so the vault burns
/// each key the moment it is used and moves to the next one, committed in the same signature.
/// Signers must match this byte for byte: see wots-vectors.json beside this file.
library Wots {
    uint256 internal constant LEN = 67;
    uint256 internal constant W1 = 15;   // w - 1: the last step index + 1

    error BadSignatureLength();

    /// The 67 base-16 digits of `m` plus its checksum, packed one per byte (index j = digit j).
    function digits(bytes32 m) internal pure returns (uint8[LEN] memory d) {
        uint256 v = uint256(m);
        uint256 csum;
        for (uint256 j; j < 64; ++j) {
            uint8 x = uint8((v >> (252 - 4 * j)) & 0xf);
            d[j] = x;
            csum += W1 - x;
        }
        d[64] = uint8((csum >> 8) & 0xf);
        d[65] = uint8((csum >> 4) & 0xf);
        d[66] = uint8(csum & 0xf);
    }

    /// The public key hash a signature `sig` of message `m` under context `ctx` points to. Equal to the stored key
    /// hash only if the signature is genuine.
    function publicKeyHash(bytes32 ctx, bytes32 m, bytes32[] calldata sig) internal pure returns (bytes32 h) {
        if (sig.length != LEN) revert BadSignatureLength();
        uint8[LEN] memory d = digits(m);
        bytes memory ends = new bytes(LEN * 32);
        assembly ("memory-safe") {
            // a fixed 66-byte scratch area at the free pointer: ctx | j | s | x (nothing else is allocated meanwhile)
            let buf := mload(0x40)
            mstore(buf, ctx)
            for { let j := 0 } lt(j, LEN) { j := add(j, 1) } {
                let x := calldataload(add(sig.offset, mul(j, 32)))
                mstore8(add(buf, 32), j)
                for { let s := mload(add(d, mul(j, 32))) } lt(s, W1) { s := add(s, 1) } {
                    mstore8(add(buf, 33), s)
                    mstore(add(buf, 34), x)
                    x := keccak256(buf, 66)
                }
                mstore(add(add(ends, 32), mul(j, 32)), x)
            }
        }
        h = keccak256(ends);
    }
}
