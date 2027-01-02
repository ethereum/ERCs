// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "../base/BaseRouter.sol";
import "../interfaces/spec/IERC8378.sol";
import "../interfaces/spec/IERC8378NonZeroSum.sol";
import "../interfaces/IBundleToken.sol";
import "./Storage.sol";

contract Router is Storage, BaseRouter {
    // ====== CONSTRUCTOR ======

    constructor(
        address core,
        address bundle,
        string memory name_,
        string memory symbol_
    ) BaseRouter(core, bundle, name_, symbol_) {}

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
                name: "anchor",
                decimals: 8,
                isMutable: true
            })
        );
    }

    // ====== TOKEN-SPECIFIC ROUTING ======

    function _resolveTarget(
        bytes4 sel
    ) internal view override returns (address) {
        if (
            sel == IBundleToken.mint.selector ||
            sel == IBundleToken.burn.selector ||
            sel == IBundleToken.anchor.selector ||
            sel == IBundleToken.engine.selector ||
            sel == IBundleToken.setEngine.selector ||
            sel == IERC8378NonZeroSum.isNonZeroSum.selector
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
            interfaceId == type(IERC8378NonZeroSum).interfaceId ||
            interfaceId == type(IBundleToken).interfaceId ||
            super.supportsInterface(interfaceId);
    }
}
