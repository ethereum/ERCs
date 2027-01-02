// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

/// @title Checks on an account's statement that a meeting key may act for it
library SwarmMeetingDelegation {
    uint256 internal constant CONVENE = 1;
    uint256 internal constant SPEAK = 2;
    uint256 internal constant COMPILE = 4; // records and minutes
    uint256 internal constant RESPOND = 8;
    uint256 internal constant UNDERTAKE = 16;

    bytes32 internal constant DOMAIN_TYPEHASH = keccak256("EIP712Domain(string name,string version,uint256 chainId)");
    bytes32 internal constant TYPEHASH =
        keccak256("Delegation(bytes32 key,bytes32 meetingId,uint256 acts,uint64 validUntil)");

    function digest(uint256 chainId, bytes32 key, bytes32 meetingId, uint256 acts, uint64 validUntil)
        internal
        pure
        returns (bytes32)
    {
        bytes32 domain =
            keccak256(abi.encode(DOMAIN_TYPEHASH, keccak256("Swarm Meeting Protocol"), keccak256("1"), chainId));
        return keccak256(
            abi.encodePacked("\x19\x01", domain, keccak256(abi.encode(TYPEHASH, key, meetingId, acts, validUntil)))
        );
    }

    /// @notice True if `account` signed the delegation, judged by the state of this chain in the current block.
    /// @dev The signature of the account's key counts if the account has no code, and also if it has delegated to code
    ///      (EIP-7702), because the key can still send transactions from the account and change that delegation. Every
    ///      other signature for an account with code is for the code to judge (ERC-1271), and its answer can change
    ///      from block to block. The caller compares meetingId, acts and validUntil with what it needs.
    function isSignedBy(
        address account,
        bytes32 key,
        bytes32 meetingId,
        uint256 acts,
        uint64 validUntil,
        bytes memory signature
    ) internal view returns (bool) {
        bytes32 d = digest(block.chainid, key, meetingId, acts, validUntil);
        uint256 size = account.code.length;
        if (size == 0 || (size == 23 && isCodeDelegation(account.code))) {
            if (isSignedByKey(account, d, signature)) return true;
            if (size == 0) return false;
        }
        (bool ok, bytes memory out) = account.staticcall(abi.encodeWithSelector(bytes4(0x1626ba7e), d, signature));
        return ok && out.length >= 32 && abi.decode(out, (bytes32)) == bytes32(bytes4(0x1626ba7e));
    }

    /// @notice True if `code` is that of an account that has delegated to code under EIP-7702: 0xef0100 and an address.
    /// @dev Nothing else is accepted, because an indicator with another prefix can stand for an account whose key has
    ///      lost its power.
    function isCodeDelegation(bytes memory code) internal pure returns (bool) {
        return code.length == 23 && bytes3(code) == 0xef0100;
    }

    function isSignedByKey(address account, bytes32 d, bytes memory signature) private pure returns (bool) {
        if (signature.length != 65) return false;
        bytes32 r;
        bytes32 s;
        uint8 v;
        assembly {
            r := mload(add(signature, 32))
            s := mload(add(signature, 64))
            v := byte(0, mload(add(signature, 96)))
        }
        if (uint256(s) > 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0) return false;
        address signer = ecrecover(d, v, r, s);
        return signer != address(0) && signer == account;
    }
}
