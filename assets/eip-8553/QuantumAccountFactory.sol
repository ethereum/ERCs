// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {BeaconProxy} from "@openzeppelin/contracts/proxy/beacon/BeaconProxy.sol";
import {Create2} from "@openzeppelin/contracts/utils/Create2.sol";
import {QuantumAccount} from "./QuantumAccount.sol";

/// Makes Quantum Accounts (reference implementation): one per owner wallet, a BeaconProxy at a
/// CREATE2 address that depends only on the owner. So `accountOf(owner)` is known before the account exists: the
/// wallet shows it, funds can arrive there first, and the first key (whose context includes the account's address) can
/// be computed before `create`.
///
/// Only the owner creates its own account (msg.sender), and the account is initialized in the same transaction that
/// deploys it, so nobody can set someone else's first key.
contract QuantumAccountFactory {
    address public immutable BEACON;

    event AccountCreated(address indexed owner, address indexed account, bytes32 key0);

    error AlreadyCreated();

    constructor(address beacon) {
        BEACON = beacon;
    }

    function _salt(address owner) private pure returns (bytes32) {
        return bytes32(uint256(uint160(owner)));
    }

    function _initCode() private view returns (bytes memory) {
        return abi.encodePacked(type(BeaconProxy).creationCode, abi.encode(BEACON, bytes("")));
    }

    /// The account of `owner`, whether or not it exists yet.
    function accountOf(address owner) public view returns (address) {
        return Create2.computeAddress(_salt(owner), keccak256(_initCode()));
    }

    function exists(address owner) public view returns (bool) {
        return accountOf(owner).code.length != 0;
    }

    /// Create the sender's account with its first one-time key (key #0 of its phrase, under the account's context).
    function create(bytes32 key0) external returns (address account) {
        if (exists(msg.sender)) revert AlreadyCreated();
        account = Create2.deploy(0, _salt(msg.sender), _initCode());
        QuantumAccount(payable(account)).initialize(msg.sender, key0);
        emit AccountCreated(msg.sender, account, key0);
    }
}
