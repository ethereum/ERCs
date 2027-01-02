// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {IERC8516} from "./IERC8516.sol";
import {IERC8516OptIn} from "./IERC8516OptIn.sol";
import {IERC8516ProtectionModes} from "./IERC8516ProtectionModes.sol";
import {IERC8516SignedProtection} from "./IERC8516SignedProtection.sol";
import {IERC8516Allowlist} from "./IERC8516Allowlist.sol";
import {IERC8516Denylist} from "./IERC8516Denylist.sol";
import {IERC8516OneTimeReceivePermit} from "./IERC8516OneTimeReceivePermit.sol";
import {IERC8516OneTimeReceivePermitDelegation} from "./IERC8516OneTimeReceivePermitDelegation.sol";
import {IERC8516ReceivePolicyDelegation} from "./IERC8516ReceivePolicyDelegation.sol";

/**
 * @title IERC8516Composite
 * @notice Consolidating interface combining all ERC-8516 token extensions.
 * @dev Inherits `IERC8516`, `OptIn`, `ProtectionModes`, `SignedProtection`, `Allowlist`,
 *      `Denylist`, `OneTimeReceivePermit`, `OneTimeReceivePermitDelegation`, and `ReceivePolicyDelegation`.
 *      For ERC-165 discovery, query the individual sub-interface IDs.
 */
interface IERC8516Composite is
    IERC8516,
    IERC8516OptIn,
    IERC8516ProtectionModes,
    IERC8516SignedProtection,
    IERC8516Allowlist,
    IERC8516Denylist,
    IERC8516OneTimeReceivePermit,
    IERC8516OneTimeReceivePermitDelegation,
    IERC8516ReceivePolicyDelegation
{}
