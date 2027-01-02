// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.26;

import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {Nonces} from "@openzeppelin/contracts/utils/Nonces.sol";
import {CrossChainSignatureChecker} from "./CrossChainSignatureChecker.sol";

struct EIP712ChainDomain {
    uint256 chainId;
    address verifyingContract;
}

struct ChainVote {
    EIP712ChainDomain domain;
    uint256 proposalId;
    uint8 support;
    string reason;
}

contract MultiChainDAO is EIP712, Nonces {
    using CrossChainSignatureChecker for address;

    bytes32 public constant EIP712_CHAIN_DOMAIN_TYPEHASH =
        keccak256("EIP712ChainDomain(uint256 chainId,address verifyingContract)");
    bytes1 public constant CHAIN_FIELDS = 0x0c; // chainId and verifyingContract
    bytes32 public constant CHAIN_VOTE_TYPEHASH =
        keccak256("ChainVote(EIP712ChainDomain domain,uint256 proposalId,uint8 support,string reason)EIP712ChainDomain(uint256 chainId,address verifyingContract)");
    bytes32 public constant MULTICHAIN_VOTE_TYPEHASH =
        keccak256("MultiChainVote(ChainVote[] votes,uint256 nonce)ChainVote(EIP712ChainDomain domain,uint256 proposalId,uint8 support,string reason)EIP712ChainDomain(uint256 chainId,address verifyingContract)");

    // Signed nonce, read by the struct-hash callback.
    uint256 private _currentNonce;

    constructor() EIP712("MultiChainDAO", "1") {}

    function castVoteWithSignature(
        ChainVote calldata currentVote,
        uint256 nonce,
        address voter,
        bytes calldata erc7964Signature
    ) external {
        bytes32 currentVoteHash = _structHash(currentVote);

        _useCheckedNonce(voter, nonce);
        _currentNonce = nonce;

        require(
            voter.isValidCrossChainSignatureNow(
                currentVoteHash,
                erc7964Signature,
                CHAIN_FIELDS,
                _crossChainStructHash
            ),
            "Invalid signature"
        );

        _castVote(currentVote.proposalId, voter, currentVote.support, currentVote.reason);
    }

    function _crossChainStructHash(bytes32 votesHash) internal view returns (bytes32) {
        return keccak256(abi.encode(MULTICHAIN_VOTE_TYPEHASH, votesHash, _currentNonce));
    }

    function _structHash(ChainVote calldata vote) internal view returns (bytes32) {
        return keccak256(
            abi.encode(
                CHAIN_VOTE_TYPEHASH,
                keccak256(abi.encode(EIP712_CHAIN_DOMAIN_TYPEHASH, block.chainid, address(this))),
                vote.proposalId,
                vote.support,
                keccak256(bytes(vote.reason))
            )
        );
    }

    function _castVote(uint256 proposalId, address voter, uint8 support, string calldata reason) internal {
        // Implementation-specific vote recording.
    }
}
