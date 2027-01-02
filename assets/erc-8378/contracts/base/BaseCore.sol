// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import "../interfaces/spec/IERC8378.sol";
import "./BaseStorage.sol";

abstract contract BaseCore is BaseStorage {
    // ====== MODIFIERS ======

    modifier onlyNormal(address account) {
        require(
            _accountType(account) == AccountType.Normal,
            "Not normal account"
        );
        _;
    }

    modifier onlySuper(address account) {
        require(
            _accountType(account) == AccountType.Super,
            "Not super account"
        );
        _;
    }

    modifier onlyValidSub(address account, uint48 subId) {
        if (subId > 0) {
            require(
                _accountType(account) == AccountType.Super,
                "Not super account"
            );
            require(subId < _subsCount(account), "Sub-account doesn't exist");
        }
        _;
    }

    // ====== ERC-20 FUNCTIONS ======

    function name() external view returns (string memory) {
        return _name();
    }

    function symbol() external view returns (string memory) {
        return _symbol();
    }

    function decimals() external pure returns (uint8) {
        return 18;
    }

    function totalSupply() external view returns (uint256) {
        return _totalSupply();
    }

    function balanceOf(address account) external view returns (uint256) {
        return _totalBalance(account);
    }

    function allowance(
        address owner,
        address spender
    ) external view returns (uint256) {
        return _allowance(owner, spender).total;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        address owner = msg.sender;
        Allowance storage al = _allowance(owner, spender);
        uint256 prevTotal = al.total;
        if (al.committedUntil < block.timestamp) {
            al.committedUntil = 0;
        } else {
            require(amount > al.sub, "Committed allowance can't be reduced");
        }
        al.total = amount;
        if (al.sub > amount) al.sub = amount;
        if (amount == 0) {
            al.subId = 0;
            al.oneOff = false;
            al.committedUntil = 0;
        }
        _onAllowanceTotalChanged(owner, prevTotal, al.total);
        emit IERC20.Approval(owner, spender, amount);
        return true;
    }

    // ====== SUB-ACCOUNT MANAGEMENT ======

    function convertToSuper() external onlyNormal(msg.sender) returns (bool) {
        address account = msg.sender;
        _convertAccountToSuper(account);

        emit IERC8378.AccountConvertedToSuper(account);
        emit IERC8378.SubAccountCreated(account, 0);
        return true;
    }

    function createSubAccount()
        external
        onlySuper(msg.sender)
        returns (uint48)
    {
        address account = msg.sender;
        uint48 newSubId = _pushSubAccount(account);

        emit IERC8378.SubAccountCreated(account, newSubId);
        return newSubId;
    }

    function isSuperAccount(address account) external view returns (bool) {
        return _accountType(account) == AccountType.Super;
    }

    function subsCountOf(address account) external view returns (uint48) {
        if (_accountType(account) == AccountType.Super) {
            return _subsCount(account);
        }
        return 0;
    }

    function parametricBalanceOf(
        address account,
        uint48 subId
    ) external view onlyValidSub(account, subId) returns (uint256) {
        return _subBalance(account, subId);
    }

    // ====== PARAMETRIC ALLOWANCES ======

    function approveForSub(
        uint48 ownerSubId,
        address spender,
        uint256 amount,
        bool oneOff,
        uint64 committedUntil
    )
        external
        onlySuper(msg.sender)
        onlyValidSub(msg.sender, ownerSubId)
        returns (bool)
    {
        address owner = msg.sender;
        require(_subsCount(owner) > 1, "Single sub-account");

        if (ownerSubId == 0) {
            require(amount == 0, "SubId 0 requires zero amount");
            require(!oneOff, "SubId 0 requires false oneOff");
            require(committedUntil == 0, "SubId 0 doesn't accept commitment");
        } else {
            if (oneOff)
                require(amount > 0, "OneOff requires positive sub allowance");
        }
        if (committedUntil > 0) {
            require(amount > 0, "Commitment requires positive sub allowance");
            require(committedUntil > block.timestamp, "Invalid commitment");
        }

        Allowance storage al = _allowance(owner, spender);
        uint256 prevTotal = al.total;

        if (al.committedUntil >= block.timestamp) {
            require(
                ownerSubId == al.subId,
                "Committed allowance can't be changed"
            );
            require(amount > al.sub, "Committed allowance can't be reduced");
        } else {
            al.oneOff = oneOff;
            al.committedUntil = committedUntil;
        }

        al.subId = ownerSubId;
        if (amount < al.sub) al.total = (al.total - al.sub) + amount;
        al.sub = amount;
        if (amount > al.total) al.total = amount;

        _onAllowanceTotalChanged(owner, prevTotal, al.total);

        emit IERC8378.ApprovalForSub(
            owner,
            ownerSubId,
            spender,
            amount,
            oneOff,
            committedUntil
        );
        return true;
    }

    function subAllowance(
        address owner,
        address spender
    ) external view returns (uint48, uint256, bool, uint64) {
        Allowance storage al = _allowance(owner, spender);
        return (al.subId, al.sub, al.oneOff, al.committedUntil);
    }

    function allowanceOf(
        address owner,
        uint48 subId,
        address spender
    ) external view onlyValidSub(owner, subId) returns (uint256, bool, uint64) {
        Allowance storage al = _allowance(owner, spender);
        if (al.subId == subId && subId > 0) {
            return (al.sub, al.oneOff, al.committedUntil);
        }
        return (al.total - al.sub, false, 0);
    }

    // ====== PARAMETER GETTERS ======

    function parameterOf(
        address account,
        uint48 subId,
        uint8 paramIndex
    ) external view onlyValidSub(account, subId) returns (uint64) {
        require(paramIndex < _numberOfParams(), "Invalid param index");
        return _param(account, subId, paramIndex);
    }

    function allParametersOf(
        address account,
        uint48 subId
    ) external view onlyValidSub(account, subId) returns (uint64[] memory) {
        uint8 count = _numberOfParams();
        uint64[] memory params = new uint64[](count);
        for (uint8 i = 0; i < count; i++) {
            params[i] = _param(account, subId, i);
        }
        return params;
    }
}
