// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC8527} from "../ERC8527.sol";
import {ERC8527Freezable} from "../extensions/ERC8527Freezable.sol";
import {ERC8527Classified} from "../extensions/ERC8527Classified.sol";
import {ERC8527Allowlist} from "../extensions/ERC8527Allowlist.sol";
import {ERC8527Acceptance} from "../extensions/ERC8527Acceptance.sol";
import {ERC8527Consolidation} from "../extensions/ERC8527Consolidation.sol";
import {ERC8527Tidy} from "../extensions/ERC8527Tidy.sol";
import {ERC8527HoldingsStack} from "../holdings/ERC8527HoldingsStack.sol";

/// @title ERC8527ExampleToken
/// @notice One concrete token that combines the core with the freezing extension, the classification
///         extension with the example allowlist class, the acceptance check, open defragmentation and the
///         tidying entry point `tidySlices`, on the slice stack with the default selection rule.
///         It has no burn module and does not implement the on-behalf defragmentation extension. A single
///         admin mints, describes reasons, defines classes, sets permitted recipients and classes, and is
///         the only caller that can freeze, unfreeze and execute forced operations.
///
///         This is an example for reading. It is not audited, and its single admin is not a recommendation
///         of a permission model.
///
///         Its runtime code is within the 24,576-byte limit of EIP-170 (solc 0.8.36, optimizer on, 200 runs)
///         once the libraries it uses are deployed and linked; the sizes are listed in the package README.
///         It is included so that a reader has one concrete token showing how the modules are combined and
///         which overrides the combination needs.
contract ERC8527ExampleToken is
    ERC8527Freezable,
    ERC8527Allowlist,
    ERC8527Acceptance,
    ERC8527Consolidation,
    ERC8527Tidy,
    ERC8527HoldingsStack
{
    /// @notice The caller is not the admin.
    error NotAdmin(address caller);

    event AdminTransferred(address indexed previousAdmin, address indexed newAdmin);

    address public admin;

    modifier onlyAdmin() {
        _checkAdmin(msg.sender);
        _;
    }

    /// @dev Keeps the core's default `decimals()` (18). Selection window 0 is the default selection rule.
    constructor(string memory name_, string memory symbol_, address admin_)
        ERC8527(name_, symbol_)
        ERC8527HoldingsStack(0)
    {
        admin = admin_;
        emit AdminTransferred(address(0), admin_);
    }

    function transferAdmin(address newAdmin) external onlyAdmin {
        emit AdminTransferred(admin, newAdmin);
        admin = newAdmin;
    }

    // Issuance. Both are restricted issuance, so the recipient is not queried by the acceptance check.

    function mint(address to, uint256 value) external onlyAdmin returns (uint256 start) {
        return _mint(to, value);
    }

    function mintWithClass(address to, uint256 value, bytes32 classId) external onlyAdmin returns (uint256 start) {
        return _mintWithClass(to, value, classId);
    }

    // Reasons and classes.

    /// @notice Registers or changes the description of a freeze reason. A reason needs a name before use.
    function setReasonInfo(bytes32 reason, string calldata name_, string calldata uri) external onlyAdmin {
        _setReasonInfo(reason, name_, uri);
    }

    /// @notice Defines or redefines an allowlist class: its units can only go to its permitted recipients.
    function defineAllowlistClass(bytes32 classId, string calldata name_, string calldata uri) external onlyAdmin {
        _defineAllowlistClass(classId, name_, uri);
    }

    function setPermittedRecipient(bytes32 classId, address account, bool permitted) external onlyAdmin {
        _setDesignatedRecipient(classId, account, permitted);
    }

    /// @notice Sets the class of the `amount` serials starting at `start`; zero is the default class.
    function setClass(uint256 start, uint256 amount, bytes32 classId) external onlyAdmin {
        _setClass(start, amount, classId);
    }

    // Authorization of the freezing extension. The freezing extension checks canFreeze and canUnfreeze
    // against the caller of every freeze and release; forced operations are checked by _authorizeForced.

    function canFreeze(bytes32, address account) public view override returns (bool) {
        return account == admin;
    }

    function canUnfreeze(bytes32, address account) public view override returns (bool) {
        return account == admin;
    }

    function _authorizeForced(address caller, address, address) internal view override {
        _checkAdmin(caller);
    }

    function _checkAdmin(address caller) private view {
        if (caller != admin) revert NotAdmin(caller);
    }

    // Defragmentation keeps the module's defaults: any holder, at least 1 group, no slice threshold.
    // A real token should override _minConsolidationSlices and _consolidationThreshold
    // (see "Costs of defragmentation" in the draft).

    // The overrides below only resolve the linearization.

    function supportsInterface(bytes4 interfaceId)
        public
        view
        override(ERC8527, ERC8527Freezable, ERC8527Classified, ERC8527Acceptance)
        returns (bool)
    {
        return super.supportsInterface(interfaceId);
    }

    function defragmentSlices(uint256[] calldata starts, uint256[] calldata amounts)
        public
        override(ERC8527, ERC8527Consolidation)
        returns (uint256)
    {
        return super.defragmentSlices(starts, amounts);
    }

    function consolidatedSpanAt(uint256 serial)
        public
        view
        override(ERC8527, ERC8527Consolidation)
        returns (bool, uint256, uint256)
    {
        return super.consolidatedSpanAt(serial);
    }

    function _hasRestrictions() internal view override(ERC8527, ERC8527Freezable, ERC8527Classified) returns (bool) {
        return super._hasRestrictions();
    }

    function _segmentAt(uint256 serial)
        internal
        view
        override(ERC8527, ERC8527Freezable, ERC8527Classified)
        returns (uint256, uint256, bytes32)
    {
        return super._segmentAt(serial);
    }

    function _pileUsable(bytes32 pile, address from, address to)
        internal
        view
        override(ERC8527, ERC8527Classified)
        returns (bool)
    {
        return super._pileUsable(pile, from, to);
    }

    function _checkAcceptance(address from, address to, uint256 value, uint256 slices)
        internal
        view
        override(ERC8527, ERC8527Acceptance)
    {
        super._checkAcceptance(from, to, value, slices);
    }

    function _successorPieces(uint256 start, uint256 end)
        internal
        view
        override(ERC8527, ERC8527Consolidation)
        returns (uint256[] memory, uint256[] memory)
    {
        return super._successorPieces(start, end);
    }

    function _afterConsolidation(uint256 newStart, uint256 amount, bytes32 pile)
        internal
        override(ERC8527, ERC8527Classified)
    {
        super._afterConsolidation(newStart, amount, pile);
    }
}
