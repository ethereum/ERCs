// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {IERC8516ExternalReceivePolicy} from "./interfaces/IERC8516ExternalReceivePolicy.sol";

/**
 * @title MultiTokenBloomDenylistPolicy
 * @notice Shared multi-token `IERC8516ExternalReceivePolicy` using an on-chain Bloom filter for scalable
 *         (1,000–20,000+ entry) sender denylists with zero per-transfer sender proof overhead.
 * @dev Supports per-recipient lists, selectable shared curator lists (`followList`), delegated
 *      list operators, O(1) epoch rotation, batch packed-word uploads, and sovereign per-recipient
 *      exception overrides (`setException`) to rescue rare Bloom false positives.
 */
contract MultiTokenBloomDenylistPolicy is IERC8516ExternalReceivePolicy {
    /**
     * @notice Packed per-list configuration stored in a single 32-byte slot.
     * @dev `numWords == 0` or `numHashes == 0` falls back to `DEFAULT_NUM_WORDS` (384) and
     *      `DEFAULT_NUM_HASHES` (6).
     */
    struct ListConfig {
        address operator;
        uint64 epoch;
        uint16 numWords;
        uint8 numHashes;
    }

    /// @notice Default Bloom filter size in 256-bit words (`384 * 256 = 98,304` bits).
    uint16 public constant DEFAULT_NUM_WORDS = 384;

    /// @notice Default number of 32-bit hash probes per address.
    uint8 public constant DEFAULT_NUM_HASHES = 6;

    /// @notice Maximum hash probes supported from a single 256-bit `keccak256` digest (`8 * 32 = 256`).
    uint8 public constant MAX_NUM_HASHES = 8;

    /**
     * @notice Emitted when a recipient updates which curator list it follows.
     * @dev `curator == address(0)` means `account` uses its own list.
     * @param account The recipient account updating its subscription.
     * @param curator The followed list owner (`address(0)` for self).
     */
    event FollowedListUpdated(address indexed account, address indexed curator);

    /**
     * @notice Emitted when a recipient sets or clears a sovereign exception override for `from`.
     * @dev Exceptions override both self-owned and followed Bloom filters to rescue false positives.
     * @param from The sender address (`address(0)` for mints).
     * @param to The recipient account.
     * @param allowed True if `from` is explicitly exempted from `to`'s Bloom denylist.
     */
    event DenylistExceptionUpdated(address indexed from, address indexed to, bool allowed);

    /**
     * @notice Emitted when a list owner sets or revokes its delegated Bloom operator.
     * @dev Only `listOwner` can call `setBloomOperator`.
     * @param listOwner The list owner account.
     * @param operator The delegated operator address (`address(0)` to revoke).
     */
    event BloomOperatorUpdated(address indexed listOwner, address indexed operator);

    /**
     * @notice Emitted when a list's Bloom dimensions are updated or its epoch rotates.
     * @dev Configuration changes increment `epoch` so prior-dimension words are cleanly isolated.
     * @param listOwner The list owner account.
     * @param epoch The active epoch after the update.
     * @param numWords Number of 256-bit words in the Bloom filter.
     * @param numHashes Number of 32-bit hash probes per address.
     */
    event BloomConfigured(address indexed listOwner, uint64 indexed epoch, uint16 numWords, uint8 numHashes);

    /**
     * @notice Emitted when a list's Bloom epoch is rotated in O(1) to clear prior entries.
     * @dev Increments `epoch` without clearing historical storage slots.
     * @param listOwner The list owner account.
     * @param newEpoch The new active epoch.
     */
    event BloomEpochRotated(address indexed listOwner, uint64 indexed newEpoch);

    /**
     * @notice Emitted when addresses are added directly on-chain to a list's Bloom filter.
     * @dev Emitted once per batch in `addToBloom`.
     * @param listOwner The list owner account.
     * @param epoch The epoch into which the addresses were inserted.
     * @param count Number of addresses inserted.
     */
    event BloomAddressesAdded(address indexed listOwner, uint64 indexed epoch, uint256 count);

    /**
     * @notice Emitted when pre-computed Bloom words are written in batch.
     * @dev Emitted once per `setBloomWords` call.
     * @param listOwner The list owner account.
     * @param epoch The epoch written to.
     * @param wordCount Number of words updated.
     * @param merge True if words were OR-merged; false if overwritten.
     */
    event BloomWordsUpdated(address indexed listOwner, uint64 indexed epoch, uint256 wordCount, bool merge);

    /// @notice Reverted when `msg.sender` is neither `listOwner` nor its configured `operator`.
    error UnauthorizedListAdmin(address listOwner, address caller);

    /// @notice Reverted when `numWords == 0`, `numHashes == 0`, or `numHashes > MAX_NUM_HASHES`.
    error InvalidBloomConfig(uint16 numWords, uint8 numHashes);

    /// @notice Reverted when parallel calldata arrays in `setBloomWords` have different lengths.
    error LengthMismatch();

    /// @notice Reverted when a word index in `setBloomWords` is `>= numWords`.
    error WordPositionOutOfBounds(uint256 wordPos, uint16 numWords);

    /// @notice Optional curator list followed by each recipient (`address(0)` = own list).
    mapping(address recipient => address curator) public followedList;

    /// @notice Sovereign per-recipient exception overrides (`exceptions[to][from] == true` always allows).
    mapping(address recipient => mapping(address sender => bool allowed)) public exceptions;

    mapping(address listOwner => ListConfig) private _listConfigs;
    mapping(address listOwner => mapping(uint64 epoch => mapping(uint256 wordPos => uint256 word))) private _bloom;

    /**
     * @notice Restricts administrative mutations to `listOwner` or its delegated `operator`.
     * @dev Reads `_listConfigs[listOwner].operator` once.
     * @param listOwner The list owner whose Bloom filter is being modified.
     */
    modifier onlyListAdmin(address listOwner) {
        if (msg.sender != listOwner && msg.sender != _listConfigs[listOwner].operator) {
            revert UnauthorizedListAdmin(listOwner, msg.sender);
        }
        _;
    }

    /**
     * @inheritdoc IERC8516ExternalReceivePolicy
     * @dev Checks sovereign `exceptions[to][from]` first; if not exempted, probes `to`'s effective
     *      list (`followedList[to]` or `to`) in the Bloom filter and returns `false` if all `k` bits are set.
     */
    function validateERC8516ReceivePolicy(address, address from, address to, uint256, bytes calldata)
        external
        view
        override
        returns (bool allowed)
    {
        if (exceptions[to][from]) {
            return true;
        }
        address listOwner = _effectiveListOwner(to);
        return !_isInBloom(listOwner, from);
    }

    /**
     * @notice Subscribes `msg.sender` to a shared curator's Bloom denylist (or `address(0)` for self).
     * @dev Emits {FollowedListUpdated}. Does not alter `msg.sender`'s sovereign `exceptions`.
     * @param curator The curator list owner to follow, or `address(0)` to use `msg.sender`'s own list.
     */
    function followList(address curator) external {
        followedList[msg.sender] = curator;
        emit FollowedListUpdated(msg.sender, curator);
    }

    /**
     * @notice Sets or clears a sovereign exception override for `sender` on `msg.sender`'s account.
     * @dev Rescues rare Bloom false positives or unblocks a sender on a followed curator list.
     * @param sender The sender address (`address(0)` for mints).
     * @param allowed True to exempt `sender` from Bloom blocking for `msg.sender`.
     */
    function setException(address sender, bool allowed) external {
        _setException(msg.sender, sender, allowed);
    }

    /**
     * @notice Batch-updates sovereign exception overrides for multiple senders on `msg.sender`'s account.
     * @dev Emits {DenylistExceptionUpdated} for each element in `senders`.
     * @param senders Array of sender addresses to update.
     * @param allowed True to exempt all listed senders; false to clear exemptions.
     */
    function setExceptionBatch(address[] calldata senders, bool allowed) external {
        uint256 length = senders.length;
        for (uint256 i = 0; i < length; ++i) {
            _setException(msg.sender, senders[i], allowed);
        }
    }

    /**
     * @notice Sets or revokes a delegated Bloom `operator` for `msg.sender`'s list.
     * @dev Callable only by the list owner (`msg.sender`), preventing operator self-replacement.
     * @param operator The delegated operator address (`address(0)` to revoke).
     */
    function setBloomOperator(address operator) external {
        _listConfigs[msg.sender].operator = operator;
        emit BloomOperatorUpdated(msg.sender, operator);
    }

    /**
     * @notice Updates Bloom filter dimensions for `listOwner` and rotates `epoch` cleanly.
     * @dev Reverts with {InvalidBloomConfig} if `numWords == 0`, `numHashes == 0`, or `numHashes > MAX_NUM_HASHES`.
     *      Increments `epoch` so words written under old dimensions are never read.
     * @param listOwner The list owner account.
     * @param numWords Number of 256-bit words (`m = uint256(numWords) * 256`).
     * @param numHashes Number of 32-bit hash probes per address (`1..8`).
     */
    function configureBloom(address listOwner, uint16 numWords, uint8 numHashes) external onlyListAdmin(listOwner) {
        if (numWords == 0 || numHashes == 0 || numHashes > MAX_NUM_HASHES) {
            revert InvalidBloomConfig(numWords, numHashes);
        }
        ListConfig storage cfg = _listConfigs[listOwner];
        uint64 newEpoch = cfg.epoch + 1;
        cfg.epoch = newEpoch;
        cfg.numWords = numWords;
        cfg.numHashes = numHashes;
        emit BloomConfigured(listOwner, newEpoch, numWords, numHashes);
    }

    /**
     * @notice Rotates `listOwner`'s Bloom epoch in O(1), clearing all prior Bloom entries.
     * @dev Preserves configured `numWords`, `numHashes`, and `operator`.
     * @param listOwner The list owner account.
     */
    function rotateBloomEpoch(address listOwner) external onlyListAdmin(listOwner) {
        uint64 newEpoch = ++_listConfigs[listOwner].epoch;
        emit BloomEpochRotated(listOwner, newEpoch);
    }

    /**
     * @notice Inserts `senders` into `listOwner`'s active Bloom filter on-chain.
     * @dev Computes `numHashes` 32-bit slices from a single `keccak256(abi.encode(sender))` per address.
     * @param listOwner The list owner account.
     * @param senders Array of sender addresses to block.
     */
    function addToBloom(address listOwner, address[] calldata senders) external onlyListAdmin(listOwner) {
        (uint64 epoch, uint16 numWords, uint8 numHashes) = _resolveParams(listOwner);
        uint256 totalBits = uint256(numWords) << 8;
        uint256 length = senders.length;

        for (uint256 i = 0; i < length; ++i) {
            uint256 h = uint256(keccak256(abi.encode(senders[i])));
            for (uint256 j = 0; j < numHashes; ++j) {
                uint256 bitIndex = (h & 0xffffffff) % totalBits;
                h >>= 32;
                _bloom[listOwner][epoch][bitIndex >> 8] |= 1 << (bitIndex & 0xff);
            }
        }
        emit BloomAddressesAdded(listOwner, epoch, length);
    }

    /**
     * @notice Writes pre-computed packed 256-bit Bloom words for `listOwner`'s active epoch.
     * @dev Ideal for uploading 1,000–20,000+ entries computed off-chain without per-address hashing gas.
     * @param listOwner The list owner account.
     * @param wordPositions Word indices (`< numWords`) to update.
     * @param wordMasks 256-bit masks corresponding to `wordPositions`.
     * @param merge If true, OR-merges into existing words; if false, overwrites words directly.
     */
    function setBloomWords(
        address listOwner,
        uint256[] calldata wordPositions,
        uint256[] calldata wordMasks,
        bool merge
    ) external onlyListAdmin(listOwner) {
        uint256 length = wordPositions.length;
        if (length != wordMasks.length) revert LengthMismatch();

        (uint64 epoch, uint16 numWords,) = _resolveParams(listOwner);
        mapping(uint256 wordPos => uint256 word) storage epochWords = _bloom[listOwner][epoch];

        for (uint256 i = 0; i < length; ++i) {
            uint256 wordPos = wordPositions[i];
            if (wordPos >= numWords) revert WordPositionOutOfBounds(wordPos, numWords);
            if (merge) {
                epochWords[wordPos] |= wordMasks[i];
            } else {
                epochWords[wordPos] = wordMasks[i];
            }
        }
        emit BloomWordsUpdated(listOwner, epoch, length, merge);
    }

    /**
     * @notice Returns the resolved Bloom configuration for `listOwner`.
     * @dev Uninitialized `numWords` / `numHashes` (`0`) are returned as their active defaults (`384` / `6`).
     * @param listOwner The list owner account.
     * @return operator Delegated operator address (`address(0)` if none).
     * @return epoch Active Bloom epoch.
     * @return numWords Effective number of 256-bit words.
     * @return numHashes Effective number of hash probes.
     */
    function listConfig(address listOwner)
        external
        view
        returns (address operator, uint64 epoch, uint16 numWords, uint8 numHashes)
    {
        operator = _listConfigs[listOwner].operator;
        (epoch, numWords, numHashes) = _resolveParams(listOwner);
    }

    /**
     * @notice Returns a stored 256-bit Bloom word for `listOwner` at `epoch` and `wordPos`.
     * @dev Useful for off-chain indexers and delta word computation.
     * @param listOwner The list owner account.
     * @param epoch The epoch to inspect.
     * @param wordPos The word index (`0 .. numWords - 1`).
     * @return The 256-bit word value.
     */
    function bloomWord(address listOwner, uint64 epoch, uint256 wordPos) external view returns (uint256) {
        return _bloom[listOwner][epoch][wordPos];
    }

    /**
     * @notice Returns whether `sender` tests positive in `listOwner`'s active Bloom filter.
     * @dev Zero false negatives; may return `true` at the filter's false-positive rate.
     * @param listOwner The list owner account.
     * @param sender The sender address to test.
     * @return True if all `numHashes` bits are set for `sender`.
     */
    function isInBloom(address listOwner, address sender) external view returns (bool) {
        return _isInBloom(listOwner, sender);
    }

    /**
     * @notice Returns whether `from` is effectively denylisted for `to` (considering `followedList` and `exceptions`).
     * @dev Equivalent to `!validateERC8516ReceivePolicy(address(0), from, to, 0, "")`.
     * @param from The sender address.
     * @param to The recipient address.
     * @return True if `from` is blocked for `to`.
     */
    function isDenylistedFor(address from, address to) external view returns (bool) {
        if (exceptions[to][from]) {
            return false;
        }
        return _isInBloom(_effectiveListOwner(to), from);
    }

    /**
     * @dev Sets or clears `account`'s sovereign exception for `sender` and emits {DenylistExceptionUpdated}.
     */
    function _setException(address account, address sender, bool allowed) internal {
        exceptions[account][sender] = allowed;
        emit DenylistExceptionUpdated(sender, account, allowed);
    }

    /**
     * @dev Resolves the list owner governing `recipient` (`followedList[recipient]` or `recipient`).
     */
    function _effectiveListOwner(address recipient) internal view returns (address) {
        address curator = followedList[recipient];
        return curator == address(0) ? recipient : curator;
    }

    /**
     * @dev Resolves `(epoch, numWords, numHashes)` applying defaults when unconfigured (`0`).
     */
    function _resolveParams(address listOwner)
        internal
        view
        returns (uint64 epoch, uint16 numWords, uint8 numHashes)
    {
        ListConfig storage cfg = _listConfigs[listOwner];
        epoch = cfg.epoch;
        numWords = cfg.numWords == 0 ? DEFAULT_NUM_WORDS : cfg.numWords;
        numHashes = cfg.numHashes == 0 ? DEFAULT_NUM_HASHES : cfg.numHashes;
    }

    /**
     * @dev Probes `numHashes` 32-bit slices of `keccak256(abi.encode(sender))` against `listOwner`'s active epoch.
     */
    function _isInBloom(address listOwner, address sender) internal view returns (bool) {
        (uint64 epoch, uint16 numWords, uint8 numHashes) = _resolveParams(listOwner);
        uint256 totalBits = uint256(numWords) << 8;
        uint256 h = uint256(keccak256(abi.encode(sender)));
        mapping(uint256 wordPos => uint256 word) storage epochWords = _bloom[listOwner][epoch];

        for (uint256 i = 0; i < numHashes; ++i) {
            uint256 bitIndex = (h & 0xffffffff) % totalBits;
            h >>= 32;
            if ((epochWords[bitIndex >> 8] & (1 << (bitIndex & 0xff))) == 0) {
                return false;
            }
        }
        return true;
    }
}
