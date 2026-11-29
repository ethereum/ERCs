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
    ///         grant that ends, and a revocation removes the revoked grant's expiry.
    function set(Grants storage g, address operator, uint256 scopes, uint48 validUntil, uint32 controlVersion)
        external
        returns (uint48 earliest)
    {
        if (scopes != 0 && validUntil <= block.timestamp) revert ACCFErrors.InvalidExpiry();
        g.byOperator[operator] = Grant({scopes: scopes, validUntil: validUntil, controlVersion: controlVersion});
        address[] storage h = g.holders;
        uint256 n = h.length;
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

    /// @notice Ends every grant: called when the control relation changes.
    function clear(Grants storage g) external {
        delete g.holders;
    }
}
