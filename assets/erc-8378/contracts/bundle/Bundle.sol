// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "../base/BaseToken.sol";
import "../interfaces/spec/IERC8378.sol";
import "../interfaces/spec/IERC8378NonZeroSum.sol";
import "../libraries/Lib.sol";
import "./Storage.sol";

contract Bundle is Storage, BaseToken {
    // ====== BUNDLE-SPECIFIC FUNCTIONS ======

    function mint(
        address to,
        uint256 amount,
        uint64 inputAnchor
    ) external onlyEngine {
        require(to != address(0), "Mint to zero");
        require(amount > 0, "Void amount");
        require(inputAnchor > 0, "Zero anchor");
        bytes memory mintData = abi.encode(inputAnchor);
        _mintInternal(to, amount, mintData);
    }

    function burn(
        address from,
        uint48 subId,
        uint256 amount
    ) external onlyEngine onlyValidSub(from, subId) {
        _burnInternal(from, subId, amount);
    }

    // ====== PARAMETER & EVENT HOOKS ======

    function _decodeMintDataToArray(
        bytes memory mintData
    ) internal pure override returns (uint64[] memory) {
        (uint64 inputAnchor) = abi.decode(mintData, (uint64));
        uint64[] memory params = new uint64[](NUMBER_OF_PARAMS);
        params[0] = inputAnchor;
        return params;
    }

    function _updateTransferParametersAndComputeNewBalance(
        address from,
        uint48 fromSubId,
        address to,
        uint48 toSubId,
        uint256 amount,
        uint256 fromBalance,
        uint256 oldToBalance
    ) internal override returns (uint256) {
        uint64 fromAnchor = _param(from, fromSubId, 0);
        uint64 toAnchor = _param(to, toSubId, 0);

        (uint64 newAnchor, uint256 newBalance) = Lib.combine(
            fromAnchor,
            amount,
            toAnchor,
            oldToBalance
        );

        _setParam(to, toSubId, 0, newAnchor);

        if (fromBalance == amount) {
            _setParam(from, fromSubId, 0, 0);
        }

        return newBalance;
    }

    function _applyMintParametersAndComputeNewBalance(
        address to,
        uint256 amount,
        bytes memory mintData,
        uint256 oldBalance
    ) internal override returns (uint256) {
        (uint64 inputAnchor) = abi.decode(mintData, (uint64));
        uint64 currentAnchor = _param(to, 0, 0);

        (uint64 newAnchor, uint256 newBalance) = Lib.combine(
            inputAnchor,
            amount,
            currentAnchor,
            oldBalance
        );

        _setParam(to, 0, 0, newAnchor);

        return newBalance;
    }

    function _applyBurnParameters(
        address from,
        uint48 subId,
        uint256 amount,
        uint256 currentBalance
    ) internal override {
        if (currentBalance == amount) {
            _setParam(from, subId, 0, 0);
        }
    }

    function _emitParametricTransferEvent(
        address from,
        uint48 fromSubId,
        address to,
        uint48 toSubId,
        uint256 debitAmount,
        int256 creditAmount,
        uint64[] memory incomingParams,
        uint64[] memory resultingParams,
        bool
    ) internal override {
        emit IERC8378NonZeroSum.ParametricTransferNzs(
            from,
            fromSubId,
            to,
            toSubId,
            debitAmount,
            creditAmount,
            incomingParams,
            resultingParams
        );
    }

    // ====== BUNDLE-SPECIFIC GETTERS ======

    function isNonZeroSum() external pure returns (bool) {
        return true;
    }

    function anchor(
        address account,
        uint48 subId
    ) external view onlyValidSub(account, subId) returns (uint64) {
        return IERC8378(address(this)).parameterOf(account, subId, 0);
    }
}
