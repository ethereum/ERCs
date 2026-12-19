// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {Wots} from "./Wots.sol";

/// Quantum Account (reference implementation): a wallet of one's own where every transaction
/// needs TWO keys: the owner's ECDSA wallet (msg.sender) AND a post-quantum one-time signature (Wots.sol, ERC-8553
/// "Chained Winternitz One-Time Keys") over exactly the calls it runs. Someone who breaks the wallet's ECDSA key still
/// can't move anything.
///
/// Unlike the shared QuantumVault, the account holds its own assets: ETH, any token and NFTs land here directly (no
/// deposit), and it runs any transaction: payments, swaps, NFT transfers, any app call, batched.
///
/// Keys: the account stores the hash of the CURRENT one-time public key and its index. A valid signature always burns
/// that key and installs the next one (`nextKey`, committed in the signature), even if its calls fail or its deadline
/// has passed: a signature that reached the chain is public, so its key must never stay usable. The calls run all or
/// nothing (a self-call inside try/catch); when they fail the key is still used and `ExecutionFailed` says why. If they
/// fail for lack of gas the whole transaction reverts instead (OutOfGas), so gas estimates always cover the calls.
///
/// Recovery (lost phrase): the owner's wallet starts it; the new key takes over after RECOVERY_DELAY (30 days) unless a
/// post-quantum signature cancels it first (anyone may relay `cancelRecovery`; any `execute` cancels it too).
///
/// Off-chain signatures (ERC-1271) are refused: a one-time key can't sign without rotating on chain.
///
/// Accounts are BeaconProxies made by QuantumAccountFactory at a CREATE2 address known before they exist (from the
/// owner's address), so a wallet can show the address and receive into it first. The beacon is owned by the 30-day
/// TimelockController (as the vault's ProxyAdmin is): an upgrade is public 30 days before it lands.
contract QuantumAccount is Initializable, ReentrancyGuardTransient {
    struct Call {
        address to;
        uint256 value;
        bytes data;
    }

    uint64 public constant RECOVERY_DELAY = 30 days;
    bytes32 internal constant EXECUTE = keccak256("QuantumAccount.execute");
    bytes32 internal constant CANCEL = keccak256("QuantumAccount.cancelRecovery");
    /// ERC-8549 (Post-Quantum Account Facts) scheme id: Winternitz w=16 n=32 over keccak256 with the tweakable chain step.
    string public constant PQ_SCHEME = "WOTS-T-keccak256-w16-n32";

    address public owner;
    bytes32 public key;             // hash of the current one-time public key
    uint64 public index;            // that key's index: the signer derives key #index from the phrase
    uint64 public recoveryAt;       // 0 = no recovery pending
    bytes32 public recoveryKey;

    event KeyUsed(address indexed account, uint64 index, bytes32 nextKey);   // ERC-8553
    event PQKeyRotated(uint256 indexed keyIndex, bytes32 nextCommitment);    // ERC-8549
    event Executed(uint64 indexed index, bytes32 callsHash);
    event ExecutionFailed(uint64 indexed index, bytes32 callsHash, bytes reason);
    event SignedTooLate(uint64 indexed index, uint64 deadline);
    event RecoveryStarted(uint64 at, bytes32 key);
    event RecoveryCancelled();
    event ExecuteSkipped(uint64 indexed index, bytes32 callsHash);
    event RecoveryFinished(bytes32 key);
    event OwnerChanged(address indexed owner);

    error NotOwner();
    error NotSelf();
    error ZeroKey();
    error BadSignature();
    error NoRecovery();
    error RecoveryNotReady(uint64 at);
    error CallFailed(uint256 i, bytes reason);
    error OutOfGas();

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    /// Called by the factory in the same transaction that deploys the account, so nobody can get in between.
    function initialize(address owner_, bytes32 key0) external initializer {
        if (key0 == 0) revert ZeroKey();
        owner = owner_;
        key = key0;
        emit OwnerChanged(owner_);
        emit PQKeyRotated(0, key0);
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    // ---- receiving: anything can be sent here directly ----

    receive() external payable {}

    function onERC721Received(address, address, uint256, bytes calldata) external pure returns (bytes4) {
        return this.onERC721Received.selector;
    }

    function onERC1155Received(address, address, uint256, uint256, bytes calldata) external pure returns (bytes4) {
        return this.onERC1155Received.selector;
    }

    function onERC1155BatchReceived(address, address, uint256[] calldata, uint256[] calldata, bytes calldata)
        external pure returns (bytes4) {
        return this.onERC1155BatchReceived.selector;
    }

    function supportsInterface(bytes4 id) external pure returns (bool) {
        return id == 0x01ffc9a7     // ERC-165
            || id == 0x150b7a02     // ERC721TokenReceiver
            || id == 0x4e2312e0     // ERC1155TokenReceiver
            || id == 0xe8c2c2bc;    // ERC-8549 IPostQuantumAccount
    }

    /// ERC-1271: refused. A one-time key can't sign an off-chain message without rotating on chain.
    function isValidSignature(bytes32, bytes calldata) external pure returns (bytes4) {
        return 0xffffffff;
    }

    // ---- transactions: the owner's wallet AND a one-time signature ----

    /// The digest the current key must sign to run `calls`.
    function executeDigest(Call[] calldata calls, uint64 deadline, bytes32 nextKey) public view returns (bytes32) {
        return keccak256(abi.encode(EXECUTE, block.chainid, address(this), address(this), index, key,
            keccak256(abi.encode(calls)), deadline, nextKey));
    }

    /// Run `calls` (all or nothing). The key is used whatever happens to the calls: see the contract comment.
    function execute(Call[] calldata calls, uint64 deadline, bytes32[] calldata sig, bytes32 nextKey)
        external onlyOwner nonReentrant returns (bool ok) {
        bytes32 callsHash = keccak256(abi.encode(calls));
        uint64 i = index;
        _useKey(executeDigest(calls, deadline, nextKey), sig, nextKey);
        if (block.timestamp > deadline) {
            emit SignedTooLate(i, deadline);
            return false;
        }
        uint256 before = gasleft();
        try this.runCalls(calls) {
            emit Executed(i, callsHash);
            return true;
        } catch (bytes memory reason) {
            // ran out of gas (only ~1/64 of what was forwarded is left): revert the whole transaction, key use
            // included, so a gas estimate can't settle on a limit where the calls silently fail
            if (gasleft() <= before / 63 || (reason.length == 4 && bytes4(reason) == OutOfGas.selector)) revert OutOfGas();
            emit ExecutionFailed(i, callsHash, reason);
            return false;
        }
    }

    /// A signed `execute` used up WITHOUT running its calls: the key goes to the `nextKey` that same signature committed to,
    /// and a pending recovery is cancelled. For a waiting call that can't be sent the normal way (v2, 2026-12-10, from an
    /// independent review: no second signature with one one-time key, ever). The owner may send it any time; during a
    /// recovery anyone may (as with `cancelRecovery`), since all it can do is what the signature already allows.
    function skipExecute(Call[] calldata calls, uint64 deadline, bytes32[] calldata sig, bytes32 nextKey) external nonReentrant {
        if (msg.sender != owner && recoveryAt == 0) revert NotOwner();
        uint64 i = index;
        _useKey(executeDigest(calls, deadline, nextKey), sig, nextKey);
        emit ExecuteSkipped(i, keccak256(abi.encode(calls)));
    }

    /// 2 = has skipExecute (pages check this before offering it).
    function quantumVersion() external pure returns (uint256) {
        return 2;
    }

    /// Only the account itself, from `execute`: runs the batch so a failure undoes all of it.
    function runCalls(Call[] calldata calls) external {
        if (msg.sender != address(this)) revert NotSelf();
        for (uint256 n; n < calls.length; ++n) {
            uint256 before = gasleft();
            (bool ok, bytes memory ret) = calls[n].to.call{value: calls[n].value}(calls[n].data);
            if (!ok) {
                if (gasleft() <= before / 63) revert OutOfGas();      // the call ran out of gas: not its own failure
                revert CallFailed(n, ret);
            }
        }
    }

    /// A new owner wallet, as one of the account's own calls (so it needs both keys).
    function setOwner(address owner_) external {
        if (msg.sender != address(this)) revert NotSelf();
        owner = owner_;
        emit OwnerChanged(owner_);
    }

    // ---- recovery (lost phrase) ----

    function cancelDigest(uint64 deadline, bytes32 nextKey) public view returns (bytes32) {
        return keccak256(abi.encode(CANCEL, block.chainid, address(this), address(this), index, key, deadline, nextKey));
    }

    /// Lost the phrase: install `newKey` (key #index+1 of a NEW phrase: recovery moves to the next index) after 30 days,
    /// unless a one-time signature cancels.
    function startRecovery(bytes32 newKey) external onlyOwner {
        if (newKey == 0) revert ZeroKey();
        recoveryAt = uint64(block.timestamp) + RECOVERY_DELAY;
        recoveryKey = newKey;
        emit RecoveryStarted(recoveryAt, newKey);
    }

    function finishRecovery() external onlyOwner {
        if (recoveryAt == 0) revert NoRecovery();
        if (block.timestamp < recoveryAt) revert RecoveryNotReady(recoveryAt);
        // the new key goes to the NEXT index, so no index (and no key context) ever serves two keys
        key = recoveryKey;
        ++index;
        recoveryAt = 0;
        recoveryKey = 0;
        emit RecoveryFinished(key);
        emit PQKeyRotated(index, key);
    }

    /// Anyone may send this: only the signature counts, so a stolen ECDSA key can't stop it.
    function cancelRecovery(uint64 deadline, bytes32[] calldata sig, bytes32 nextKey) external nonReentrant {
        if (recoveryAt == 0) revert NoRecovery();
        _useKey(cancelDigest(deadline, nextKey), sig, nextKey);
    }

    function _useKey(bytes32 digest, bytes32[] calldata sig, bytes32 nextKey) internal {
        if (nextKey == 0 || nextKey == key) revert ZeroKey();
        if (Wots.publicKeyHash(keyContext(index), digest, sig) != key) revert BadSignature();
        emit KeyUsed(address(this), index, nextKey);
        key = nextKey;
        ++index;
        emit PQKeyRotated(index, nextKey);
        if (recoveryAt != 0) {
            recoveryAt = 0;
            recoveryKey = 0;
            emit RecoveryCancelled();
        }
    }

    /// The tweak that names one key everywhere in its hash chains (ERC-8553: verifier and account are both this).
    function keyContext(uint64 i) public view returns (bytes32) {
        return keccak256(abi.encode(block.chainid, address(this), address(this), i));
    }

    // ---- ERC-8549 facts ----

    function pqScheme() external pure returns (string memory) {
        return PQ_SCHEME;
    }

    function pqKeyCommitment() external view returns (bytes32) {
        return key;
    }

    function pqKeyIndex() external view returns (uint256) {
        return index;
    }

    /// The owner alone can take over only through recovery, after RECOVERY_DELAY and only if the key holder doesn't
    /// cancel: listed, as ERC-8549 asks for every address that can act without a post-quantum signature.
    function classicalAuthorities() external view returns (address[] memory a) {
        a = new address[](1);
        a[0] = owner;
    }

    function classicalCosigners() external view returns (address[] memory a) {
        a = new address[](1);
        a[0] = owner;
    }

    /// The beacon's owner (the 30-day timelock) can change the code. Read from the proxy's ERC-1967 beacon slot.
    function upgradeAuthorities() external view returns (address[] memory a) {
        address beacon;
        assembly {
            beacon := sload(0xa3f0ad74e5423aebfd80d3ef4346578335a9a72aeaee59ff6cb3582b35133d50)
        }
        a = new address[](1);
        a[0] = beacon == address(0) ? address(0) : _ownerOf(beacon);
    }

    function _ownerOf(address c) private view returns (address o) {
        (bool ok, bytes memory r) = c.staticcall(abi.encodeWithSignature("owner()"));
        if (ok && r.length >= 32) o = abi.decode(r, (address));
    }

    /// room for new variables in later versions
    uint256[45] private __gap;
}
