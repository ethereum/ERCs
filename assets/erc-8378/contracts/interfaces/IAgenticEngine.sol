// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

interface IAgenticEngine {
    // ====== EVENTS ======

    event TokenMinted(
        address indexed minter,
        address indexed to,
        uint256 amount,
        uint64 sector,
        uint64 speed,
        uint64 quality,
        uint256 usdtPaid
    );
    event TokenRedeemed(
        address indexed redeemer,
        uint48 indexed subId,
        uint256 amount,
        uint64 sector,
        uint64 speed,
        uint64 quality,
        uint256 usdtPaidToUser,
        uint256 feeCollected
    );
    event WhitelistUpdated(address indexed account, bool allowed);
    event UpperParamLimitsSet(uint64 speedLimit, uint64 qualityLimit);

    // ====== FUNCTIONS ======

    // Admin functions
    function updateWhitelist(address account, bool allowed) external;
    function setUpperParamLimits(
        uint64 speedLimit,
        uint64 qualityLimit
    ) external;

    // User functions
    function mint(
        address to,
        uint256 amount,
        uint64 sector,
        uint64 speed,
        uint64 quality
    ) external;
    function redeem(uint48 subId, uint256 amount) external;

    // ====== GETTERS ======

    function whitelist(address account) external view returns (bool);
    function feeCollector() external view returns (address);
    function usdtAddr() external view returns (address);
    function basePrice() external view returns (uint256);
    function commercialFee() external view returns (uint64);
    function nonprofitFee() external view returns (uint64);
}
