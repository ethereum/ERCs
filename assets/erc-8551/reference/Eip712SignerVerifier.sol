// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {IERC165, AssuranceClass, IInferenceVerifier} from "../VerifiableInference.sol";

/// @title Eip712SignerVerifier
/// @notice EIP-712 typed-signature verifier adapter reporting `AssuranceClass.SignerAttested`.
/// @dev `evidence` is either a 65-byte `(r, s, v)` secp256k1 signature from an authorized EOA, or
///      `abi.encode(address signer, bytes signature)` for an authorized ERC-1271 contract signer. The owner registers
///      each signer under one kind. An EOA signer is checked only by `ecrecover`, even if code appears at its address
///      (for example an EIP-7702 delegation), so delegated code can never sign for it.
contract Eip712SignerVerifier is IInferenceVerifier {
    bytes32 private constant DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    uint256 private constant SECP256K1N_HALF = 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0;
    bytes4 private constant ERC1271_MAGIC_VALUE = 0x1626ba7e;

    bytes32 private immutable _nameHash;
    bytes32 private immutable _versionHash;
    uint256 private immutable _cachedChainId;
    bytes32 private immutable _cachedDomainSeparator;

    /// @notice Administrator allowed to update `authorizedSigners`.
    address public owner;
    /// @notice Registry of EOAs authorized to sign `InferenceClaim` digests with their secp256k1 key.
    mapping(address => bool) public authorizedSigners;
    /// @notice Registry of contracts authorized to sign `InferenceClaim` digests through ERC-1271.
    mapping(address => bool) public authorizedContractSigners;

    error Unauthorized();
    error ZeroAddress();

    event SignerUpdated(address indexed signer, bool authorized);
    event ContractSignerUpdated(address indexed signer, bool authorized);

    constructor(string memory name_, string memory version_, address initialSigner) {
        owner = msg.sender;
        _nameHash = keccak256(bytes(name_));
        _versionHash = keccak256(bytes(version_));
        _cachedChainId = block.chainid;
        _cachedDomainSeparator = _buildDomainSeparator();
        if (initialSigner != address(0)) {
            authorizedSigners[initialSigner] = true;
            emit SignerUpdated(initialSigner, true);
        }
    }

    /// @notice Grants or revokes signing authority for the EOA `signer`, checked by `ecrecover` only.
    function setSigner(address signer, bool authorized) external {
        if (msg.sender != owner) revert Unauthorized();
        if (signer == address(0)) revert ZeroAddress();
        authorizedSigners[signer] = authorized;
        emit SignerUpdated(signer, authorized);
    }

    /// @notice Grants or revokes ERC-1271 signing authority for the contract `signer`.
    function setContractSigner(address signer, bool authorized) external {
        if (msg.sender != owner) revert Unauthorized();
        if (signer == address(0)) revert ZeroAddress();
        authorizedContractSigners[signer] = authorized;
        emit ContractSignerUpdated(signer, authorized);
    }

    /// @notice Returns the active EIP-712 domain separator, recomputing if `block.chainid` forked.
    function domainSeparator() public view returns (bytes32) {
        if (block.chainid == _cachedChainId) {
            return _cachedDomainSeparator;
        }
        return _buildDomainSeparator();
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId) external pure override returns (bool) {
        return interfaceId == type(IERC165).interfaceId || interfaceId == type(IInferenceVerifier).interfaceId;
    }

    /// @inheritdoc IInferenceVerifier
    function supportedAssuranceClasses() external pure override returns (uint8) {
        return uint8(1) << uint8(AssuranceClass.SignerAttested);
    }

    /// @inheritdoc IInferenceVerifier
    function verifyInference(bytes32 claimDigest, bytes calldata evidence)
        external
        view
        override
        returns (bool valid, AssuranceClass assurance)
    {
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", domainSeparator(), claimDigest));
        bool attested = evidence.length == 65
            ? _isAuthorizedEoaSignature(digest, evidence)
            : _isAuthorizedContractSignature(digest, evidence);
        return attested ? (true, AssuranceClass.SignerAttested) : (false, AssuranceClass.Unverified);
    }

    /// @notice Checks a 65-byte `(r, s, v)` signature from an authorized EOA under the EIP-2 low-s bound.
    function _isAuthorizedEoaSignature(bytes32 digest, bytes calldata evidence) private view returns (bool) {
        bytes32 r;
        bytes32 s;
        uint8 v;
        assembly {
            r := calldataload(evidence.offset)
            s := calldataload(add(evidence.offset, 32))
            v := byte(0, calldataload(add(evidence.offset, 64)))
        }

        if (uint256(s) > SECP256K1N_HALF || (v != 27 && v != 28)) {
            return false;
        }

        address signer = ecrecover(digest, v, r, s);
        return signer != address(0) && authorizedSigners[signer];
    }

    /// @notice Checks `abi.encode(signer, signature)` against an authorized ERC-1271 contract signer.
    /// @dev Wallet reverts, short return data, and wrong magic values all fail closed without reverting.
    function _isAuthorizedContractSignature(bytes32 digest, bytes calldata evidence) private view returns (bool) {
        if (evidence.length < 96) return false;
        (address signer, bytes memory signature) = abi.decode(evidence, (address, bytes));
        if (!authorizedContractSigners[signer] || signer.code.length == 0) return false;

        (bool ok, bytes memory ret) = signer.staticcall(abi.encodeWithSelector(ERC1271_MAGIC_VALUE, digest, signature));
        return ok && ret.length >= 32 && bytes32(ret) == bytes32(ERC1271_MAGIC_VALUE);
    }

    function _buildDomainSeparator() private view returns (bytes32) {
        return keccak256(abi.encode(DOMAIN_TYPEHASH, _nameHash, _versionHash, block.chainid, address(this)));
    }
}
