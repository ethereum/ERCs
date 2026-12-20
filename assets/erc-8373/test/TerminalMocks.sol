// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {IPQAnchorRegistry, IPQCompanionVerifier} from "../src/IPQKeyBindingConsumer.sol";

/// @notice A substrate replaying the anchor times a vector gives, and nothing else.
contract TerminalSubstrate is IPQAnchorRegistry {
    mapping(bytes32 => uint64) private _t;
    mapping(bytes32 => address) private _by;

    function anchor(bytes32 ca, uint64 t, address by) external {
        _t[ca] = t;
        _by[ca] = by;
    }

    function anchorTimeOf(bytes32 ca) external view returns (uint64) {
        return _t[ca];
    }

    function anchoredBy(bytes32 ca) external view returns (address) {
        return _by[ca];
    }
}

/// @notice A stand-in PQ verifier that still binds the message and the key: a "signature" verifies
///         only if it is `abi.encode(message, pqPubkey)`, so a signature over another message, or
///         checked under another key, fails. `UNAVAILABLE` makes it revert, which is how a verifier
///         that cannot answer presents on-chain.
contract TerminalSigVerifier is IPQCompanionVerifier {
    bytes public constant UNAVAILABLE = hex"ff";

    function algorithm() external pure returns (string memory) {
        return "ML-DSA-65";
    }

    function verifyCompanion(bytes32 message, bytes calldata pqPubkey, bytes calldata sig)
        external
        pure
        returns (bool)
    {
        require(keccak256(sig) != keccak256(UNAVAILABLE), "verifier unavailable");
        return keccak256(sig) == keccak256(abi.encode(message, pqPubkey));
    }

    function sign(bytes32 message, bytes memory pqPubkey) external pure returns (bytes memory) {
        return abi.encode(message, pqPubkey);
    }
}
