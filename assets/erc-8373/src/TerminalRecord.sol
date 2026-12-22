// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

/// @title The `erc8373.agent_terminal.v1` record and its signed message
/// @notice Builds the record's JCS bytes from its typed members, so the enforcer recomputes the
///         content-address itself rather than taking it from the caller, and derives the
///         Terminal-record route message `SHA-256("erc8373.agent_terminal.v1" || 0x00 || C)`.
/// @dev    The record has exactly the five members the route requires, all strings: `agent_id`
///         (decimal, no leading zeros), `authority_binding` (64 lowercase hex digits), `registry`
///         (`0x` and 40 lowercase hex digits), `schema` and `subtype`. JCS sorts them in that order.
///         A subtype is limited to printable ASCII without `"` or `\`, so no member needs escaping
///         and the bytes below are the JCS form. Anything else is refused as malformed.
library TerminalRecord {
    string internal constant SCHEMA = "erc8373.agent_terminal.v1";

    error TerminalRecordMalformed();

    function jcs(address registry, uint256 agentId, string memory subtype, bytes32 authorityBinding)
        internal
        pure
        returns (bytes memory)
    {
        _checkSubtype(bytes(subtype));
        return abi.encodePacked(
            '{"agent_id":"',
            _decimal(agentId),
            '","authority_binding":"',
            _hex(abi.encodePacked(authorityBinding)),
            '","registry":"0x',
            _hex(abi.encodePacked(registry)),
            '","schema":"',
            SCHEMA,
            '","subtype":"',
            subtype,
            '"}'
        );
    }

    /// @notice The record's content-address, `sha256(JCS(record))`.
    function contentAddress(address registry, uint256 agentId, string memory subtype, bytes32 authorityBinding)
        internal
        pure
        returns (bytes32)
    {
        return sha256(jcs(registry, agentId, subtype, authorityBinding));
    }

    /// @notice The 32 bytes a terminal-record authorization signs.
    function message(bytes32 recordContentAddress) internal pure returns (bytes32) {
        return sha256(abi.encodePacked(SCHEMA, bytes1(0x00), recordContentAddress));
    }

    function _checkSubtype(bytes memory s) private pure {
        if (s.length == 0) revert TerminalRecordMalformed();
        for (uint256 i = 0; i < s.length; i++) {
            bytes1 c = s[i];
            if (c < 0x20 || c > 0x7e || c == '"' || c == "\\") revert TerminalRecordMalformed();
        }
    }

    function _decimal(uint256 v) private pure returns (bytes memory out) {
        if (v == 0) return "0";
        uint256 n;
        for (uint256 x = v; x != 0; x /= 10) n++;
        out = new bytes(n);
        for (; v != 0; v /= 10) out[--n] = bytes1(uint8(48 + v % 10));
    }

    function _hex(bytes memory b) private pure returns (bytes memory out) {
        bytes16 digits = "0123456789abcdef";
        out = new bytes(b.length * 2);
        for (uint256 i = 0; i < b.length; i++) {
            out[2 * i] = digits[uint8(b[i]) >> 4];
            out[2 * i + 1] = digits[uint8(b[i]) & 0x0f];
        }
    }
}
