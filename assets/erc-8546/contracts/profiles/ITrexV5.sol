// SPDX-License-Identifier: BSD-3-Clause
pragma solidity 0.8.36;

// Local ABI declarations for the pinned T-REX 5.0.1 reference implementation.
interface ITrexV5Token {
    function authority() external view returns (address);
    function identityRegistry() external view returns (address);
    function compliance() external view returns (address);
    function balanceOf(address account) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function paused() external view returns (bool);
    function getFrozenTokens(address account) external view returns (uint256);
    function isFrozen(address account) external view returns (bool);
    function freezePartialTokens(address account, uint256 amount) external;
    function unfreezePartialTokens(address account, uint256 amount) external;
    function setAddressFrozen(address account, bool frozen) external;
    function forcedTransfer(address from, address to, uint256 amount) external returns (bool);
    function mint(address account, uint256 amount) external;
    function burn(address account, uint256 amount) external;
    function recoveryAddress(address lost, address replacement, address identity) external returns (bool);
}

interface ITrexV5IdentityRegistry {
    function identity(address wallet) external view returns (address);
    function isVerified(address wallet) external view returns (bool);
    function isLocallyRegistered(address wallet) external view returns (bool);
    function getClaimTopics() external view returns (uint256[] memory);
    function getTrustedIssuers() external view returns (address[] memory);
    function getTrustedIssuerClaimTopics(address issuer) external view returns (uint256[] memory);
}

interface ITrexV5Compliance {
    function canTransfer(address from, address to, uint256 amount) external view returns (bool);
    function getModules() external view returns (address[] memory);
    function isModuleBound(address module) external view returns (bool);
}

interface ITrexV5AccessManager {
    function canCall(address caller, address target, bytes4 selector) external view returns (bool, uint32);
}

interface ITrexV5ModulePin {
    function moduleTypes() external view returns (uint8[] memory);
    function endpoint() external view returns (address);
    function compliance() external view returns (address);
    function isComplianceBound(address compliance_) external view returns (bool);
}

interface ITrexV5FullSeal {
    function issuerGateActive() external view returns (bool);
    function liveSeal(address endpoint) external view returns (bool);
}
