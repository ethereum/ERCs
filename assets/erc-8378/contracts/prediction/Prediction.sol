// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "../base/BaseToken.sol";
import "../interfaces/spec/IERC8378.sol";
import "../interfaces/IPredictionEngine.sol";
import "../libraries/Lib.sol";
import "./Storage.sol";

contract Prediction is Storage, BaseToken {
    // ====== MODIFIERS ======

    modifier onlyActiveRound(uint64 round_) {
        require(
            IPredictionEngine(_s().engine).roundStatus(round_) ==
                IPredictionEngine.Status.Active,
            "Round not active"
        );
        _;
    }

    // ====== PREDICTION-SPECIFIC FUNCTIONS ======

    function mint(
        address to,
        uint256 amount,
        uint64 inputPrediction,
        uint64 inputRound
    ) external onlyActiveRound(inputRound) {
        require(to != address(0), "Mint to zero");
        require(amount > 0, "Void amount");
        require(inputPrediction > 0, "Zero prediction");
        require(inputRound < _s().maxRounds, "Round out of range");

        bytes memory mintData = abi.encode(inputPrediction, inputRound);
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
                _param(from, fromSubId, 1) == _param(to, toSubId, 1),
                "Immutable round conflict"
            );
        }
    }

    function _decodeMintDataToArray(
        bytes memory mintData
    ) internal pure override returns (uint64[] memory) {
        (uint64 inputPrediction, uint64 inputRound) = abi.decode(
            mintData,
            (uint64, uint64)
        );
        uint64[] memory params = new uint64[](NUMBER_OF_PARAMS);
        params[0] = inputPrediction;
        params[1] = inputRound;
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
        _checkImmutableConflict(from, fromSubId, to, toSubId);

        uint64 fromPrediction = _param(from, fromSubId, 0);
        uint64 fromRound = _param(from, fromSubId, 1);

        uint64 newToPrediction;
        if (oldToBalance == 0) {
            newToPrediction = fromPrediction;
            _setParam(to, toSubId, 1, fromRound);
        } else {
            newToPrediction = Lib.weightedAverage(
                fromPrediction,
                amount,
                _param(to, toSubId, 0),
                oldToBalance
            );
        }

        _setParam(to, toSubId, 0, newToPrediction);

        if (fromBalance == amount) {
            _setParam(from, fromSubId, 0, 0);
            _setParam(from, fromSubId, 1, 0);
        }

        return oldToBalance + amount;
    }

    function _applyMintParametersAndComputeNewBalance(
        address to,
        uint256 amount,
        bytes memory mintData,
        uint256 oldBalance
    ) internal override returns (uint256) {
        (uint64 inputPrediction, uint64 inputRound) = abi.decode(
            mintData,
            (uint64, uint64)
        );

        if (oldBalance > 0) {
            require(_param(to, 0, 1) == inputRound, "Round mismatch");
        }

        uint64 newPrediction = oldBalance == 0
            ? inputPrediction
            : Lib.weightedAverage(
                inputPrediction,
                amount,
                _param(to, 0, 0),
                oldBalance
            );

        _setParam(to, 0, 0, newPrediction);
        _setParam(to, 0, 1, inputRound);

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
        }
    }

    // ====== PREDICTION-SPECIFIC GETTERS/SETTERS ======

    function setMaxRounds(uint64 maxRounds_) external {
        AppStorage storage s = _s();
        require(
            msg.sender == s.engine ||
                msg.sender == IOwnable(address(this)).owner(),
            "Not owner or engine"
        );
        s.maxRounds = maxRounds_;
    }

    function prediction(
        address account,
        uint48 subId
    ) external view onlyValidSub(account, subId) returns (uint64) {
        return IERC8378(address(this)).parameterOf(account, subId, 0);
    }

    function round(
        address account,
        uint48 subId
    ) external view onlyValidSub(account, subId) returns (uint64) {
        return IERC8378(address(this)).parameterOf(account, subId, 1);
    }

    function maxRounds() external view returns (uint64) {
        return _s().maxRounds;
    }
}
