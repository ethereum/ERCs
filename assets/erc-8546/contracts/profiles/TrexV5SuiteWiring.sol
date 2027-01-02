// SPDX-License-Identifier: BSD-3-Clause
pragma solidity 0.8.36;

interface ITrexSuiteManager {
    function initialize(address administrator) external;
    function createDomain(string calldata name) external returns (uint32);
    function assign(uint32 domain, address target) external;
    function setTargetFunctionRole(address target, bytes4[] calldata selectors, uint64 role) external;
    function setRoleAdmin(uint64 role, uint64 administrator) external;
    function grantRole(uint64 role, address account, uint32 executionDelay) external;
    function renounceRole(uint64 role, address account) external;
}

interface ITrexSuiteTokenInit {
    function init(
        string calldata name,
        string calldata symbol,
        uint8 decimals,
        address registry,
        address compliance,
        address gatewayRegistry,
        address onchainId,
        address manager
    ) external;
}

interface ITrexSuiteRegistry {
    function init(
        address storage_,
        address manager,
        uint256[] calldata topics,
        address[] calldata issuers,
        uint256[][] calldata issuerTopics
    ) external;
    function identityFactory() external view returns (address);
    function registerIdentity(address wallet, address identity, uint16 country) external;
    function deleteIdentity(address wallet) external;
    function isVerified(address wallet) external view returns (bool);
    function enableEligibilityChecks() external;
    function disableEligibilityChecks() external;
    function addClaimTopic(uint256 topic) external;
    function removeClaimTopic(uint256 topic) external;
    function addClaimTopicForIdentityType(uint256 identityType, uint256 topic) external;
    function removeClaimTopicForIdentityType(uint256 identityType, uint256 topic) external;
    function addTrustedIssuer(address issuer, uint256[] calldata topics) external;
    function updateIssuerClaimTopics(address issuer, uint256[] calldata topics) external;
    function removeTrustedIssuer(address issuer) external;
}

interface ITrexSuiteStorageInit {
    function init(address manager, address registry, address identityFactory) external;
}

interface ITrexSuiteCompliance {
    function init(address token, address manager, address[] calldata modules, bytes[] calldata settings) external;
    function addModule(address module) external;
    function removeModule(address module) external;
    function forceRemoveModule(address module) external;
}

interface ITrexSuiteBeacon {
    function owner() external view returns (address);
    function implementation() external view returns (address);
    function renounceOwnership() external;
}

interface ITrexEndpointClaimValidator {
    function factory() external view returns (address);
}

struct TrexEndpointClaimData {
    uint256 issuedAt;
    uint256 validUntil;
    bytes32 metadataHash;
    bytes payload;
}

interface ITrexEndpointClaimIdentity {
    struct KeyParam {
        bytes32 keyHash;
        uint256 purpose;
        uint256 keyType;
        bytes signerData;
        bytes clientData;
    }

    struct ModuleInstall {
        uint256 moduleType;
        address module;
        bytes initData;
        uint256 purpose;
    }

    function initialize(uint256 identityType, KeyParam[] calldata keys, ModuleInstall[] calldata modules) external;
    function registryModule() external view returns (address);
    function identityFactory() external view returns (address);
    function getKeysByPurpose(uint256 purpose) external view returns (bytes32[] memory);

    function addClaim(
        uint256 topic,
        uint256 scheme,
        address issuer,
        bytes calldata signature,
        TrexEndpointClaimData calldata data,
        string calldata uri
    ) external returns (bytes32);

    function getClaim(bytes32 claimId)
        external
        view
        returns (uint256, uint256, address, bytes memory, TrexEndpointClaimData memory, string memory);

    function getClaimIdsByTopic(uint256 topic) external view returns (bytes32[] memory);
}

