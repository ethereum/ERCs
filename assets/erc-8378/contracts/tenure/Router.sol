// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "../base/BaseRouter.sol";
import "../interfaces/spec/IERC8378.sol";
import "../interfaces/ITenureToken.sol";
import "./Storage.sol";

contract Router is Storage, BaseRouter {
    // ====== CONSTRUCTOR ======

    constructor(
        address core,
        address tenure,
        string memory name_,
        string memory symbol_
    ) BaseRouter(core, tenure, name_, symbol_) {}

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
                name: "mintTime",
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
            sel == ITenureToken.mint.selector ||
            sel == ITenureToken.burn.selector ||
            sel == ITenureToken.mintTime.selector ||
            sel == ITenureToken.engine.selector ||
            sel == ITenureToken.setEngine.selector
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
            interfaceId == type(ITenureToken).interfaceId ||
            super.supportsInterface(interfaceId);
    }
}
