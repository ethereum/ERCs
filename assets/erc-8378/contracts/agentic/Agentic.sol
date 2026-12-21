// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "../base/BaseToken.sol";
import "../interfaces/spec/IERC8378.sol";
import "../libraries/Lib.sol";
import "./Storage.sol";

contract Agentic is Storage, BaseToken {
    // ====== AGENTIC-SPECIFIC FUNCTIONS ======

    function mint(
        address to,
        uint256 amount,
        uint64 inputSector,
        uint64 inputSpeed,
        uint64 inputQuality
    ) external onlyEngine {
        require(to != address(0), "Mint to zero");
        require(amount > 0, "Void amount");
        require(inputSector <= 1, "Sector out of range");

        AppStorage storage s = _s();
        require(inputSpeed <= s.upperSpeedLimit, "Speed out of range");
        require(inputQuality <= s.upperQualityLimit, "Quality out of range");

        bytes memory mintData = abi.encode(
            inputSector,
            inputSpeed,
            inputQuality
        );
        _mintInternal(to, amount, mintData);
    }

    function burn(
        address from,
        uint48 subId,
        uint256 amount
    ) external onlyEngine onlyValidSub(from, subId) {
        _burnInternal(from, subId, amount);
    }

    // ====== PARAMETER & PERMISSION HOOKS ======

    function _beforeMint(
        address to,
        uint64[] memory mintParams
    ) internal view override {
        _checkPermissions(address(0), to, 0, mintParams);
    }

    function _beforeParametricTransfer(
        address from,
        uint48,
        address to,
        uint48 toSubId,
        uint256,
        uint64[] memory incomingParams
    ) internal view override {
        _checkPermissions(from, to, toSubId, incomingParams);
    }

    function _checkImmutableConflict(
        address from,
        uint48 fromSubId,
        address to,
        uint48 toSubId
    ) internal view override {
        if (_subBalance(to, toSubId) > 0) {
            require(
                _param(from, fromSubId, 0) == _param(to, toSubId, 0),
                "Immutable sector conflict"
            );
        }
    }

    function _decodeMintDataToArray(
        bytes memory mintData
    ) internal pure override returns (uint64[] memory) {
        (uint64 inputSector, uint64 inputSpeed, uint64 inputQuality) = abi
            .decode(mintData, (uint64, uint64, uint64));
        uint64[] memory params = new uint64[](NUMBER_OF_PARAMS);
        params[0] = inputSector;
        params[1] = inputSpeed;
        params[2] = inputQuality;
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
        _mergeParamsInto(
            to,
            toSubId,
            _param(from, fromSubId, 0),
            _param(from, fromSubId, 1),
            _param(from, fromSubId, 2),
            amount,
            oldToBalance
        );

        if (fromBalance == amount) {
            _setParam(from, fromSubId, 0, 0);
            _setParam(from, fromSubId, 1, 0);
            _setParam(from, fromSubId, 2, 0);
        }

        return oldToBalance + amount;
    }

    function _applyMintParametersAndComputeNewBalance(
        address to,
        uint256 amount,
        bytes memory mintData,
        uint256 oldBalance
    ) internal override returns (uint256) {
        (uint64 fromSector, uint64 fromSpeed, uint64 fromQuality) = abi.decode(
            mintData,
            (uint64, uint64, uint64)
        );
        _mergeParamsInto(
            to,
            0,
            fromSector,
            fromSpeed,
            fromQuality,
            amount,
            oldBalance
        );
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
            _setParam(from, subId, 1, 0);
            _setParam(from, subId, 2, 0);
        }
    }

    function _mergeParamsInto(
        address to,
        uint48 toSubId,
        uint64 fromSector,
        uint64 fromSpeed,
        uint64 fromQuality,
        uint256 amount,
        uint256 toBalance
    ) private {
        if (toBalance > 0) {
            require(
                fromSector == _param(to, toSubId, 0),
                "Immutable sector conflict"
            );
        } else {
            _setParam(to, toSubId, 0, fromSector);
        }

        (uint64 newSpeed, uint64 newQuality) = _computeMergedSpeedQuality(
            fromSpeed,
            fromQuality,
            amount,
            _param(to, toSubId, 1),
            _param(to, toSubId, 2),
            toBalance
        );

        AppStorage storage s = _s();
        require(newSpeed <= s.upperSpeedLimit, "Speed exceeds upper limit");
        require(
            newQuality <= s.upperQualityLimit,
            "Quality exceeds upper limit"
        );

        _setParam(to, toSubId, 1, newSpeed);
        _setParam(to, toSubId, 2, newQuality);
    }

    function _computeMergedSpeedQuality(
        uint64 fromSpeed,
        uint64 fromQuality,
        uint256 fromAmount,
        uint64 toSpeed,
        uint64 toQuality,
        uint256 toBalance
    ) private view returns (uint64 newSpeed, uint64 newQuality) {
        if (toBalance == 0) {
            return (fromSpeed, fromQuality);
        }
        AppStorage storage s = _s();
        newSpeed = Lib.clampedWeightedAverage(
            fromSpeed,
            fromAmount,
            toSpeed,
            toBalance,
            s.upperSpeedLimit
        );
        newQuality = Lib.mutateQuality(
            fromSpeed,
            fromQuality,
            fromAmount,
            toSpeed,
            toQuality,
            toBalance,
            newSpeed,
            s.upperQualityLimit
        );
    }

    // ====== AGENTIC-SPECIFIC GETTERS/SETTERS ======

    function setUpperParamLimits(
        uint64 speedLimit,
        uint64 qualityLimit
    ) external onlyEngine {
        require(speedLimit > 0 && qualityLimit > 0, "Invalid limit");
        _s().upperSpeedLimit = speedLimit;
        _s().upperQualityLimit = qualityLimit;
    }

    function sector(
        address account,
        uint48 subId
    ) external view onlyValidSub(account, subId) returns (uint64) {
        return IERC8378(address(this)).parameterOf(account, subId, 0);
    }

    function speed(
        address account,
        uint48 subId
    ) external view onlyValidSub(account, subId) returns (uint64) {
        return IERC8378(address(this)).parameterOf(account, subId, 1);
    }

    function quality(
        address account,
        uint48 subId
    ) external view onlyValidSub(account, subId) returns (uint64) {
        return IERC8378(address(this)).parameterOf(account, subId, 2);
    }

    function upperSpeedLimit() external view returns (uint64) {
        return _s().upperSpeedLimit;
    }

    function upperQualityLimit() external view returns (uint64) {
        return _s().upperQualityLimit;
    }

    function nonZeroSpenderCount(
        address account
    ) external view returns (uint64) {
        return _s().nonZeroSpenderCounts[account];
    }
}
