// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.26;

import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {Nonces} from "@openzeppelin/contracts/utils/Nonces.sol";
import {CrossChainSignatureChecker} from "./CrossChainSignatureChecker.sol";

struct EIP712ChainDomain {
    uint256 chainId;
    address verifyingContract;
}

struct AccountUpdate {
    EIP712ChainDomain domain;
    uint8 operation; // 0=addSigner, 1=removeSigner, 2=changeThreshold
    bytes signerData;
    uint256 threshold;
}

contract MultiChainMultisig is EIP712, Nonces {
    using CrossChainSignatureChecker for address;

    bytes32 public constant EIP712_CHAIN_DOMAIN_TYPEHASH =
        keccak256("EIP712ChainDomain(uint256 chainId,address verifyingContract)");
    bytes1 public constant CHAIN_FIELDS = 0x0c; // chainId and verifyingContract
    bytes32 public constant ACCOUNT_UPDATE_TYPEHASH =
        keccak256("AccountUpdate(EIP712ChainDomain domain,uint8 operation,bytes signerData,uint256 threshold)EIP712ChainDomain(uint256 chainId,address verifyingContract)");
    bytes32 public constant MULTICHAIN_ACCOUNT_UPDATE_TYPEHASH =
        keccak256("MultiChainAccountUpdate(AccountUpdate[] updates,uint256 nonce)AccountUpdate(EIP712ChainDomain domain,uint8 operation,bytes signerData,uint256 threshold)EIP712ChainDomain(uint256 chainId,address verifyingContract)");

    // Signed nonce, read by the struct-hash callback.
    uint256 private _currentNonce;

    constructor() EIP712("MultiChainMultisig", "1") {}

    function updateAccountWithSignature(
        AccountUpdate calldata currentUpdate,
        uint256 nonce,
        bytes calldata erc7964Signature
    ) external {
        bytes32 currentUpdateHash = _structHash(currentUpdate);

        _useCheckedNonce(address(this), nonce);
        _currentNonce = nonce;

        require(
            address(this).isValidCrossChainSignatureNow(
                currentUpdateHash,
                erc7964Signature,
                CHAIN_FIELDS,
                _crossChainStructHash
            ),
            "Invalid signature"
        );

        if (currentUpdate.operation == 0) {
            _addSigner(currentUpdate.signerData, currentUpdate.threshold);
        } // ... other operations
    }

    function _crossChainStructHash(bytes32 updatesHash) internal view returns (bytes32) {
        return keccak256(abi.encode(MULTICHAIN_ACCOUNT_UPDATE_TYPEHASH, updatesHash, _currentNonce));
    }

    function _structHash(AccountUpdate calldata update) internal view returns (bytes32) {
        return keccak256(
            abi.encode(
                ACCOUNT_UPDATE_TYPEHASH,
                keccak256(abi.encode(EIP712_CHAIN_DOMAIN_TYPEHASH, block.chainid, address(this))),
                update.operation,
                keccak256(update.signerData),
                update.threshold
            )
        );
    }

    function _addSigner(bytes calldata signerData, uint256 threshold) internal {
        // Implementation for adding signer.
    }
}
