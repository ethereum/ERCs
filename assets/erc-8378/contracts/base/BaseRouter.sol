// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import "@openzeppelin/contracts/utils/introspection/ERC165.sol";

import "../interfaces/spec/IERC8378.sol";
import "./BaseStorage.sol";

abstract contract BaseRouter is Ownable, ERC165, BaseStorage {
    bytes4 private constant ALL_PARAMETERS_OF_SELECTOR =
        bytes4(keccak256("allParametersOf(address,uint48)"));

    // ====== IMMUTABLE LOGIC ADDRESSES ======

    address public immutable LOGIC_CORE;
    address public immutable LOGIC_TOKEN;

    // ====== CONSTRUCTOR ======

    constructor(
        address core,
        address tokenLogic,
        string memory name_,
        string memory symbol_
    ) Ownable(msg.sender) {
        LOGIC_CORE = core;
        LOGIC_TOKEN = tokenLogic;

        _initMetadata(name_, symbol_);
    }

    function _initMetadata(
        string memory name_,
        string memory symbol_
    ) internal virtual;

    // ====== FALLBACK ======

    fallback() external {
        address target;
        bytes4 sel = msg.sig;

        if (
            sel == IERC20.approve.selector ||
            sel == IERC20.allowance.selector ||
            sel == IERC20.balanceOf.selector ||
            sel == IERC20.totalSupply.selector ||
            sel == IERC20Metadata.name.selector ||
            sel == IERC20Metadata.symbol.selector ||
            sel == IERC20Metadata.decimals.selector ||
            sel == IERC8378.convertToSuper.selector ||
            sel == IERC8378.createSubAccount.selector ||
            sel == IERC8378.isSuperAccount.selector ||
            sel == IERC8378.subsCountOf.selector ||
            sel == IERC8378.parametricBalanceOf.selector ||
            sel == IERC8378.approveForSub.selector ||
            sel == IERC8378.subAllowance.selector ||
            sel == IERC8378.allowanceOf.selector ||
            sel == IERC8378.parameterOf.selector ||
            sel == ALL_PARAMETERS_OF_SELECTOR
        ) {
            target = LOGIC_CORE;
        } else if (
            sel == IERC8378.paramConfig.selector ||
            sel == IERC20.transfer.selector ||
            sel == IERC20.transferFrom.selector ||
            sel == IERC8378.parametricTransfer.selector ||
            sel == IERC8378.parametricTransferFrom.selector
        ) {
            target = LOGIC_TOKEN;
        } else {
            target = _resolveTarget(sel);
        }

        require(target != address(0), "Selector not found");

        assembly ("memory-safe") {
            calldatacopy(0, 0, calldatasize())
            let result := delegatecall(gas(), target, 0, calldatasize(), 0, 0)
            returndatacopy(0, 0, returndatasize())
            switch result
            case 0 {
                revert(0, returndatasize())
            }
            default {
                return(0, returndatasize())
            }
        }
    }

    function _resolveTarget(bytes4 sel) internal view virtual returns (address);

    // ====== FUNCTIONS ======

    function NUMBER_OF_PARAMETERS() external pure returns (uint8) {
        return _numberOfParams();
    }

    // ====== SUPPORTS INTERFACE ======

    function supportsInterface(
        bytes4 interfaceId
    ) public view virtual override returns (bool) {
        return
            interfaceId == type(IERC8378).interfaceId ||
            interfaceId == type(IERC20).interfaceId ||
            interfaceId == type(IERC20Metadata).interfaceId ||
            super.supportsInterface(interfaceId);
    }
}
