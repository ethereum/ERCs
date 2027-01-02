// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {IBondModule} from "../interfaces/IModules.sol";
import {IRecruitmentRegistry} from "../interfaces/IRecruitmentRegistry.sol";

/// @title  NativeBondModule — a flat native-currency bond per placement.
/// @notice The candidate deposits for its own placement in a round before delivery; the kernel
///         locks the deposit at delivery and releases it when the placement is superseded or its
///         call retired. A deposit is accepted only from the placement's own account: the module
///         derives the placement id from the round and the caller, so no other account can open,
///         occupy or withdraw the deposit of a placement. A breach authority may slash a locked bond
///         only for a breach kind enumerated at deployment, after an objection window; the slashed
///         amount goes to the beneficiary named at deployment. Anything not locked can be reclaimed
///         by the depositor at any time, which clears the deposit record entirely. The module is the
///         authority on amounts; the kernel records only that it locked.
contract NativeBondModule is IBondModule {
    error NBM_NotKernel();
    error NBM_Insufficient();
    error NBM_NotDepositor();
    error NBM_Locked();
    error NBM_NotLocked();
    error NBM_NotBreachAuthority();
    error NBM_UnknownBreach();
    error NBM_ObjectionOpen();
    error NBM_AlreadySlashing();
    error NBM_TransferFailed();

    event Deposited(bytes32 indexed placementId, address indexed account, uint256 amount);
    event Locked(bytes32 indexed placementId, address indexed account, uint256 amount);
    event Released(bytes32 indexed placementId, address indexed account, uint256 amount);
    event SlashProposed(bytes32 indexed placementId, bytes32 breachKind, bytes32 evidenceRef, uint64 executableAt);
    event Slashed(bytes32 indexed placementId, bytes32 breachKind, uint256 amount, address beneficiary);
    event Reclaimed(bytes32 indexed placementId, address indexed account, uint256 amount);

    address public immutable kernel;
    address public immutable breachAuthority;
    address public immutable beneficiary;
    uint256 public immutable requirement;   // wei required per placement
    uint64  public immutable objectionWindow;

    mapping(bytes32 => bool) public breachKinds;        // enumerated at deployment
    mapping(bytes32 => address) public depositorOf;
    mapping(bytes32 => uint256) public depositOf;
    mapping(bytes32 => bool) public locked;
    mapping(bytes32 => uint64) public slashExecutableAt;
    mapping(bytes32 => bytes32) public slashKind;

    constructor(address kernel_, address breachAuthority_, address beneficiary_, uint256 requirement_,
                uint64 objectionWindow_, bytes32[] memory kinds)
    {
        kernel = kernel_; breachAuthority = breachAuthority_; beneficiary = beneficiary_;
        requirement = requirement_; objectionWindow = objectionWindow_;
        for (uint256 i = 0; i < kinds.length; i++) breachKinds[kinds[i]] = true;
    }

    /// @notice Deposit for the caller's own placement in `roundId`. The placement id is the
    ///         kernel's `placementIdOf(roundId, msg.sender)`, so a deposit can only ever be made for
    ///         the account that will be seated; it may be made before the account assents.
    function deposit(bytes32 roundId) external payable returns (bytes32 placementId) {
        placementId = IRecruitmentRegistry(kernel).placementIdOf(roundId, msg.sender);
        depositorOf[placementId] = msg.sender;
        depositOf[placementId] += msg.value;
        emit Deposited(placementId, msg.sender, msg.value);
    }

    function lock(bytes32 placementId, address account, bytes32) external {
        if (msg.sender != kernel) revert NBM_NotKernel();
        if (depositorOf[placementId] != account || depositOf[placementId] < requirement) revert NBM_Insufficient();
        locked[placementId] = true;
        emit Locked(placementId, account, depositOf[placementId]);
    }

    function release(bytes32 placementId) external {
        if (msg.sender != kernel) revert NBM_NotKernel();
        if (!locked[placementId]) return;
        locked[placementId] = false;
        delete slashExecutableAt[placementId]; delete slashKind[placementId];
        emit Released(placementId, depositorOf[placementId], depositOf[placementId]);
    }

    function proposeSlash(bytes32 placementId, bytes32 breachKind, bytes32 evidenceRef) external {
        if (msg.sender != breachAuthority) revert NBM_NotBreachAuthority();
        if (!breachKinds[breachKind]) revert NBM_UnknownBreach();
        if (!locked[placementId]) revert NBM_NotLocked();
        if (slashExecutableAt[placementId] != 0) revert NBM_AlreadySlashing();
        slashExecutableAt[placementId] = uint64(block.timestamp) + objectionWindow;
        slashKind[placementId] = breachKind;
        emit SlashProposed(placementId, breachKind, evidenceRef, slashExecutableAt[placementId]);
    }

    function executeSlash(bytes32 placementId) external {
        uint64 at = slashExecutableAt[placementId];
        if (at == 0 || !locked[placementId]) revert NBM_NotLocked();
        if (block.timestamp < at) revert NBM_ObjectionOpen();
        uint256 amount = depositOf[placementId] < requirement ? depositOf[placementId] : requirement;
        depositOf[placementId] -= amount;
        locked[placementId] = false;
        bytes32 kind = slashKind[placementId];
        delete slashExecutableAt[placementId]; delete slashKind[placementId];
        (bool ok,) = beneficiary.call{value: amount}("");
        if (!ok) revert NBM_TransferFailed();
        emit Slashed(placementId, kind, amount, beneficiary);
    }

    function reclaim(bytes32 placementId) external {
        if (depositorOf[placementId] != msg.sender) revert NBM_NotDepositor();
        if (locked[placementId]) revert NBM_Locked();
        uint256 amount = depositOf[placementId];
        depositOf[placementId] = 0;
        delete depositorOf[placementId];
        (bool ok,) = msg.sender.call{value: amount}("");
        if (!ok) revert NBM_TransferFailed();
        emit Reclaimed(placementId, msg.sender, amount);
    }

    function lockedOf(bytes32 placementId) external view returns (uint256) {
        return locked[placementId] ? depositOf[placementId] : 0;
    }

    function supportsInterface(bytes4 id) external pure returns (bool) {
        return id == type(IBondModule).interfaceId || id == 0x01ffc9a7;
    }
}
