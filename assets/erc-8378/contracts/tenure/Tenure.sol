// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "../base/BaseToken.sol";
import "../interfaces/spec/IERC8378.sol";
import "../libraries/Lib.sol";
import "./Storage.sol";

contract Tenure is Storage, BaseToken {
    // ====== TENURE-SPECIFIC FUNCTIONS ======

    function mint(address to, uint256 amount) external onlyEngine {
        require(to != address(0), "Mint to zero");
        require(amount > 0, "Void amount");

        bytes memory mintData = abi.encode(uint64(block.timestamp));
        _mintInternal(to, amount, mintData);
    }

    function burn(
        address from,
        uint48 subId,
        uint256 amount
    ) external onlyEngine onlyValidSub(from, subId) {
        _burnInternal(from, subId, amount);
    }

    // ====== PARAMETER HOOKS ======

    function _decodeMintDataToArray(
        bytes memory mintData
    ) internal pure override returns (uint64[] memory) {
        (uint64 inputMintTime) = abi.decode(mintData, (uint64));
        uint64[] memory params = new uint64[](NUMBER_OF_PARAMS);
        params[0] = inputMintTime;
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
        uint64 fromMintTime = _param(from, fromSubId, 0);
        uint64 toMintTime = _param(to, toSubId, 0);

        uint64 newToMintTime = oldToBalance == 0
            ? fromMintTime
            : Lib.weightedAverage(
                fromMintTime,
                amount,
                toMintTime,
                oldToBalance
            );

        _setParam(to, toSubId, 0, newToMintTime);

        if (fromBalance == amount) {
            _setParam(from, fromSubId, 0, 0);
        }

        return oldToBalance + amount;
    }

    function _applyMintParametersAndComputeNewBalance(
        address to,
        uint256 amount,
        bytes memory mintData,
        uint256 oldBalance
    ) internal override returns (uint256) {
        (uint64 inputMintTime) = abi.decode(mintData, (uint64));
        uint64 currentMintTime = _param(to, 0, 0);

        uint64 newMintTime = oldBalance == 0
            ? inputMintTime
            : Lib.weightedAverage(
                inputMintTime,
                amount,
                currentMintTime,
                oldBalance
            );

        _setParam(to, 0, 0, newMintTime);

        return oldBalance + amount;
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

    // ====== TENURE-SPECIFIC GETTERS ======

    function mintTime(
        address account,
        uint48 subId
    ) external view onlyValidSub(account, subId) returns (uint64) {
        return IERC8378(address(this)).parameterOf(account, subId, 0);
    }
}
