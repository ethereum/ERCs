// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "../base/BasePermissions.sol";
import "../interfaces/spec/IERC8378.sol";
import "../interfaces/spec/IERC8378Permissions.sol";

abstract contract Storage is BasePermissionsStorage {
    // ====== CONSTANTS ======

    uint8 internal constant NUMBER_OF_PARAMS = 3;

    // ====== STRUCTS ======

    struct Account {
        AccountType accountType;
        uint256 balance;
        uint64[NUMBER_OF_PARAMS] parameters;
    }

    struct SubAccount {
        uint256 balance;
        uint64[NUMBER_OF_PARAMS] parameters;
    }

    struct SuperAccount {
        SubAccount[] subs;
        uint48 subsCount;
    }

    // ====== APP STORAGE ======

    struct AppStorage {
        // ERC-20
        string name;
        string symbol;
        uint256 totalSupply;
        // Parametric
        IERC8378.ParamConfig[] paramConfig;
        mapping(address => Account) accounts;
        mapping(address => SuperAccount) supers;
        mapping(address => mapping(address => Allowance)) allowances;
        mapping(address => mapping(uint48 => mapping(uint8 => IERC8378Permissions.Permission))) permissions;
        // Agentic-specific
        address engine;
        uint64 upperSpeedLimit;
        uint64 upperQualityLimit;
        mapping(address => uint64) nonZeroSpenderCounts;
    }

    // ====== STORAGE SLOT ======

    function _s() internal pure returns (AppStorage storage s) {
        assembly ("memory-safe") {
            s.slot := STORAGE_SLOT
        }
    }

    // ====== BASE STORAGE OVERRIDES ======

    function _numberOfParams() internal pure override returns (uint8) {
        return NUMBER_OF_PARAMS;
    }

    function _name() internal view override returns (string storage) {
        return _s().name;
    }

    function _symbol() internal view override returns (string storage) {
        return _s().symbol;
    }

    function _totalSupply() internal view override returns (uint256) {
        return _s().totalSupply;
    }

    function _setTotalSupply(uint256 value) internal override {
        _s().totalSupply = value;
    }

    function _paramConfig()
        internal
        view
        override
        returns (IERC8378.ParamConfig[] storage)
    {
        return _s().paramConfig;
    }

    function _allowance(
        address owner,
        address spender
    ) internal view override returns (Allowance storage) {
        return _s().allowances[owner][spender];
    }

    function _accountType(
        address account
    ) internal view override returns (AccountType) {
        return _s().accounts[account].accountType;
    }

    function _totalBalance(
        address account
    ) internal view override returns (uint256) {
        return _s().accounts[account].balance;
    }

    function _subBalance(
        address account,
        uint48 subId
    ) internal view override returns (uint256) {
        AppStorage storage s = _s();
        if (s.accounts[account].accountType == AccountType.Super) {
            return s.supers[account].subs[subId].balance;
        }
        return s.accounts[account].balance;
    }

    function _subsCount(
        address account
    ) internal view override returns (uint48) {
        return _s().supers[account].subsCount;
    }

    function _param(
        address account,
        uint48 subId,
        uint8 index
    ) internal view override returns (uint64) {
        AppStorage storage s = _s();
        if (s.accounts[account].accountType == AccountType.Super) {
            return s.supers[account].subs[subId].parameters[index];
        }
        return s.accounts[account].parameters[index];
    }

    function _setParam(
        address account,
        uint48 subId,
        uint8 index,
        uint64 value
    ) internal override {
        AppStorage storage s = _s();
        if (s.accounts[account].accountType == AccountType.Super) {
            s.supers[account].subs[subId].parameters[index] = value;
        } else {
            s.accounts[account].parameters[index] = value;
        }
    }

    function _convertAccountToSuper(address account) internal override {
        AppStorage storage s = _s();
        Account storage acc = s.accounts[account];
        acc.accountType = AccountType.Super;

        SubAccount memory sub;
        sub.balance = acc.balance;
        for (uint8 i = 0; i < NUMBER_OF_PARAMS; i++) {
            sub.parameters[i] = acc.parameters[i];
            acc.parameters[i] = 0;
        }
        s.supers[account].subs.push(sub);
        s.supers[account].subsCount = 1;
    }

    function _pushSubAccount(
        address account
    ) internal override returns (uint48 newSubId) {
        SuperAccount storage superAcc = _s().supers[account];
        SubAccount memory newSub;
        superAcc.subs.push(newSub);
        superAcc.subsCount = uint48(superAcc.subs.length);
        return superAcc.subsCount - 1;
    }

    function _setAccountAndSubBalance(
        address account,
        uint48 subId,
        uint256 newSubBalance,
        uint256 oldSubBalance
    ) internal override {
        AppStorage storage s = _s();
        if (s.accounts[account].accountType == AccountType.Super) {
            s.supers[account].subs[subId].balance = newSubBalance;
            if (newSubBalance >= oldSubBalance) {
                s.accounts[account].balance += newSubBalance - oldSubBalance;
            } else {
                s.accounts[account].balance -= oldSubBalance - newSubBalance;
            }
        } else {
            s.accounts[account].balance = newSubBalance;
        }
    }

    function _engine() internal view override returns (address) {
        return _s().engine;
    }

    function _setEngine(address engine_) internal override {
        _s().engine = engine_;
    }

    function _permission(
        address account,
        uint48 subId,
        uint8 paramIndex
    ) internal view override returns (IERC8378Permissions.Permission storage) {
        return _s().permissions[account][subId][paramIndex];
    }

    function _onAllowanceTotalChanged(
        address owner,
        uint256 prevTotal,
        uint256 nextTotal
    ) internal override {
        if (prevTotal == 0 && nextTotal > 0) {
            _s().nonZeroSpenderCounts[owner] += 1;
        } else if (prevTotal > 0 && nextTotal == 0) {
            _s().nonZeroSpenderCounts[owner] -= 1;
        }
    }
}
