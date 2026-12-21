// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import "../interfaces/spec/IERC8378.sol";
import "../interfaces/IAgenticToken.sol";
import "../interfaces/IAgenticEngine.sol";

contract AgenticEngine is Ownable, IAgenticEngine {
    using SafeERC20 for IERC20;

    // ====== CONSTANTS ======

    uint64 public constant BASE_PRICE = 1e6; // 0.01 USDT (18 decimals), scaled by 1e8
    uint64 public constant COMMERCIAL_FEE = 3e6; // 3%
    uint64 public constant NONPROFIT_FEE = 1e6; // 1%

    // ====== STATE ======

    IAgenticToken public immutable token;
    IERC20 public immutable usdt;
    address public immutable feeCollector;

    mapping(address => bool) public whitelist;

    // ====== CONSTRUCTOR ======

    constructor(
        address token_,
        address usdt_,
        address feeCollector_
    ) Ownable(msg.sender) {
        require(
            token_ != address(0) &&
                usdt_ != address(0) &&
                feeCollector_ != address(0),
            "Zero address"
        );
        token = IAgenticToken(token_);
        usdt = IERC20(usdt_);
        feeCollector = feeCollector_;
    }

    // ====== FUNCTIONS ======

    // Admin functions
    function setUpperParamLimits(
        uint64 speedLimit,
        uint64 qualityLimit
    ) external onlyOwner {
        token.setUpperParamLimits(speedLimit, qualityLimit);
        emit UpperParamLimitsSet(speedLimit, qualityLimit);
    }

    function updateWhitelist(address account, bool allowed) external onlyOwner {
        whitelist[account] = allowed;
        emit WhitelistUpdated(account, allowed);
    }

    // User functions
    function mint(
        address to,
        uint256 amount,
        uint64 sector,
        uint64 speed,
        uint64 quality
    ) external {
        require(amount > 0, "Zero amount");
        if (sector == 1) {
            require(whitelist[msg.sender], "Not whitelisted");
        } else {
            require(sector == 0, "Invalid sector");
        }

        uint256 usdtAmount =
            (BASE_PRICE *
                (uint256(speed) + 1) *
                (uint256(quality) + 1) *
                amount) / 10 ** 8;

        usdt.safeTransferFrom(msg.sender, address(this), usdtAmount);
        token.mint(to, amount, sector, speed, quality);

        emit TokenMinted(
            msg.sender,
            to,
            amount,
            sector,
            speed,
            quality,
            usdtAmount
        );
    }

    function redeem(uint48 subId, uint256 amount) external {
        require(amount > 0, "Zero amount");
        address from = msg.sender;

        // Read params before burn
        uint64 sector = token.sector(from, subId);
        uint64 speed = token.speed(from, subId);
        uint64 quality = token.quality(from, subId);

        // Burn first
        token.burn(from, subId, amount);

        uint256 grossUsdtAmount =
            (BASE_PRICE *
                (uint256(speed) + 1) *
                (uint256(quality) + 1) *
                amount) / 10 ** 8;
        uint64 feeRate = (sector == 1) ? NONPROFIT_FEE : COMMERCIAL_FEE;
        uint256 fee = (grossUsdtAmount * feeRate) / 1e8;
        uint256 netUsdtAmount = grossUsdtAmount - fee;

        usdt.safeTransfer(from, netUsdtAmount);
        if (fee > 0) usdt.safeTransfer(feeCollector, fee);

        emit TokenRedeemed(
            msg.sender,
            subId,
            amount,
            sector,
            speed,
            quality,
            netUsdtAmount,
            fee
        );
    }

    // ====== GETTERS ======

    function usdtAddr() external view returns (address) {
        return address(usdt);
    }

    function basePrice() external pure returns (uint256) {
        return BASE_PRICE;
    }

    function commercialFee() external pure returns (uint64) {
        return COMMERCIAL_FEE;
    }

    function nonprofitFee() external pure returns (uint64) {
        return NONPROFIT_FEE;
    }
}
