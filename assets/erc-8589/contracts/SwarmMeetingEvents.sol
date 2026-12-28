// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

/// @title Checks on signed meeting events
/// @notice Reads the serialized form of an event, checks its BIP-340 signature, finds a tag in it and checks that a
///         Record lists it. A contract can use these functions to check a statement itself instead of relying on
///         whoever reported it.
library SwarmMeetingEvents {
    error MalformedEvent();

    enum Position {
        SUPPORT,
        NO_OBJECTION,
        OPPOSE,
        ABSTAIN,
        WITHDRAW
    }

    struct Header {
        bytes32 id; // SHA-256 of the serialized event
        bytes32 key; // public key of the signer
        uint64 createdAt; // as written by the signer
        uint32 kind;
        uint256 tagsAt; // position of the opening bracket of the tag list
    }

    uint256 private constant P = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2F;
    uint256 private constant N = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141;
    // SHA-256 of "BIP0340/challenge"
    bytes32 private constant CHALLENGE = 0x7bb52d7a9fef58323eb1bf7a407db382d2f3f2d81bb1224f49fe518f6d48d37c;

    /// @notice Reads `[0,"<key>",<created_at>,<kind>,[` from the front of a serialized event.
    function header(bytes calldata e) internal pure returns (Header memory h) {
        if (e.length < 80 || bytes4(e[0:4]) != '[0,"' || bytes2(e[68:70]) != '",') revert MalformedEvent();
        h.key = hex32(e, 4);
        uint256 at;
        uint256 value;
        (value, at) = number(e, 70);
        if (value > type(uint64).max) revert MalformedEvent();
        h.createdAt = uint64(value);
        (value, at) = number(e, at);
        if (value > 65535 || at >= e.length || e[at] != "[") revert MalformedEvent();
        h.kind = uint32(value);
        h.tagsAt = at;
        h.id = sha256(e);
    }

    /// @notice Reads 64 lowercase hexadecimal digits.
    function hex32(bytes calldata e, uint256 at) internal pure returns (bytes32) {
        if (at + 64 > e.length) revert MalformedEvent();
        uint256 v;
        for (uint256 i = at; i < at + 64; ++i) {
            uint256 c = uint8(e[i]);
            if (c >= 0x30 && c <= 0x39) c -= 0x30;
            else if (c >= 0x61 && c <= 0x66) c -= 0x57;
            else revert MalformedEvent();
            v = (v << 4) | c;
        }
        return bytes32(v);
    }

    /// @dev Reads a decimal number that ends with a comma; returns the position after the comma.
    function number(bytes calldata e, uint256 at) private pure returns (uint256 value, uint256 next) {
        uint256 i = at;
        while (i < e.length && e[i] != ",") {
            uint256 c = uint8(e[i]);
            if (c < 0x30 || c > 0x39 || i - at >= 20) revert MalformedEvent();
            value = value * 10 + (c - 0x30);
            ++i;
        }
        if (i == at || i >= e.length || (e[at] == "0" && i > at + 1)) revert MalformedEvent();
        next = i + 1;
    }

    /// @notice True if `tag` stands at `offset` in the tag list of the event.
    /// @dev `tag` is one complete serialized tag, for example `["rule","two-seats"]`. Inside a JSON string every
    ///      quotation mark is preceded by a backslash, and the one that ends a string is followed by a comma or a
    ///      bracket. Bytes that begin with `["` and a letter and match here are therefore a tag; they cannot be part
    ///      of the content or of a tag value. The caller has to make sure that `tag` is one tag: never build it from
    ///      text that somebody else supplies. See positionTag.
    function hasTag(bytes calldata e, uint256 tagsAt, uint256 offset, bytes memory tag) internal pure returns (bool) {
        if (tag.length < 5 || tag[0] != "[" || tag[1] != '"' || tag[tag.length - 1] != "]") return false;
        bytes1 letter = tag[2] | 0x20;
        if (letter < "a" || letter > "z") return false;
        if (offset <= tagsAt || offset + tag.length > e.length) return false;
        return keccak256(e[offset:offset + tag.length]) == keccak256(tag);
    }

    /// @notice The tag by which a Response takes a position on an item version in a scope.
    function positionTag(bytes32 item, Position position, bytes32 scope) internal pure returns (bytes memory) {
        string memory name = position == Position.SUPPORT
            ? "support"
            : position == Position.NO_OBJECTION
                ? "no-objection"
                : position == Position.OPPOSE ? "oppose" : position == Position.ABSTAIN ? "abstain" : "withdraw";
        return abi.encodePacked('["stance","', toHex(item, 32), '","', name, '","', toHex(scope, 32), '"]');
    }

    /// @notice The first `length` bytes of `value` in lowercase hexadecimal digits.
    function toHex(bytes32 value, uint256 length) internal pure returns (bytes memory out) {
        bytes16 digits = "0123456789abcdef";
        out = new bytes(2 * length);
        for (uint256 i = 0; i < length; ++i) {
            out[2 * i] = digits[uint8(value[i]) >> 4];
            out[2 * i + 1] = digits[uint8(value[i]) & 15];
        }
    }

    /// @notice `value` in decimal digits.
    function toDecimal(uint256 value) internal pure returns (bytes memory out) {
        uint256 digits = 1;
        for (uint256 x = value; x >= 10; x /= 10) ++digits;
        out = new bytes(digits);
        while (digits > 0) {
            out[--digits] = bytes1(uint8(48 + value % 10));
            value /= 10;
        }
    }

    /// @notice BIP-340 verification of the signature (r, s) by `key` over `id`.
    /// @dev Uses ecrecover to compute s*G - e*P and compares the result with the point that r stands for. Returns
    ///      false for the negligible share of keys whose x coordinate is not below the group order.
    function isSigned(bytes32 key, bytes32 id, bytes32 r, bytes32 s) internal view returns (bool) {
        uint256 px = uint256(key);
        uint256 rx = uint256(r);
        if (px == 0 || px >= N || rx == 0 || rx >= P || s == 0 || uint256(s) >= N) return false;
        uint256 c = addmod(mulmod(mulmod(rx, rx, P), rx, P), 7, P);
        uint256 y = squareRoot(c);
        if (mulmod(y, y, P) != c) return false;
        if (y & 1 == 1) y = P - y;
        uint256 e = uint256(sha256(abi.encodePacked(CHALLENGE, CHALLENGE, r, key, id))) % N;
        if (e == 0) return false;
        address q = ecrecover(
            bytes32(N - mulmod(uint256(s), px, N)), 27, key, bytes32(N - mulmod(e, px, N))
        );
        return q != address(0) && q == address(uint160(uint256(keccak256(abi.encode(rx, y)))));
    }

    function squareRoot(uint256 a) private view returns (uint256 y) {
        (bool ok, bytes memory out) = address(5).staticcall(
            abi.encode(32, 32, 32, a, 0x3FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFBFFFFF0C, P)
        );
        if (ok && out.length == 32) y = abi.decode(out, (uint256));
    }

    /// @notice Checks an inclusion proof of RFC 9162 with SHA-256.
    function isListed(bytes32 root, bytes memory leaf, uint256 index, uint256 size, bytes32[] calldata proof)
        internal
        pure
        returns (bool)
    {
        if (index >= size) return false;
        uint256 last = size - 1;
        bytes32 h = sha256(abi.encodePacked(bytes1(0x00), leaf));
        for (uint256 i = 0; i < proof.length; ++i) {
            if (last == 0) return false;
            if (index & 1 == 1 || index == last) {
                h = sha256(abi.encodePacked(bytes1(0x01), proof[i], h));
                while (index & 1 == 0 && index != 0) {
                    index >>= 1;
                    last >>= 1;
                }
            } else {
                h = sha256(abi.encodePacked(bytes1(0x01), h, proof[i]));
            }
            index >>= 1;
            last >>= 1;
        }
        return last == 0 && h == root;
    }
}
