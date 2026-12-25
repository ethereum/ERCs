// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {STRTypes as T} from "../STRTypes.sol";
import {IScreeningModule} from "../interfaces/IModules.sol";

/// @title  ListScreen — a screening module whose verdicts an operator records per account.
/// @notice The simplest automatic screen: an operator (a reviewer, a committee's executor, a
///         bridge from an off-chain credential check) records PASS, FAIL or DEFERRED for an account,
///         with a reason reference; unknown accounts are DEFERRED with reason `unknown`. Verdicts
///         are read live, so a DEFERRED assent can be re-screened once the operator has decided.
contract ListScreen is IScreeningModule {
    error LS_NotOperator();

    event VerdictSet(address indexed account, T.Screen verdict, bytes32 reasonRef);

    address public immutable operator;
    mapping(address => T.Screen) public verdict;
    mapping(address => bytes32) public reason;

    constructor(address operator_) { operator = operator_; }

    function setVerdict(address account, T.Screen v, bytes32 reasonRef) external {
        if (msg.sender != operator) revert LS_NotOperator();
        verdict[account] = v; reason[account] = reasonRef;
        emit VerdictSet(account, v, reasonRef);
    }

    function screen(bytes32, bytes32, address account, bytes32) external view returns (T.Screen v, bytes32 reasonRef) {
        v = verdict[account];
        if (v == T.Screen.PENDING) return (T.Screen.DEFERRED, keccak256("str.screen.unknown"));
        return (v, reason[account]);
    }

    function supportsInterface(bytes4 id) external pure returns (bool) {
        return id == type(IScreeningModule).interfaceId || id == 0x01ffc9a7;
    }
}
