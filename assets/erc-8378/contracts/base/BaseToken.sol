// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import "../interfaces/spec/IERC8378.sol";
import "./BaseStorage.sol";

interface IOwnable {
    function owner() external view returns (address);
}

abstract contract BaseToken is BaseStorage {
    // ====== MODIFIERS ======

    modifier onlyEngine() {
        require(msg.sender == _engine(), "Not engine");
        _;
    }

    modifier onlyRouterOwner() {
        require(msg.sender == IOwnable(address(this)).owner(), "Not owner");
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

    // ====== PARAMS QUERIES ======

    function paramConfig()
        external
        view
        returns (IERC8378.ParamConfig[] memory)
    {
        return _paramConfig();
    }

    // ====== TRANSFER FUNCTIONS ======

    function transfer(address to, uint256 amount) external returns (bool) {
        return _parametricTransfer(msg.sender, 0, to, 0, amount);
    }

    function transferFrom(
        address from,
        address to,
        uint256 amount
    ) external returns (bool) {
        _spendAllowance(from, msg.sender, amount);
        return _parametricTransfer(from, 0, to, 0, amount);
    }

    function parametricTransfer(
        uint48 fromSubId,
        address to,
        uint48 toSubId,
        uint256 amount
    )
        external
        onlyValidSub(msg.sender, fromSubId)
        onlyValidSub(to, toSubId)
        returns (bool)
    {
        return _parametricTransfer(msg.sender, fromSubId, to, toSubId, amount);
    }

    function parametricTransferFrom(
        address from,
        uint48 fromSubId,
        address to,
        uint48 toSubId,
        uint256 amount
    )
        external
        onlyValidSub(from, fromSubId)
        onlyValidSub(to, toSubId)
        returns (bool)
    {
        address spender = msg.sender;
        require(
            _sufficientAllowanceForSub(from, spender, fromSubId, amount),
            "Insufficient allowance"
        );
        _spendParametricAllowance(from, spender, fromSubId, amount);
        return _parametricTransfer(from, fromSubId, to, toSubId, amount);
    }

    // ====== INTERNAL MINT / BURN / TRANSFER ======

    function _mintInternal(
        address to,
        uint256 amount,
        bytes memory mintData
    ) internal {
        require(to != address(0), "Mint to zero");
        require(amount > 0, "Void amount");

        uint64[] memory mintParams = _decodeMintDataToArray(mintData);
        _beforeMint(to, mintParams);

        uint256 oldBalance = _subBalance(to, 0);
        uint256 newBalance = _applyMintParametersAndComputeNewBalance(
            to,
            amount,
            mintData,
            oldBalance
        );

        _setAccountAndSubBalance(to, 0, newBalance, oldBalance);
        if (newBalance >= oldBalance) {
            _setTotalSupply(_totalSupply() + (newBalance - oldBalance));
        } else {
            _setTotalSupply(_totalSupply() - (oldBalance - newBalance));
        }

        uint64[] memory resultingParams = _getParams(to, 0);
        int256 creditAmount = int256(newBalance) - int256(oldBalance);

        _emitParametricTransferEvent(
            address(0),
            0,
            to,
            0,
            amount,
            creditAmount,
            mintParams,
            resultingParams,
            false
        );
        emit IERC20.Transfer(address(0), to, amount);
    }

    function _burnInternal(
        address from,
        uint48 fromSubId,
        uint256 amount
    ) internal {
        require(from != address(0), "Burn from zero");
        require(amount > 0, "Void amount");

        uint256 fromBalance = _subBalance(from, fromSubId);
        require(fromBalance >= amount, "Insufficient balance");

        uint64[] memory initialParams = _getParams(from, fromSubId);

        _applyBurnParameters(from, fromSubId, amount, fromBalance);

        _setAccountAndSubBalance(
            from,
            fromSubId,
            fromBalance - amount,
            fromBalance
        );
        _setTotalSupply(_totalSupply() - amount);

        uint64[] memory resultingParams = _getParams(from, fromSubId);

        _emitParametricTransferEvent(
            from,
            fromSubId,
            address(0),
            0,
            amount,
            0,
            initialParams,
            resultingParams,
            false
        );
        emit IERC20.Transfer(from, address(0), amount);
    }

    function _parametricTransfer(
        address from,
        uint48 fromSubId,
        address to,
        uint48 toSubId,
        uint256 amount
    ) internal returns (bool) {
        require(from != address(0), "ERC20: transfer from zero");
        require(to != address(0), "ERC20: transfer to zero");

        uint256 fromBalance = _subBalance(from, fromSubId);
        require(fromBalance >= amount, "Insufficient balance");

        uint64[] memory incomingParams = _getParams(from, fromSubId);

        // Self-transfer short-circuit
        if (from == to && fromSubId == toSubId) {
            _emitParametricTransferEvent(
                from,
                fromSubId,
                to,
                toSubId,
                amount,
                int256(amount),
                incomingParams,
                incomingParams,
                true
            );
            emit IERC20.Transfer(from, to, amount);
            return true;
        }

        // Pre-transfer hook (e.g., permissions)
        _beforeParametricTransfer(
            from,
            fromSubId,
            to,
            toSubId,
            amount,
            incomingParams
        );

        // Zero-value transfer: enforce immutable checks, skip mutations & balance updates
        if (amount == 0) {
            _checkImmutableConflict(from, fromSubId, to, toSubId);
            uint64[] memory unchangedParams = _getParams(to, toSubId);
            _emitParametricTransferEvent(
                from,
                fromSubId,
                to,
                toSubId,
                0,
                0,
                incomingParams,
                unchangedParams,
                false
            );
            emit IERC20.Transfer(from, to, 0);
            return true;
        }

        uint256 oldToBalance = _subBalance(to, toSubId);
        uint256 newToBalance = _updateTransferParametersAndComputeNewBalance(
            from,
            fromSubId,
            to,
            toSubId,
            amount,
            fromBalance,
            oldToBalance
        );

        _setAccountAndSubBalance(
            from,
            fromSubId,
            fromBalance - amount,
            fromBalance
        );
        _setAccountAndSubBalance(to, toSubId, newToBalance, oldToBalance);
        uint256 supply = _totalSupply() - amount;
        if (newToBalance >= oldToBalance) {
            _setTotalSupply(supply + (newToBalance - oldToBalance));
        } else {
            _setTotalSupply(supply - (oldToBalance - newToBalance));
        }

        uint64[] memory resultingParams = _getParams(to, toSubId);
        int256 creditAmount = int256(newToBalance) - int256(oldToBalance);

        _emitParametricTransferEvent(
            from,
            fromSubId,
            to,
            toSubId,
            amount,
            creditAmount,
            incomingParams,
            resultingParams,
            false
        );
        emit IERC20.Transfer(from, to, amount);

        return true;
    }

    // ====== ALLOWANCE SPENDING HELPERS ======

    function _sufficientAllowanceForSub(
        address owner,
        address spender,
        uint48 fromSubId,
        uint256 amount
    ) private view returns (bool) {
        Allowance storage al = _allowance(owner, spender);
        if (fromSubId == al.subId && fromSubId > 0) {
            return al.sub >= amount;
        }
        return al.total - al.sub >= amount;
    }

    function _spendAllowance(
        address owner,
        address spender,
        uint256 value
    ) private {
        if (value == 0) return;
        if (_accountType(owner) == AccountType.Super) {
            _spendParametricAllowance(owner, spender, 0, value);
        } else {
            Allowance storage al = _allowance(owner, spender);
            uint256 prevTotal = al.total;
            if (prevTotal != type(uint256).max) {
                require(prevTotal >= value, "Insufficient general allowance");
                al.total = prevTotal - value;
                _onAllowanceTotalChanged(owner, prevTotal, al.total);
            }
        }
    }

    function _spendParametricAllowance(
        address owner,
        address spender,
        uint48 fromSubId,
        uint256 amount
    ) private {
        if (amount == 0) return;
        Allowance storage al = _allowance(owner, spender);
        uint256 prevTotal = al.total;
        if (al.committedUntil < block.timestamp) al.committedUntil = 0;

        if (fromSubId == al.subId && fromSubId > 0) {
            require(al.sub >= amount, "Insufficient sub-allowance");
            uint256 spend = al.oneOff ? al.sub : amount;
            al.sub -= spend;
            al.total -= spend;
            if (al.oneOff) {
                al.oneOff = false;
                al.committedUntil = 0;
            }
        } else {
            uint256 general = al.total - al.sub;
            require(general >= amount, "Insufficient general allowance");
            if (al.total != type(uint256).max) {
                al.total -= amount;
            }
        }
        _onAllowanceTotalChanged(owner, prevTotal, al.total);
    }

    // ====== COMMON HELPERS ======

    function _getParams(
        address account,
        uint48 subId
    ) internal view returns (uint64[] memory) {
        uint8 count = _numberOfParams();
        uint64[] memory params = new uint64[](count);
        for (uint8 i = 0; i < count; i++) {
            params[i] = _param(account, subId, i);
        }
        return params;
    }

    function _emitParametricTransferEvent(
        address from,
        uint48 fromSubId,
        address to,
        uint48 toSubId,
        uint256,
        int256 creditAmount,
        uint64[] memory,
        uint64[] memory resultingParams,
        bool
    ) internal virtual {
        emit IERC8378.ParametricTransfer(
            from,
            fromSubId,
            to,
            toSubId,
            uint256(creditAmount),
            resultingParams
        );
    }

    // ====== VIRTUAL PARAMETER HOOKS ======

    function _beforeMint(
        address to,
        uint64[] memory mintParams
    ) internal virtual {}

    function _beforeParametricTransfer(
        address from,
        uint48 fromSubId,
        address to,
        uint48 toSubId,
        uint256 amount,
        uint64[] memory incomingParams
    ) internal virtual {}

    function _checkImmutableConflict(
        address from,
        uint48 fromSubId,
        address to,
        uint48 toSubId
    ) internal view virtual {}

    function _decodeMintDataToArray(
        bytes memory mintData
    ) internal pure virtual returns (uint64[] memory);

    function _applyMintParametersAndComputeNewBalance(
        address to,
        uint256 amount,
        bytes memory mintData,
        uint256 oldBalance
    ) internal virtual returns (uint256 newBalance);

    function _updateTransferParametersAndComputeNewBalance(
        address from,
        uint48 fromSubId,
        address to,
        uint48 toSubId,
        uint256 amount,
        uint256 fromBalance,
        uint256 oldToBalance
    ) internal virtual returns (uint256 newToBalance);

    function _applyBurnParameters(
        address from,
        uint48 subId,
        uint256 amount,
        uint256 currentBalance
    ) internal virtual;

    // ====== ENGINE ADMIN / QUERY ======

    function setEngine(address engine_) external onlyRouterOwner {
        require(engine_ != address(0), "Zero engine address");
        _setEngine(engine_);
    }

    function engine() external view returns (address) {
        return _engine();
    }
}
