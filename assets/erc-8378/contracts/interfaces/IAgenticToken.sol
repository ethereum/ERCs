// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import "@openzeppelin/contracts/utils/introspection/IERC165.sol";

import "./spec/IERC8378.sol";
import "./spec/IERC8378Permissions.sol";

interface IAgenticToken is
    IERC20Metadata,
    IERC165,
    IERC8378,
    IERC8378Permissions
{
    // ====== FUNCTIONS ======

    function mint(
        address to,
        uint256 amount,
        uint64 sector,
        uint64 speed,
        uint64 quality
    ) external;
    function burn(address from, uint48 fromSubId, uint256 amount) external;

    // ====== SETTERS ======

    function setEngine(address engine_) external;
    function setUpperParamLimits(
        uint64 speedLimit,
        uint64 qualityLimit
    ) external;

    // ====== GETTERS ======

    function allParametersOf(
        address account,
        uint48 subId
    ) external view returns (uint64[] memory);
    function sector(
        address account,
        uint48 subId
    ) external view returns (uint64);
    function speed(
        address account,
        uint48 subId
    ) external view returns (uint64);
    function quality(
        address account,
        uint48 subId
    ) external view returns (uint64);
    function engine() external view returns (address);
    function upperSpeedLimit() external view returns (uint64);
    function upperQualityLimit() external view returns (uint64);
    function nonZeroSpenderCount(
        address account
    ) external view returns (uint64);
}
