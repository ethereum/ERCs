// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import "@openzeppelin/contracts/utils/introspection/IERC165.sol";

import "./spec/IERC8378.sol";
import "./spec/IERC8378NonZeroSum.sol";

interface IBundleToken is
    IERC20Metadata,
    IERC165,
    IERC8378,
    IERC8378NonZeroSum
{
    // ====== FUNCTIONS ======

    function mint(address to, uint256 amount, uint64 anchor) external;
    function burn(address from, uint48 subId, uint256 amount) external;

    // ====== SETTERS ======

    function setEngine(address engine_) external;

    // ====== GETTERS ======

    function allParametersOf(
        address account,
        uint48 subId
    ) external view returns (uint64[] memory);
    function anchor(
        address account,
        uint48 subId
    ) external view returns (uint64);
    function engine() external view returns (address);
}
