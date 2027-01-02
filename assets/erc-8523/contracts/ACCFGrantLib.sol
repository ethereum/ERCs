// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.28;

import {ACCFErrors} from "./ACCFErrors.sol";

/// @title ACCFGrantLib
/// @notice Operator grants of the reference unit registry and the expiry of the grants in force, kept in a
///         linked library so that the registry stays within the contract size limit.
library ACCFGrantLib {
    /// @notice Most operators a unit can hold grants for at the same time, so that the expiry of the grants in
    ///         force is recomputed at a bounded cost.
    uint256 internal constant MAX_HOLDERS = 16;

    struct Grant {
        uint256 scopes;
        uint48 validUntil;
        uint32 controlVersion;
    }

    struct Grants {
        mapping(address => Grant) byOperator;
        address[] holders; // operators holding a grant under the current control relation
    }

    /// @notice Sets the grant of `operator` (scopes 0 revokes it) and returns the earliest expiry among the
    ///         grants in force afterwards, 0 when there is none. A renewal therefore moves the expiry to the next
    ///         grant that ends, and a revocation removes the revoked grant's expiry. Grants that have expired
    ///         leave the grants in force first, so that they hold no place.
    function set(Grants storage g, address operator, uint256 scopes, uint48 validUntil, uint32 controlVersion)
        external
        returns (uint48 earliest)
    {
        if (scopes != 0 && validUntil <= block.timestamp) revert ACCFErrors.InvalidExpiry();
        address[] storage h = g.holders;
        uint256 n = h.length;
        for (uint256 i = n; i > 0; --i) {
            address a = h[i - 1];
            if (g.byOperator[a].validUntil < block.timestamp) {
                delete g.byOperator[a];
                h[i - 1] = h[h.length - 1];
                h.pop();
            }
        }
        g.byOperator[operator] = Grant({scopes: scopes, validUntil: validUntil, controlVersion: controlVersion});
        n = h.length;
        uint256 at = n;
        for (uint256 i = 0; i < n; ++i) {
            if (h[i] == operator) {
                at = i;
                break;
            }
        }
        if (scopes == 0) {
            if (at < n) {
                h[at] = h[n - 1];
                h.pop();
            }
        } else if (at == n) {
            if (n == MAX_HOLDERS) revert ACCFErrors.TooManyOperators();
            h.push(operator);
        }
        n = h.length;
        for (uint256 i = 0; i < n; ++i) {
            uint48 v = g.byOperator[h[i]].validUntil;
            if (earliest == 0 || v < earliest) earliest = v;
        }
    }

    /// @notice The earliest expiry among the grants in force now, 0 when there is none, given the expiry
    ///         `recorded` at the last change. A grant is in force until the end of its expiry; one that has
    ///         expired since the last change no longer counts.
    function expiry(Grants storage g, uint48 recorded) external view returns (uint48 earliest) {
        if (recorded == 0 || recorded >= block.timestamp) return recorded;
        address[] storage h = g.holders;
        uint256 n = h.length;
        for (uint256 i = 0; i < n; ++i) {
            uint48 v = g.byOperator[h[i]].validUntil;
            if (v >= block.timestamp && (earliest == 0 || v < earliest)) earliest = v;
        }
    }

    /// @notice Whether `operator` holds a grant in force for every bit of `scope` under the control version.
    function permits(Grants storage g, address operator, uint256 scope, uint32 controlVersion)
        external
        view
        returns (bool)
    {
        Grant storage x = g.byOperator[operator];
        return x.controlVersion == controlVersion && x.validUntil >= block.timestamp && x.scopes & scope == scope;
    }

    /// @notice Ends every grant: called when the control relation changes.
    function clear(Grants storage g) external {
        delete g.holders;
    }
}
