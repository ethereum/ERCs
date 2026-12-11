// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.26;

import {CrossChainSignatureChecker} from "./CrossChainSignatureChecker.sol";

struct EIP712ChainDomain {
    uint256 chainId;
    address verifyingContract;
}

struct ChainRecovery {
    EIP712ChainDomain domain;
    address newOwner;
}

contract CrossChainSocialRecovery {
    bytes32 public constant EIP712_CHAIN_DOMAIN_TYPEHASH =
        keccak256("EIP712ChainDomain(uint256 chainId,address verifyingContract)");
    bytes1 public constant CHAIN_FIELDS = 0x0c; // chainId and verifyingContract
    bytes32 public constant CHAIN_RECOVERY_TYPEHASH =
        keccak256("ChainRecovery(EIP712ChainDomain domain,address newOwner)EIP712ChainDomain(uint256 chainId,address verifyingContract)");
    bytes32 public constant MULTICHAIN_RECOVERY_TYPEHASH =
        keccak256("MultiChainRecovery(ChainRecovery[] recoveries,uint256 nonce)ChainRecovery(EIP712ChainDomain domain,address newOwner)EIP712ChainDomain(uint256 chainId,address verifyingContract)");
    uint256 public constant RECOVERY_DELAY = 2 days;

    // Signed nonce, read by the struct-hash callback.
    uint256 private _tempNonce;

    function initiateRecoveryWithSignature(
        ChainRecovery calldata currentRecovery,
        uint256 nonce,
        address[] calldata guardians,
        bytes[] calldata guardianErc7964Signatures
    ) external {
        require(guardians.length == guardianErc7964Signatures.length, "Mismatched arrays");

        bytes32 currentRecoveryHash = _structHash(currentRecovery);
        _tempNonce = nonce;

        uint256 validSignatures = 0;
        for (uint256 i = 0; i < guardians.length; i++) {
            if (
                CrossChainSignatureChecker.isValidCrossChainSignatureNow(
                    guardians[i],
                    currentRecoveryHash,
                    guardianErc7964Signatures[i],
                    CHAIN_FIELDS,
                    _computeRecoveryStructHash
                ) && isGuardian(guardians[i])
            ) {
                validSignatures++;
            }
        }
        require(validSignatures >= 3, "Insufficient guardian signatures");

        _scheduleRecovery(currentRecovery.newOwner, block.timestamp + RECOVERY_DELAY);
    }

    function _computeRecoveryStructHash(bytes32 recoveriesHash) internal view returns (bytes32) {
        return keccak256(abi.encode(MULTICHAIN_RECOVERY_TYPEHASH, recoveriesHash, _tempNonce));
    }

    function _structHash(ChainRecovery calldata recovery) internal view returns (bytes32) {
        return keccak256(
            abi.encode(
                CHAIN_RECOVERY_TYPEHASH,
                keccak256(abi.encode(EIP712_CHAIN_DOMAIN_TYPEHASH, block.chainid, address(this))),
                recovery.newOwner
            )
        );
    }

    function isGuardian(address account) public view returns (bool isValid) {
        // Implementation-specific guardian check.
    }

    function _scheduleRecovery(address newOwner, uint256 executeAfter) internal {
        // Implementation-specific recovery scheduling.
    }
}
