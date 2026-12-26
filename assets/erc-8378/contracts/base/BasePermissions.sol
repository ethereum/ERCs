// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "../interfaces/spec/IERC8378Permissions.sol";
import "./BaseStorage.sol";

abstract contract BasePermissionsStorage is BaseStorage {
    function _permission(
        address account,
        uint48 subId,
        uint8 paramIndex
    ) internal view virtual returns (IERC8378Permissions.Permission storage);

    function _checkPermissions(
        address from,
        address to,
        uint48 toSubId,
        uint64[] memory incomingParams
    ) internal view {
        uint8 numParams = _numberOfParams();
        require(incomingParams.length == numParams, "Param count mismatch");
        IERC8378.ParamConfig[] storage cfg = _paramConfig();

        for (uint8 i = 0; i < numParams; i++) {
            if (!cfg[i].isMutable) continue;

            IERC8378Permissions.Permission storage p = _permission(
                to,
                toSubId,
                i
            );

            if (!p.enabled) continue;
            if (p.soft && from == to) continue;

            require(
                incomingParams[i] >= p.min && incomingParams[i] <= p.max,
                "Permission violation"
            );
        }
    }
}

abstract contract BasePermissions is BasePermissionsStorage {
    // ====== FUNCTIONS ======

    function permitForSub(
        uint48 ownerSubId,
        uint8 paramIndex,
        bool enabled,
        uint64 min,
        uint64 max,
        bool soft
    ) external returns (bool) {
        address owner = msg.sender;
        require(paramIndex < _numberOfParams(), "Invalid param index");
        require(
            _paramConfig()[paramIndex].isMutable,
            "Cannot set permission on immutable param"
        );

        if (enabled) {
            require(min <= max, "min > max");
            require(!(max == 0 && soft == true), "Invalid soft with max=0");
        } else {
            require(
                min == 0 && max == 0 && soft == false,
                "Invalid disabled permission"
            );
        }

        IERC8378Permissions.Permission storage p = _permission(
            owner,
            ownerSubId,
            paramIndex
        );
        p.enabled = enabled;
        p.min = min;
        p.max = max;
        p.soft = soft;

        emit IERC8378Permissions.PermissionForSub(
            owner,
            ownerSubId,
            paramIndex,
            enabled,
            min,
            max,
            soft
        );
        return true;
    }

    // ====== GETTERS ======

    function permissionOf(
        address account,
        uint48 subId,
        uint8 paramIndex
    ) external view returns (IERC8378Permissions.Permission memory) {
        require(paramIndex < _numberOfParams(), "Invalid param index");
        require(
            _paramConfig()[paramIndex].isMutable,
            "Immutable param has no permission"
        );

        return _permission(account, subId, paramIndex);
    }

    function allPermissionsOf(
        address account,
        uint48 subId
    )
        external
        view
        returns (IERC8378Permissions.IndexedPermission[] memory)
    {
        uint8 numParams = _numberOfParams();
        IERC8378.ParamConfig[] storage cfg = _paramConfig();
        IERC8378Permissions.IndexedPermission[]
            memory result = new IERC8378Permissions.IndexedPermission[](
                numParams
            );
        uint8 count = 0;

        for (uint8 i = 0; i < numParams; i++) {
            if (cfg[i].isMutable && _permission(account, subId, i).enabled) {
                IERC8378Permissions.Permission storage p = _permission(
                    account,
                    subId,
                    i
                );
                result[count] = IERC8378Permissions.IndexedPermission({
                    paramIndex: i,
                    min: p.min,
                    max: p.max,
                    soft: p.soft
                });
                count++;
            }
        }

        assembly ("memory-safe") {
            mstore(result, count)
        }

        return result;
    }
}
