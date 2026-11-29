// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {IERC8524} from "./IERC8524.sol";
interface IERC165 { function supportsInterface(bytes4 interfaceId) external view returns (bool); }

/// @title ProofRegistry — Reference implementation of ERC-8524 (B-hybrid).
/// @notice Normative text is `ERC-8524.md`. A satellite IERC8524 registry:
///         attach, masked flag updates, B-hybrid reads.
/// @dev Authorization & nonce model (satisfies ERC-8524 § Authorization & § Definitions):
///        - Anyone may call `attachProof`.
///        - `proofId` uses the RECOMMENDED derivation with per-(assetId, submitter)
///          `submitterNonce[assetId][msg.sender]`, initialized to `0` and incremented
///          atomically by `+1` on each successful attach (unchanged on revert).
///        - `FLAG_VERIFIED` (bit 1) can only be set or cleared by an authorized verifier
///          registered for `assetId` (`isVerifier`). Submitters are NOT verifiers by default.
///        - `FLAG_FLAGGED` (bit 0) can only be raised by a registered challenger for
///          `assetId` (`isChallenger`) or `owner`, and only cleared by `owner`.
///          Verifiers are NOT challengers by default (separation of duties).
///        - Unsupported bits (outside `SUPPORTED_FLAGS()`) revert `UnsupportedFlagBit()`;
///          extensions override `SUPPORTED_FLAGS()` and `_authorizeCustomFlags` to opt in.
///        - Overlapping masks `(setMask & clearMask) != 0` revert `ConflictingFlagMasks()`.
///        - Authorized no-op calls (`newFlags == oldFlags`) return early without emitting.
contract ProofRegistry is IERC8524, IERC165 {
    // ---------------------------------------------------------------------
    // Constants (ERC-8524 § Constants)
    // ---------------------------------------------------------------------
    /// @dev Fixed by the ERC. Not part of IERC8524 (uniform across implementations).
    uint256 public constant MAX_DEPENDENCIES = 16;
    uint256 public constant METADATA_HEAD_LEN = 96;
    uint256 public constant FLAG_FLAGGED = 1 << 0;
    uint256 public constant FLAG_VERIFIED = 1 << 1;

    uint256 internal constant _RESERVED_FLAGS_MASK = FLAG_FLAGGED | FLAG_VERIFIED;

    /// @inheritdoc IERC8524
    uint256 public constant override MAX_METADATA_LEN = 16_384;

    /// @notice OPTIONAL ERC-8524 page cap. `getAssetProofs` clamps `limit` to this.
    uint256 public constant MAX_PAGE_SIZE = 100;

    /// @notice OPTIONAL ERC-8524 bitmask of flag bits supported by this registry.
    /// @dev Extensions defining bits in `2..255` override this view and
    ///      `_authorizeCustomFlags` so wallets can discover which bits carry meaning.
    function SUPPORTED_FLAGS() public view virtual returns (uint256) {
        return _RESERVED_FLAGS_MASK;
    }

    // ---------------------------------------------------------------------
    // Storage
    // ---------------------------------------------------------------------
    struct Proof {
        bytes32 assetId;
        address submitter;
        bytes32 proofHash;
        bytes32 metadataHash;
        bytes metadataHead; // word-aligned: 0 / 32 / 64 / 96 bytes
        uint16 metadataLen;
        uint64 timestamp;
        uint256 flags;
        bytes32[] dependencies;
        bool exists;
    }

    mapping(bytes32 => Proof) internal _proofs;
    mapping(bytes32 => bytes32[]) internal _byAsset;

    /// @notice Per-(assetId, submitter) monotonic attach nonce (starts at 0).
    mapping(bytes32 => mapping(address => uint256)) public submitterNonce;

    /// @dev Verifier registry: assetId => verifier => allowed (controls FLAG_VERIFIED).
    mapping(bytes32 => mapping(address => bool)) public isVerifier;

    /// @dev Challenger registry: assetId => challenger => allowed (may raise FLAG_FLAGGED).
    mapping(bytes32 => mapping(address => bool)) public isChallenger;

    address public owner;

    // ---------------------------------------------------------------------
    // Errors
    // ---------------------------------------------------------------------
    error DepsExceedMax();
    error MetadataTooLong();
    error DependencyMissing(bytes32 dep);
    error SelfReference();
    error ProofNotFound();
    error ProofIdCollision();
    error ConflictingFlagMasks();
    error UnsupportedFlagBit();
    error NotOwner();
    error NotVerifier();
    error NotAuthorizedToFlag();
    error ZeroOwner();

    // ---------------------------------------------------------------------
    // Admin
    // ---------------------------------------------------------------------
    event VerifierSet(bytes32 indexed assetId, address indexed verifier, bool allowed);
    event ChallengerSet(bytes32 indexed assetId, address indexed challenger, bool allowed);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    constructor(address initialOwner) {
        if (initialOwner == address(0)) revert ZeroOwner();
        owner = initialOwner;
        emit OwnershipTransferred(address(0), initialOwner);
    }

    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert ZeroOwner();
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner;
    }

    function setVerifier(bytes32 assetId, address verifier, bool allowed) external onlyOwner {
        isVerifier[assetId][verifier] = allowed;
        emit VerifierSet(assetId, verifier, allowed);
    }

    function setChallenger(bytes32 assetId, address challenger, bool allowed) external onlyOwner {
        isChallenger[assetId][challenger] = allowed;
        emit ChallengerSet(assetId, challenger, allowed);
    }

    // ---------------------------------------------------------------------
    // IERC8524
    // ---------------------------------------------------------------------
    function attachProof(
        bytes32 assetId,
        bytes32 proofHash,
        bytes calldata metadata,
        bytes32[] calldata dependencies
    ) external virtual override returns (bytes32 proofId) {
        if (dependencies.length > MAX_DEPENDENCIES) revert DepsExceedMax();
        if (metadata.length > MAX_METADATA_LEN) revert MetadataTooLong();

        // RECOMMENDED derivation: per-(assetId, submitter) nonce before commit.
        uint256 nonce = submitterNonce[assetId][msg.sender];
        proofId = keccak256(abi.encode(block.chainid, address(this), assetId, proofHash, msg.sender, nonce));
        if (_proofs[proofId].exists) revert ProofIdCollision();

        for (uint256 i; i < dependencies.length; ++i) {
            bytes32 dep = dependencies[i];
            if (dep == proofId) revert SelfReference();
            if (!_proofs[dep].exists) revert DependencyMissing(dep);
        }

        bytes32 metadataHash = keccak256(metadata);
        Proof storage p = _proofs[proofId];
        p.assetId = assetId;
        p.submitter = msg.sender;
        p.proofHash = proofHash;
        p.metadataHash = metadataHash;
        p.metadataHead = _wordAlignedHead(metadata);
        p.metadataLen = uint16(metadata.length);
        p.timestamp = uint64(block.timestamp);
        p.dependencies = dependencies;
        p.exists = true;

        submitterNonce[assetId][msg.sender] = nonce + 1;
        _byAsset[assetId].push(proofId);

        emit ProofAttached(assetId, proofId, msg.sender, metadataHash, metadata, dependencies);
    }

    function setProofFlags(bytes32 proofId, uint256 setMask, uint256 clearMask) external virtual override {
        Proof storage p = _proofs[proofId];
        if (!p.exists) revert ProofNotFound();
        if ((setMask & clearMask) != 0) revert ConflictingFlagMasks();
        if (((setMask | clearMask) & ~SUPPORTED_FLAGS()) != 0) revert UnsupportedFlagBit();

        // Authorization is evaluated bit-by-bit solely on the requested masks,
        // independent of unrelated bits in `p.flags`.
        if (((setMask | clearMask) & FLAG_VERIFIED) != 0) {
            if (!isVerifier[p.assetId][msg.sender]) revert NotVerifier();
        }
        if ((setMask & FLAG_FLAGGED) != 0) {
            if (msg.sender != owner && !isChallenger[p.assetId][msg.sender]) {
                revert NotAuthorizedToFlag();
            }
        }
        if ((clearMask & FLAG_FLAGGED) != 0) {
            if (msg.sender != owner) revert NotOwner();
        }

        uint256 customSet = setMask & ~_RESERVED_FLAGS_MASK;
        uint256 customClear = clearMask & ~_RESERVED_FLAGS_MASK;
        if ((customSet | customClear) != 0) {
            _authorizeCustomFlags(proofId, customSet, customClear);
        }

        uint256 oldFlags = p.flags;
        uint256 newFlags = (oldFlags | setMask) & ~clearMask;
        if (newFlags == oldFlags) return;

        p.flags = newFlags;
        emit ProofFlagsUpdated(proofId, msg.sender, oldFlags, newFlags);
    }

    function getProof(bytes32 proofId)
        external
        view
        override
        returns (
            bytes32 assetId,
            address submitter,
            bytes32 proofHash,
            bytes32 metadataHash,
            bytes memory metadataHead,
            uint16 metadataLen,
            uint64 timestamp,
            bytes32[] memory dependencies,
            uint256 flags
        )
    {
        Proof storage p = _proofs[proofId];
        if (!p.exists) revert ProofNotFound();
        return (
            p.assetId,
            p.submitter,
            p.proofHash,
            p.metadataHash,
            p.metadataHead,
            p.metadataLen,
            p.timestamp,
            p.dependencies,
            p.flags
        );
    }

    function getAssetProofs(bytes32 assetId, uint256 offset, uint256 limit)
        external
        view
        override
        returns (bytes32[] memory proofIds, uint256 total)
    {
        bytes32[] storage all = _byAsset[assetId];
        total = all.length;
        if (offset >= total) {
            return (new bytes32[](0), total);
        }
        if (limit > MAX_PAGE_SIZE) limit = MAX_PAGE_SIZE;
        uint256 end = offset + limit;
        if (end > total) end = total;
        uint256 n = end - offset;
        proofIds = new bytes32[](n);
        for (uint256 i; i < n; ++i) {
            proofIds[i] = all[offset + i];
        }
    }

    function proofExists(bytes32 proofId) external view override returns (bool) {
        return _proofs[proofId].exists;
    }

    function getProofCount(bytes32 assetId) external view override returns (uint256) {
        return _byAsset[assetId].length;
    }

    // ---------------------------------------------------------------------
    // ERC-165
    // ---------------------------------------------------------------------
    function supportsInterface(bytes4 interfaceId) external pure override returns (bool) {
        return interfaceId == type(IERC8524).interfaceId || interfaceId == type(IERC165).interfaceId;
    }

    // ---------------------------------------------------------------------
    // Internals / Extension Hooks
    // ---------------------------------------------------------------------
    /// @dev Override in extensions to authorize and validate custom flag bits (2..255).
    ///      Base `ProofRegistry` defines no custom flags and reverts on any unsupported bit.
    function _authorizeCustomFlags(bytes32, uint256, uint256) internal virtual {
        revert UnsupportedFlagBit();
    }

    /// @dev `32 * floor(min(METADATA_HEAD_LEN, n) / 32)` → 0, 32, 64, or 96.
    function _wordAlignedHead(bytes calldata metadata) internal pure returns (bytes memory) {
        uint256 n = metadata.length;
        uint256 take;
        if (n >= METADATA_HEAD_LEN) take = METADATA_HEAD_LEN;
        else if (n >= 64) take = 64;
        else if (n >= 32) take = 32;
        else return "";
        return metadata[0:take];
    }
}
