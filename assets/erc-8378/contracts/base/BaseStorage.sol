// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "../interfaces/spec/IERC8378.sol";

abstract contract BaseStorage {
    // ====== CONSTANTS ======

    uint256 internal constant STORAGE_SLOT =
        0x1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef;

    enum AccountType {
        Normal,
        Super
    }

    struct Allowance {
        uint256 total;
        uint256 sub;
        uint48 subId;
        bool oneOff;
        uint64 committedUntil;
    }

    // ====== ABSTRACT STORAGE ACCESSORS ======

    function _numberOfParams() internal pure virtual returns (uint8);

    function _name() internal view virtual returns (string storage);
    function _symbol() internal view virtual returns (string storage);
    function _totalSupply() internal view virtual returns (uint256);
    function _setTotalSupply(uint256 value) internal virtual;

    function _paramConfig()
        internal
        view
        virtual
        returns (IERC8378.ParamConfig[] storage);

    function _allowance(
        address owner,
        address spender
    ) internal view virtual returns (Allowance storage);

    function _accountType(
        address account
    ) internal view virtual returns (AccountType);
    function _totalBalance(
        address account
    ) internal view virtual returns (uint256);
    function _subBalance(
        address account,
        uint48 subId
    ) internal view virtual returns (uint256);
    function _subsCount(address account) internal view virtual returns (uint48);

    function _param(
        address account,
        uint48 subId,
        uint8 index
    ) internal view virtual returns (uint64);

    function _setParam(
        address account,
        uint48 subId,
        uint8 index,
        uint64 value
    ) internal virtual;

    function _convertAccountToSuper(address account) internal virtual;
    function _pushSubAccount(
        address account
    ) internal virtual returns (uint48 newSubId);
    function _setAccountAndSubBalance(
        address account,
        uint48 subId,
        uint256 newSubBalance,
        uint256 oldSubBalance
    ) internal virtual;

    function _engine() internal view virtual returns (address);
    function _setEngine(address engine_) internal virtual;

    function _onAllowanceTotalChanged(
        address,
        uint256,
        uint256
    ) internal virtual;
}
