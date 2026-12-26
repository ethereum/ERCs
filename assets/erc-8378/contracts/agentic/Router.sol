// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "../base/BaseRouter.sol";
import "../interfaces/spec/IERC8378.sol";
import "../interfaces/spec/IERC8378Permissions.sol";
import "../interfaces/IAgenticToken.sol";
import "./Storage.sol";

contract Router is Storage, BaseRouter {
    // ====== IMMUTABLE LOGIC ADDRESSES ======

    address public immutable LOGIC_PERMISSIONS;

    // ====== CONSTRUCTOR ======

    constructor(
        address core,
        address permissions,
        address agentic,
        string memory name_,
        string memory symbol_
    ) BaseRouter(core, agentic, name_, symbol_) {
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
                name: "sector",
                decimals: 0,
                isMutable: false
            })
        );
        s.paramConfig.push(
            IERC8378.ParamConfig({name: "speed", decimals: 0, isMutable: true})
        );
        s.paramConfig.push(
            IERC8378.ParamConfig({
                name: "quality",
                decimals: 0,
                isMutable: true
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
            sel == IAgenticToken.mint.selector ||
            sel == IAgenticToken.burn.selector ||
            sel == IAgenticToken.setEngine.selector ||
            sel == IAgenticToken.setUpperParamLimits.selector ||
            sel == IAgenticToken.sector.selector ||
            sel == IAgenticToken.speed.selector ||
            sel == IAgenticToken.quality.selector ||
            sel == IAgenticToken.engine.selector ||
            sel == IAgenticToken.upperSpeedLimit.selector ||
            sel == IAgenticToken.upperQualityLimit.selector ||
            sel == IAgenticToken.nonZeroSpenderCount.selector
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
            interfaceId == type(IAgenticToken).interfaceId ||
            super.supportsInterface(interfaceId);
    }
}
