// SPDX-License-Identifier: BSD-3-Clause
pragma solidity 0.8.36;

import {TrustZeroAddress} from "../TrustErrors.sol";

/// @dev Local declarations of the T-REX 5.0.1 module ABI. The order and ABI
///      types are pinned by the upstream IModule and MovementKindLib surfaces.
struct TrexV5Movement {
    address compliance;
    address fromIdentity;
    address toIdentity;
    bytes32 fromWallet;
    bytes32 toWallet;
    uint256 amountMin;
    uint256 amountMax;
    uint8 kind;
    bool isIssuance;
    bytes spender;
    bytes data;
}

enum TrexV5ModuleKind {
    Rule,
    Spender,
    Tracker
}

library TrexV5MovementKind {
    uint8 internal constant MINT = 2;
    uint8 internal constant BURN = 3;
    uint8 internal constant FORCED_TRANSFER = 4;
    uint8 internal constant RECOVERY = 5;
    uint8 internal constant CROSS_CHAIN = 6;
    uint8 internal constant DELEGATION = 7;
}

interface ITrexV5ModuleEndpoint {
    function isRestricted(address account) external view returns (bool);
    function ordinaryTransferLimit(address account) external view returns (uint256);
    function consumeMovement(address from, address to, uint256 amount, uint8 kind) external returns (bool);
}

/// @dev Each module is deployed directly for one endpoint and one compliance contract.
abstract contract TrexV5TrustModule {
    ITrexV5ModuleEndpoint public immutable endpoint;
    address public immutable compliance;
    bool private _bound;

    error UnauthorizedCompliance(address caller);
    error InvalidBinding(address requestedCompliance);

    constructor(address endpoint_, address compliance_) {
        if (endpoint_ == address(0) || compliance_ == address(0)) revert TrustZeroAddress();
        endpoint = ITrexV5ModuleEndpoint(endpoint_);
        compliance = compliance_;
    }

    function bindCompliance(address requestedCompliance) external {
        if (msg.sender != compliance) revert UnauthorizedCompliance(msg.sender);
        if (_bound || requestedCompliance != compliance) revert InvalidBinding(requestedCompliance);
        _bound = true;
    }

    function unbindCompliance(address requestedCompliance) external {
        if (msg.sender != compliance) revert UnauthorizedCompliance(msg.sender);
        if (!_bound || requestedCompliance != compliance) revert InvalidBinding(requestedCompliance);
        _bound = false;
    }

    function isComplianceBound(address requestedCompliance) external view returns (bool) {
        return _bound && requestedCompliance == compliance;
    }

    function canComplianceBind(address requestedCompliance) external view returns (bool) {
        return !_bound && requestedCompliance == compliance;
    }

    function isPlugAndPlay() external pure returns (bool) {
        return false;
    }

    function moduleCheckSpender(TrexV5Movement calldata) external pure returns (bool) {
        return true;
    }

    function _requireBoundCompliance() internal view {
        if (msg.sender != compliance || !_bound) revert UnauthorizedCompliance(msg.sender);
    }

    function _nativeWallet(bytes32 wallet) internal pure returns (bool native, address account) {
        uint256 key = uint256(wallet);
        if (key > type(uint160).max) return (false, address(0));
        return (true, address(uint160(key)));
    }
}

/// @notice A T-REX rule that reads the adapter's current restrictions and transfer capacity.
contract TrexV5TrustRule is TrexV5TrustModule {
    constructor(address endpoint_, address compliance_) TrexV5TrustModule(endpoint_, compliance_) {}

    function name() external pure returns (string memory) {
        return "TRUST-RULE";
    }

    function moduleTypes() external pure returns (TrexV5ModuleKind[] memory kinds) {
        kinds = new TrexV5ModuleKind[](1);
        kinds[0] = TrexV5ModuleKind.Rule;
    }

    function allowedAmount(TrexV5Movement calldata movement) external view returns (uint256) {
        (bool nativeTo, address to) = _nativeWallet(movement.toWallet);
        if (nativeTo && to != address(0) && endpoint.isRestricted(to)) return 0;

        (bool nativeFrom, address from) = _nativeWallet(movement.fromWallet);
        if (!nativeFrom || from == address(0)) return type(uint256).max;
        return endpoint.ordinaryTransferLimit(from);
    }

    function afterTransfer(TrexV5Movement calldata) external pure {}
}

/// @notice A T-REX tracker that consumes the adapter's exact record for a privileged movement.
contract TrexV5TrustTracker is TrexV5TrustModule {
    error DelegationDisabled();
    error UnrecordedMovement(uint8 kind, bytes32 fromWallet, bytes32 toWallet, uint256 amount);

    constructor(address endpoint_, address compliance_) TrexV5TrustModule(endpoint_, compliance_) {}

    function name() external pure returns (string memory) {
        return "TRUST-TRACKER";
    }

    function moduleTypes() external pure returns (TrexV5ModuleKind[] memory kinds) {
        kinds = new TrexV5ModuleKind[](1);
        kinds[0] = TrexV5ModuleKind.Tracker;
    }

    function allowedAmount(TrexV5Movement calldata) external pure returns (uint256) {
        return type(uint256).max;
    }

    function afterTransfer(TrexV5Movement calldata movement) external {
        _requireBoundCompliance();
        uint8 kind = movement.kind;
        if (kind == TrexV5MovementKind.DELEGATION) revert DelegationDisabled();
        if (
            kind != TrexV5MovementKind.MINT && kind != TrexV5MovementKind.BURN
                && kind != TrexV5MovementKind.FORCED_TRANSFER && kind != TrexV5MovementKind.RECOVERY
                && kind != TrexV5MovementKind.CROSS_CHAIN
        ) return;

        (bool nativeFrom, address from) = _nativeWallet(movement.fromWallet);
        (bool nativeTo, address to) = _nativeWallet(movement.toWallet);
        if (!nativeFrom || !nativeTo || !endpoint.consumeMovement(from, to, movement.amountMax, kind)) {
            revert UnrecordedMovement(kind, movement.fromWallet, movement.toWallet, movement.amountMax);
        }
    }
}
