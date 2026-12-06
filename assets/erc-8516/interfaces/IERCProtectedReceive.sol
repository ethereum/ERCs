// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {IERCProtectedReceiveCore} from "./IERCProtectedReceiveCore.sol";
import {IERCProtectedReceiveOptIn} from "./IERCProtectedReceiveOptIn.sol";
import {IERCProtectedReceiveLevel} from "./IERCProtectedReceiveLevel.sol";
import {IERCProtectedReceiveSignature} from "./IERCProtectedReceiveSignature.sol";
import {IERCProtectedReceiveAllowlist} from "./IERCProtectedReceiveAllowlist.sol";
import {IERCProtectedReceiveDenylist} from "./IERCProtectedReceiveDenylist.sol";
import {IERCProtectedReceivePermit} from "./IERCProtectedReceivePermit.sol";
import {IERCProtectedReceivePermitSignerDelegate} from "./IERCProtectedReceivePermitSignerDelegate.sol";
import {IERCProtectedReceivePolicy} from "./IERCProtectedReceivePolicy.sol";

/**
 * @title IERCProtectedReceive
 * @notice Consolidating interface combining all Protected ERC-20 extensions.
 * @dev Inherits `Core`, `OptIn`, `Level`, `Signature`, `Allowlist`, `Denylist`, `Permit`, `PermitSignerDelegate`, and `Policy`.
 *      For ERC-165 discovery, query the individual sub-interface IDs.
 */
interface IERCProtectedReceive is
    IERCProtectedReceiveCore,
    IERCProtectedReceiveOptIn,
    IERCProtectedReceiveLevel,
    IERCProtectedReceiveSignature,
    IERCProtectedReceiveAllowlist,
    IERCProtectedReceiveDenylist,
    IERCProtectedReceivePermit,
    IERCProtectedReceivePermitSignerDelegate,
    IERCProtectedReceivePolicy
{}
