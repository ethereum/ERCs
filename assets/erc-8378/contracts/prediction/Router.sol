// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "../base/BaseRouter.sol";
import "../interfaces/spec/IERC8378.sol";
import "../interfaces/spec/IERC8378Permissions.sol";
import "../interfaces/IPredictionToken.sol";
import "./Storage.sol";

contract Router is Storage, BaseRouter {
    // ====== IMMUTABLE LOGIC ADDRESSES ======

    address public immutable LOGIC_PERMISSIONS;

    // ====== CONSTRUCTOR ======

    constructor(
        address core,
        address permissions,
        address prediction,
        string memory name_,
        string memory symbol_
    ) BaseRouter(core, prediction, name_, symbol_) {
        LOGIC_PERMISSIONS = permissions;
    }

    function _initMetadata(
        string memory name_,
        string memory symbol_
    ) internal override {
        AppStorage storage s = _s();
        s.name = name_;
        s.symbol = symbol_;
        s.totalSupply = 0;
        s.paramConfig.push(
            IERC8378.ParamConfig({
                name: "prediction",
                decimals: 8,
                isMutable: true
            })
        );
        s.paramConfig.push(
            IERC8378.ParamConfig({
                name: "round",
                decimals: 0,
                isMutable: false
            })
        );
    }

    // ====== TOKEN-SPECIFIC ROUTING ======

    function _resolveTarget(
        bytes4 sel
    ) internal view override returns (address) {
        if (
            sel == IERC8378Permissions.permitForSub.selector ||
            sel == IERC8378Permissions.permissionOf.selector ||
            sel == IERC8378Permissions.allPermissionsOf.selector
        ) {
            return LOGIC_PERMISSIONS;
        }
        if (
            sel == IPredictionToken.mint.selector ||
            sel == IPredictionToken.burn.selector ||
            sel == IPredictionToken.prediction.selector ||
            sel == IPredictionToken.round.selector ||
            sel == IPredictionToken.engine.selector ||
            sel == IPredictionToken.maxRounds.selector ||
            sel == IPredictionToken.setEngine.selector ||
            sel == IPredictionToken.setMaxRounds.selector
        ) {
            return LOGIC_TOKEN;
        }
        return address(0);
    }

    // ====== SUPPORTS INTERFACE ======

    function supportsInterface(
        bytes4 interfaceId
    ) public view override returns (bool) {
        return
            interfaceId == type(IERC8378Permissions).interfaceId ||
            interfaceId == type(IPredictionToken).interfaceId ||
            super.supportsInterface(interfaceId);
    }
}
