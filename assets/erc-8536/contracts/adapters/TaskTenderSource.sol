// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {STRTypes as T} from "../STRTypes.sol";
import {IObligationSource} from "../interfaces/IModules.sol";
import {ITaskKernel} from "../vendored/ITaskKernel.sol";

/// @title  TaskTenderSource — IObligationSource over a token-bound task tender kernel.
/// @notice Reads the task binding (version, content hash), the publisher (the task's update
///         authority) and cancellation from the kernel named by the reference. A frozen task is a
///         normal, recruitable task: freezing fixes the content, it does not end the tender. Every
///         read is guarded so that an unreadable task reports `exists == false` instead of reverting.
contract TaskTenderSource is IObligationSource {
    function status(T.TaskRef calldata task) external view returns (bool exists, uint64 version, bytes32 taskHash, bool cancelled) {
        if (task.chainId != block.chainid || task.target.code.length == 0) return (false, 0, 0, false);
        (bool ok, bytes memory ret) = task.target.staticcall(abi.encodeWithSelector(ITaskKernel.taskOf.selector, task.id));
        if (!ok || ret.length < 96) return (false, 0, 0, false);
        ITaskKernel.TaskBinding memory b = abi.decode(ret, (ITaskKernel.TaskBinding));
        (ok, ret) = task.target.staticcall(abi.encodeWithSelector(ITaskKernel.isTenderCancelled.selector, task.id));
        bool c = ok && ret.length == 32 && abi.decode(ret, (bool));
        return (true, b.version, b.taskHash, c);
    }

    function publisherOf(T.TaskRef calldata task) external view returns (address) {
        if (task.chainId != block.chainid || task.target.code.length == 0) return address(0);
        (bool ok, bytes memory ret) = task.target.staticcall(abi.encodeWithSelector(ITaskKernel.updateAuthorityOf.selector, task.id));
        if (!ok || ret.length != 32) return address(0);
        return abi.decode(ret, (address));
    }

    function supportsInterface(bytes4 id) external pure returns (bool) {
        return id == type(IObligationSource).interfaceId || id == 0x01ffc9a7;
    }
}