/// @dev T-REX 5.0.1 selector-to-role rows in upstream order. Each row is
///      four selector bytes followed by the number of its suite role.
library TrexV5SuiteWiring {
    uint256 internal constant MANAGEMENT_KEY_PURPOSE = 1;
    uint256 private constant ECDSA_KEY_TYPE = 1;
    uint256 private constant VALIDATOR_MODULE_TYPE = 1;
    uint256 private constant FALLBACK_MODULE_TYPE = 3;
    uint256 private constant SMART_CONTRACT_IDENTITY_TYPE = 6;

    bytes private constant TOKEN_ROLES = hex"c47f00270a" // setName(string) TOKEN_MANAGER
        hex"b84c82460a" // setSymbol(string) TOKEN_MANAGER
        hex"3d1ddc5b0b" // setOnchainID(address) IDENTITY_MANAGER
        hex"cbf3f8610b" // setIdentityRegistry(address) IDENTITY_MANAGER
        hex"f89817890b" // setCompliance(address) IDENTITY_MANAGER
        hex"6a003f4f0b" // setRoute(bytes2,bytes,address) IDENTITY_MANAGER
        hex"e645d0440b" // setPeer(bytes32,bytes) IDENTITY_MANAGER
        hex"4d05f1b102" // delegateOut(address,bytes,uint256) AGENT
        hex"eedfa9c002" // instructRecall(bytes,uint256,address) AGENT
        hex"b3aa5a9702" // resend(uint8,uint256,bytes) AGENT
        hex"40c10f1903" // mint(address,uint256) AGENT_MINTER
        hex"6857310703" // batchMint(address[],uint256[]) AGENT_MINTER
        hex"9dc29fac04" // burn(address,uint256) AGENT_BURNER
        hex"4a6cc67704" // batchBurn(address[],uint256[]) AGENT_BURNER
        hex"125c4a3305" // freezePartialTokens(address,uint256) AGENT_PARTIAL_FREEZER
        hex"fc7e5fa805" // batchFreezePartialTokens(address[],uint256[]) AGENT_PARTIAL_FREEZER
        hex"1fe56f7d05" // unfreezePartialTokens(address,uint256) AGENT_PARTIAL_FREEZER
        hex"4710362d05" // batchUnfreezePartialTokens(address[],uint256[]) AGENT_PARTIAL_FREEZER
        hex"c69c09cf06" // setAddressFrozen(address,bool) AGENT_ADDRESS_FREEZER
        hex"1a7af37906" // batchSetAddressFrozen(address[],bool[]) AGENT_ADDRESS_FREEZER
        hex"9285948a07" // recoveryAddress(address,address,address) AGENT_RECOVERY_ADDRESS
        hex"9fc1d0e708" // forcedTransfer(address,address,uint256) AGENT_FORCED_TRANSFER
        hex"42a47abc08" // batchForcedTransfer(address[],address[],uint256[]) AGENT_FORCED_TRANSFER
        hex"8456cb5909" // pause() AGENT_PAUSER
        hex"3f4ba83a09"; // unpause() AGENT_PAUSER

    bytes private constant REGISTRY_ROLES = hex"23e0e37001" // disableEligibilityChecks() OWNER
        hex"8f5757ab01" // enableEligibilityChecks() OWNER
        hex"9f63ea9801" // addTrustedIssuer(address,uint256[]) OWNER
        hex"b93d28eb01" // removeTrustedIssuer(address) OWNER
        hex"04bc7e8401" // updateIssuerClaimTopics(address,uint256[]) OWNER
        hex"c7b2255101" // addClaimTopic(uint256) OWNER
        hex"0829784601" // removeClaimTopic(uint256) OWNER
        hex"a3a81a9f01" // addClaimTopicForIdentityType(uint256,uint256) OWNER
        hex"d8b8b89901" // removeClaimTopicForIdentityType(uint256,uint256) OWNER
        hex"454a03e002" // registerIdentity(address,address,uint16) AGENT
        hex"653dc9f102" // batchRegisterIdentity(address[],address[],uint16[]) AGENT
        hex"8e098ca102" // updateIdentity(address,address) AGENT
        hex"a8d29d1d02"; // deleteIdentity(address) AGENT

    bytes private constant STORAGE_ROLES = hex"690a49f90e" // bindIdentityRegistry(address) IRS_BINDER
        hex"97a012f701" // unbindIdentityRegistry(address) OWNER
        hex"a53410dd0f" // addIdentityToStorage(address,address,uint16) IRS_WRITER
        hex"e805cf860f" // modifyStoredIdentity(address,address) IRS_WRITER
        hex"cf191bcd0f"; // removeIdentityFromStorage(address) IRS_WRITER

    bytes private constant COMPLIANCE_ROLES = hex"a063246101" // removeModule(address) OWNER
        hex"907182d101" // forceRemoveModule(address) OWNER
        hex"0a6d7cf101" // addAndSetModule(address,bytes[]) OWNER
        hex"1ed86f1901" // addModule(address) OWNER
        hex"efb22d3301" // callModuleFunction(bytes,address) OWNER
        hex"3ff5aa0201" // bindToken(address) OWNER
        hex"40db3b5001" // unbindToken(address) OWNER
        hex"694e405901" // resyncModuleTypes(address) OWNER
        hex"6a21ea6d10" // setDefaultValidityWindow(uint64) COMPLIANCE_MANAGER
        hex"8ed02b2910" // setReconciliationWindow(bytes32,uint64) COMPLIANCE_MANAGER
        hex"775d1a6c10" // setIssuancePaused(bytes32,bool) COMPLIANCE_MANAGER
        hex"1d28501c02" // requestTransferValidation(bytes,bytes,uint256,uint256,bytes) AGENT
        hex"b6322e5211" // discardExpiredValidations(uint256[]) VALIDATION_KEEPER
        hex"a61040f711"; // resolveStuckValidation(uint256) VALIDATION_KEEPER

    function endpointIdentityInit(address governor, address validator) internal pure returns (bytes memory) {
        bytes memory signer = abi.encodePacked(governor);
        ITrexEndpointClaimIdentity.KeyParam[] memory keys = new ITrexEndpointClaimIdentity.KeyParam[](1);
        keys[0] =
            ITrexEndpointClaimIdentity.KeyParam(keccak256(signer), MANAGEMENT_KEY_PURPOSE, ECDSA_KEY_TYPE, signer, "");

        // The validator receives no seed key. Claim handlers receive only their selector
        // and no key purpose. Identity's native key getters use the same validator.
        ITrexEndpointClaimIdentity.ModuleInstall[] memory modules = new ITrexEndpointClaimIdentity.ModuleInstall[](4);
        modules[0] = ITrexEndpointClaimIdentity.ModuleInstall(VALIDATOR_MODULE_TYPE, validator, "", 0);
        modules[1] = _claimHandler(validator, ITrexEndpointClaimIdentity.addClaim.selector);
        modules[2] = _claimHandler(validator, ITrexEndpointClaimIdentity.getClaim.selector);
        modules[3] = _claimHandler(validator, ITrexEndpointClaimIdentity.getClaimIdsByTopic.selector);

        return abi.encodeCall(ITrexEndpointClaimIdentity.initialize, (SMART_CONTRACT_IDENTITY_TYPE, keys, modules));
    }

    function _claimHandler(address validator, bytes4 selector)
        private
        pure
        returns (ITrexEndpointClaimIdentity.ModuleInstall memory)
    {
        return ITrexEndpointClaimIdentity.ModuleInstall(FALLBACK_MODULE_TYPE, validator, abi.encodePacked(selector), 0);
    }

    function wire(ITrexSuiteManager manager, address[5] memory proxies, address endpoint, address issuer)
        internal
        returns (uint32 domain)
    {
        domain = manager.createDomain("TRUST");
        manager.assign(domain, proxies[1]);
        manager.assign(domain, proxies[3]);

        _assign(manager, proxies[1], domain, TOKEN_ROLES);
        _assign(manager, proxies[2], domain, REGISTRY_ROLES);
        _assign(manager, proxies[3], domain, STORAGE_ROLES);
        _assign(manager, proxies[4], domain, COMPLIANCE_ROLES);

        // Six token permissions belong to the adapter. The other writers
        // have only the roles needed for registry, storage and module gates.
        for (uint32 role = 3; role <= 8; ++role) {
            manager.grantRole(_role(domain, role), endpoint, 0);
        }
        manager.grantRole(_role(domain, 1), address(this), 0);
        manager.grantRole(_role(domain, 2), address(this), 0);
        manager.grantRole(_role(domain, 2), proxies[1], 0);
        manager.grantRole(_role(domain, 15), proxies[2], 0);
        manager.grantRole(_role(domain, 9), issuer, 0);
        manager.grantRole(_role(domain, 10), issuer, 0);

        uint64 locked = _custom(domain, "TRUST_LOCKED");
        uint64 issuerAdmin = _custom(domain, "TRUST_ISSUER_ADMIN");
        manager.grantRole(issuerAdmin, issuer, 0);
        for (uint32 role = 1; role <= 17; ++role) {
            manager.setRoleAdmin(_role(domain, role), role == 9 || role == 10 ? issuerAdmin : locked);
        }
        manager.setRoleAdmin(issuerAdmin, issuerAdmin);
        manager.setRoleAdmin(locked, locked);
    }

    function _assign(ITrexSuiteManager manager, address target, uint32 domain, bytes memory rows) private {
        bytes4[] memory single = new bytes4[](1);
        for (uint256 i; i < rows.length; i += 5) {
            bytes5 row;
            assembly ("memory-safe") { row := mload(add(add(rows, 0x20), i)) }
            single[0] = bytes4(row);
            manager.setTargetFunctionRole(target, single, _role(domain, uint8(uint40(row))));
        }
    }

    function _role(uint32 domain, uint32 role) private pure returns (uint64) {
        return (uint64(domain) << 32) | role;
    }

    function _custom(uint32 domain, bytes32 label) private pure returns (uint64) {
        return _role(domain, uint32(uint256(keccak256(abi.encode(label)))) | 0x80000000);
    }
}
