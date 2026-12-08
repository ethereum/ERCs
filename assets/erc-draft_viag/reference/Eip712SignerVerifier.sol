// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {IERC165, AssuranceClass, IInferenceVerifier} from "../VerifiableInference.sol";

/// @title Eip712SignerVerifier
/// @notice EIP-712 typed-signature verifier adapter reporting `AssuranceClass.SignerAttested`.
contract Eip712SignerVerifier is IInferenceVerifier {
    bytes32 private constant DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    uint256 private constant SECP256K1N_HALF = 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0;

    bytes32 private immutable _nameHash;
    bytes32 private immutable _versionHash;
    uint256 private immutable _cachedChainId;
    bytes32 private immutable _cachedDomainSeparator;

    /// @notice Administrator allowed to update `authorizedSigners`.
    address public owner;
    /// @notice Registry of addresses authorized to sign `InferenceClaim` digests.
    mapping(address => bool) public authorizedSigners;

    error Unauthorized();
    error ZeroAddress();

    event SignerUpdated(address indexed signer, bool authorized);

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

    /// @notice Grants or revokes signing authority for `signer`.
    function setSigner(address signer, bool authorized) external {
        if (msg.sender != owner) revert Unauthorized();
        if (signer == address(0)) revert ZeroAddress();
        authorizedSigners[signer] = authorized;
        emit SignerUpdated(signer, authorized);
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
        if (evidence.length != 65) {
            return (false, AssuranceClass.Unverified);
        }

        bytes32 r;
        bytes32 s;
        uint8 v;
        assembly {
            r := calldataload(evidence.offset)
            s := calldataload(add(evidence.offset, 32))
            v := byte(0, calldataload(add(evidence.offset, 64)))
        }

        if (uint256(s) > SECP256K1N_HALF || (v != 27 && v != 28)) {
            return (false, AssuranceClass.Unverified);
        }

        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", domainSeparator(), claimDigest));
        address signer = ecrecover(digest, v, r, s);
        if (signer == address(0) || !authorizedSigners[signer]) {
            return (false, AssuranceClass.Unverified);
        }
        return (true, AssuranceClass.SignerAttested);
    }

    function _buildDomainSeparator() private view returns (bytes32) {
        return keccak256(abi.encode(DOMAIN_TYPEHASH, _nameHash, _versionHash, block.chainid, address(this)));
    }
}
