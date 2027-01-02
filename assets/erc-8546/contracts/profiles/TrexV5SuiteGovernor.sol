// SPDX-License-Identifier: BSD-3-Clause
pragma solidity 0.8.36;

import {TrustKernelTypes} from "../generated/IERCTrustKernel.sol";
import {TrustZeroAddress, TrustReentrancy} from "../TrustErrors.sol";
import {ERC3643V5Adapter} from "./ERC3643V5Adapter.sol";
import {TrexV5ProfileTypes} from "./TrexV5ProfileTypes.sol";
import {TrexV5EmptyIdentityFactory} from "./TrexV5EmptyIdentityFactory.sol";
import {TrexV5Sealing} from "./TrexV5Sealing.sol";
import {
    ITrexEndpointClaimIdentity,
    ITrexEndpointClaimValidator,
    ITrexSuiteBeacon,
    ITrexSuiteCompliance,
    ITrexSuiteManager,
    ITrexSuiteRegistry,
    ITrexSuiteStorageInit,
    ITrexSuiteTokenInit,
    TrexEndpointClaimData,
    TrexV5SuiteWiring
} from "./TrexV5SuiteWiring.sol";

/// @notice One-time deployment and restricted issuer gate for the Verified Full reference unit.
/// @dev An integrator checks the manifest against the exact T-REX source and linked artifacts.
contract TrexV5SuiteGovernor {
    struct CodePin {
        address account;
        bytes32 runtimeHash;
    }

    struct CreationCode {
        CodePin[] beacon;
        CodePin[] proxy;
        CodePin[] adapter;
        CodePin[] rule;
        CodePin[] tracker;
    }

    struct Deployment {
        CodePin[5] implementations;
        CodePin emptyFactory;
        CodePin gatewayRegistry;
        CodePin identityImplementation;
        CodePin identityValidator;
        CodePin adapterSealingLibrary;
        CodePin[] linkedLibraries;
        string name;
        string symbol;
        uint8 decimals;
    }

    struct EndpointClaim {
        uint256 topic;
        uint256 scheme;
        address issuer;
        bytes signature;
        TrexEndpointClaimData data;
        string uri;
    }

    enum EditIssuer {
        Add,
        Update,
        Remove
    }
    enum EditModule {
        Add,
        Remove,
        ForceRemove
    }

    uint256 private constant ACCESS_MANAGER = 0;
    uint256 private constant TOKEN = 1;
    uint256 private constant REGISTRY = 2;
    uint256 private constant STORAGE = 3;
    uint256 private constant COMPLIANCE = 4;

    address public immutable issuer;
    address public immutable director;
    address public endpoint;
    address public rule;
    address public tracker;
    address public endpointIdentity;
    address public endpointIdentityBeacon;
    bytes32 public manifestHash;
    uint32 public domain;

    address[5] private _proxies;
    address[5] private _beacons;
    bytes32[5] private _proxyHashes;
    bytes32[5] private _implementationHashes;
    bool private _deploymentStarted;
    bool private _sealed;
    bool private _entered;
    bool private _eligibilityEnabled;
    bytes32 private _typedTopicsDigest;
    mapping(uint256 => mapping(uint256 => bool)) private _typedTopics;

    error Unauthorized(address account);
    error InvalidPin(address account);
    error InvalidDeployment();
    error ProtectedWallet(address wallet);
    error ProtectedModule(address module);
    error EndpointNotVerified();

    event SuiteSealed(address indexed endpoint, address indexed token, bytes32 manifestHash, uint32 domain);

    modifier issuerGate() {
        if (msg.sender != issuer) revert Unauthorized(msg.sender);
        if (!_sealed) revert InvalidDeployment();
        if (_entered) revert TrustReentrancy();
        _entered = true;
        _;
        _entered = false;
    }

    modifier onlyDirector() {
        if (msg.sender != director) revert Unauthorized(msg.sender);
        _;
    }

    constructor(address issuer_, address director_) {
        if (issuer_ == address(0) || director_ == address(0)) revert TrustZeroAddress();
        issuer = issuer_;
        director = director_;
    }

    function deploy(Deployment calldata config, CreationCode calldata code) external onlyDirector returns (address) {
        if (_deploymentStarted) revert InvalidDeployment();
        _deploymentStarted = true;
        _verifyInputs(config);
        _deployProxies(config, code);
        endpoint = _create(code.adapter, abi.encode(_proxies[TOKEN], address(this), true));
        ERC3643V5Adapter adapter = ERC3643V5Adapter(endpoint);
        if (
            adapter.token() != _proxies[TOKEN] || adapter.governor() != address(this) || !adapter.isVerifiedFull()
                || adapter.sealingLibrary() != config.adapterSealingLibrary.account
        ) revert InvalidDeployment();

        rule = _create(code.rule, abi.encode(endpoint, _proxies[COMPLIANCE]));
        tracker = _create(code.tracker, abi.encode(endpoint, _proxies[COMPLIANCE]));
        domain = TrexV5SuiteWiring.wire(ITrexSuiteManager(_proxies[ACCESS_MANAGER]), _proxies, endpoint, issuer);

        _deployEndpointIdentity(config, code);
        ITrexSuiteRegistry registry = ITrexSuiteRegistry(_proxies[REGISTRY]);
        if (registry.identityFactory() != config.emptyFactory.account) revert InvalidDeployment();
        registry.registerIdentity(endpoint, endpointIdentity, 0);
        ITrexSuiteCompliance policy = ITrexSuiteCompliance(_proxies[COMPLIANCE]);
        policy.addModule(rule);
        policy.addModule(tracker);
        _eligibilityEnabled = true;
        _requireVerified();

        for (uint256 i; i < 5; ++i) {
            _proxyHashes[i] = _proxies[i].codehash;
            ITrexSuiteBeacon(_beacons[i]).renounceOwnership();
        }
        ITrexSuiteManager(_proxies[ACCESS_MANAGER]).renounceRole(0, address(this));

        manifestHash = keccak256(
            abi.encode(
                block.chainid,
                address(this),
                address(this).codehash,
                issuer,
                director,
                config,
                code,
                _proxies,
                _proxyHashes,
                _beacons,
                endpoint,
                endpoint.codehash,
                rule,
                rule.codehash,
                tracker,
                tracker.codehash,
                endpointIdentity,
                endpointIdentity.codehash,
                endpointIdentityBeacon,
                endpointIdentityBeacon.codehash
            )
        );
        _sealed = true;
        adapter.activateSeal(
            rule,
            tracker,
            TrexV5Sealing.Configuration(
                manifestHash,
                _implementationHashes[TOKEN],
                _implementationHashes[REGISTRY],
                _implementationHashes[COMPLIANCE],
                _declaredIdentityRules()
            ),
            new TrexV5ProfileTypes.ImportEntry[](0)
        );
        emit SuiteSealed(endpoint, _proxies[TOKEN], manifestHash, domain);
        return endpoint;
    }

    function _verifyInputs(Deployment calldata config) private view {
        _checkPin(config.emptyFactory);
        if (config.emptyFactory.runtimeHash != keccak256(type(TrexV5EmptyIdentityFactory).runtimeCode)) {
            revert InvalidPin(config.emptyFactory.account);
        }
        _checkPin(config.gatewayRegistry);
        _checkPin(config.identityImplementation);
        _checkPin(config.identityValidator);
        // The validator's factory recognizes no globally trusted issuer, so claim writes
        // on the endpoint Identity require its own management key.
        if (ITrexEndpointClaimValidator(config.identityValidator.account).factory() != config.emptyFactory.account) {
            revert InvalidDeployment();
        }
        _checkPin(config.adapterSealingLibrary);
        for (uint256 i; i < config.implementations.length; ++i) {
            _checkPin(config.implementations[i]);
        }
        // The pinned token and compliance artifacts link five and two libraries.
        if (config.linkedLibraries.length != 7) revert InvalidDeployment();
        for (uint256 i; i < config.linkedLibraries.length; ++i) {
            CodePin calldata current = config.linkedLibraries[i];
            _checkPin(current);
            for (uint256 j; j < i; ++j) {
                if (config.linkedLibraries[j].account == current.account) revert InvalidPin(current.account);
            }
        }
    }

    function _deployEndpointIdentity(Deployment calldata config, CreationCode calldata code) private {
        address implementation = config.identityImplementation.account;
        address validator = config.identityValidator.account;
        address beaconAddress = _create(code.beacon, abi.encode(implementation, address(this)));
        address identity = _create(
            code.proxy, abi.encode(beaconAddress, TrexV5SuiteWiring.endpointIdentityInit(address(this), validator))
        );

        ITrexEndpointClaimIdentity account = ITrexEndpointClaimIdentity(identity);
        if (account.registryModule() != validator || account.identityFactory() != config.emptyFactory.account) {
            revert InvalidDeployment();
        }
        bytes32[] memory managers = account.getKeysByPurpose(TrexV5SuiteWiring.MANAGEMENT_KEY_PURPOSE);
        if (managers.length != 1 || managers[0] != keccak256(abi.encodePacked(address(this)))) {
            revert InvalidDeployment();
        }

        ITrexSuiteBeacon beacon = ITrexSuiteBeacon(beaconAddress);
        beacon.renounceOwnership();
        if (beacon.owner() != address(0) || beacon.implementation() != implementation) revert InvalidDeployment();
        endpointIdentity = identity;
        endpointIdentityBeacon = beaconAddress;
    }

    function _deployProxies(Deployment calldata config, CreationCode calldata code) private {
        _beacons[ACCESS_MANAGER] =
            _create(code.beacon, abi.encode(config.implementations[ACCESS_MANAGER].account, address(this)));
        _proxies[ACCESS_MANAGER] = _create(
            code.proxy,
            abi.encode(_beacons[ACCESS_MANAGER], abi.encodeCall(ITrexSuiteManager.initialize, (address(this))))
        );
        for (uint256 i = 1; i < 5; ++i) {
            _beacons[i] = _create(code.beacon, abi.encode(config.implementations[i].account, address(this)));
        }
        for (uint256 i; i < 5; ++i) {
            _implementationHashes[i] = config.implementations[i].runtimeHash;
        }

        // The five beacons and manager proxy consume the first six CREATE
        // nonces. The storage and compliance constructors need the next
        // registry and token addresses before those proxies are initialized.
        address registry = _createdAddress(8);
        address predictedToken = _createdAddress(10);
        address manager = _proxies[ACCESS_MANAGER];
        _proxies[STORAGE] = _create(
            code.proxy,
            abi.encode(
                _beacons[STORAGE],
                abi.encodeCall(ITrexSuiteStorageInit.init, (manager, registry, config.emptyFactory.account))
            )
        );
        _proxies[REGISTRY] = _create(
            code.proxy,
            abi.encode(
                _beacons[REGISTRY],
                abi.encodeCall(
                    ITrexSuiteRegistry.init,
                    (_proxies[STORAGE], manager, new uint256[](0), new address[](0), new uint256[][](0))
                )
            )
        );
        if (_proxies[REGISTRY] != registry) revert InvalidDeployment();

        _proxies[COMPLIANCE] = _create(
            code.proxy,
            abi.encode(
                _beacons[COMPLIANCE],
                abi.encodeCall(ITrexSuiteCompliance.init, (predictedToken, manager, new address[](0), new bytes[](0)))
            )
        );
        _proxies[TOKEN] = _create(
            code.proxy,
            abi.encode(
                _beacons[TOKEN],
                abi.encodeCall(
                    ITrexSuiteTokenInit.init,
                    (
                        config.name,
                        config.symbol,
                        config.decimals,
                        registry,
                        _proxies[COMPLIANCE],
                        config.gatewayRegistry.account,
                        address(0),
                        manager
                    )
                )
            )
        );
        if (_proxies[TOKEN] != predictedToken) revert InvalidDeployment();
    }

    function issuerGateActive() external view returns (bool) {
        return _entered;
    }

    function liveSeal(address candidate) external view returns (bool) {
        if (!_sealed || endpoint != candidate) return false;
        for (uint256 i; i < 5; ++i) {
            if (_proxies[i].codehash != _proxyHashes[i]) return false;
            ITrexSuiteBeacon beacon = ITrexSuiteBeacon(_beacons[i]);
            if (beacon.owner() != address(0) || beacon.implementation().codehash != _implementationHashes[i]) {
                return false;
            }
        }
        return true;
    }

    function topology() external view returns (address[5] memory proxies, address[5] memory beacons) {
        return (_proxies, _beacons);
    }

    function registerWallet(address wallet, address identity, uint16 country) external issuerGate {
        ITrexSuiteRegistry(_proxies[REGISTRY]).registerIdentity(wallet, identity, country);
    }

    function deleteWallet(address wallet) external issuerGate {
        if (wallet == endpoint) revert ProtectedWallet(wallet);
        ITrexSuiteRegistry(_proxies[REGISTRY]).deleteIdentity(wallet);
    }

    function editModule(EditModule edit, address module) external issuerGate {
        if (module == rule || module == tracker) revert ProtectedModule(module);
        ITrexSuiteCompliance policy = ITrexSuiteCompliance(_proxies[COMPLIANCE]);
        if (edit == EditModule.Add) policy.addModule(module);
        else if (edit == EditModule.Remove) policy.removeModule(module);
        else policy.forceRemoveModule(module);
        ERC3643V5Adapter(endpoint).rebindProfileConfiguration(TrustKernelTypes.BindingKind.POLICY, bytes32(0));
    }

    function editTrustedIssuer(EditIssuer edit, address claimIssuer, uint256[] calldata topics) external issuerGate {
        ITrexSuiteRegistry registry = ITrexSuiteRegistry(_proxies[REGISTRY]);
        if (edit == EditIssuer.Add) registry.addTrustedIssuer(claimIssuer, topics);
        else if (edit == EditIssuer.Update) registry.updateIssuerClaimTopics(claimIssuer, topics);
        else registry.removeTrustedIssuer(claimIssuer);
        _refreshIdentityBinding();
    }

    function editGlobalClaimTopic(uint256 topic, bool add) external issuerGate {
        ITrexSuiteRegistry registry = ITrexSuiteRegistry(_proxies[REGISTRY]);
        if (add) registry.addClaimTopic(topic);
        else registry.removeClaimTopic(topic);
        _refreshIdentityBinding();
    }

    function editTypedClaimTopic(uint256 identityType, uint256 topic, bool add) external issuerGate {
        ITrexSuiteRegistry registry = ITrexSuiteRegistry(_proxies[REGISTRY]);
        if (add) registry.addClaimTopicForIdentityType(identityType, topic);
        else registry.removeClaimTopicForIdentityType(identityType, topic);
        if (_typedTopics[identityType][topic] != add) {
            _typedTopics[identityType][topic] = add;
            _typedTopicsDigest ^= keccak256(abi.encode(identityType, topic));
        }
        _refreshIdentityBinding();
    }

    function setEligibilityChecks(bool enabled) external issuerGate {
        ITrexSuiteRegistry registry = ITrexSuiteRegistry(_proxies[REGISTRY]);
        if (enabled) registry.enableEligibilityChecks();
        else registry.disableEligibilityChecks();
        _eligibilityEnabled = enabled;
        _refreshIdentityBinding();
    }

    function addEndpointClaims(EndpointClaim[] calldata claims) external issuerGate returns (bytes32[] memory ids) {
        ids = new bytes32[](claims.length);
        for (uint256 i; i < claims.length; ++i) {
            EndpointClaim calldata claim = claims[i];
            ids[i] = ITrexEndpointClaimIdentity(endpointIdentity)
                .addClaim(claim.topic, claim.scheme, claim.issuer, claim.signature, claim.data, claim.uri);
        }
        _requireVerified();
    }

    function configureAuthority(bytes32 authorityRef, address account, bool active) external onlyDirector {
        if (!_sealed) revert InvalidDeployment();
        ERC3643V5Adapter(endpoint).configureAuthority(authorityRef, account, active);
    }

    function configureIssuerAuthority(bytes32 authorityRef, address account, bool active) external onlyDirector {
        if (!_sealed) revert InvalidDeployment();
        ERC3643V5Adapter(endpoint).configureIssuerAuthority(authorityRef, account, active);
    }

    function _refreshIdentityBinding() private {
        _requireVerified();
        ERC3643V5Adapter(endpoint)
            .rebindProfileConfiguration(TrustKernelTypes.BindingKind.IDENTITY, _declaredIdentityRules());
    }

    function _requireVerified() private view {
        if (!ITrexSuiteRegistry(_proxies[REGISTRY]).isVerified(endpoint)) revert EndpointNotVerified();
    }

    function _declaredIdentityRules() private view returns (bytes32) {
        return keccak256(abi.encode(_eligibilityEnabled, _typedTopicsDigest));
    }

    function _checkPin(CodePin calldata pin) private view {
        if (pin.account.code.length == 0 || pin.account.codehash != pin.runtimeHash) revert InvalidPin(pin.account);
    }

    function _createdAddress(uint8 nonce) private view returns (address) {
        return address(uint160(uint256(keccak256(abi.encodePacked(hex"d694", address(this), nonce)))));
    }

    function _create(CodePin[] calldata parts, bytes memory arguments) private returns (address deployed) {
        if (parts.length == 0) revert InvalidDeployment();
        uint256 size = arguments.length;
        for (uint256 i; i < parts.length; ++i) {
            _checkPin(parts[i]);
            if (parts[i].account.code.length < 2) revert InvalidPin(parts[i].account);
            size += parts[i].account.code.length - 1;
        }
        bytes memory creation = new bytes(size);
        uint256 offset;
        for (uint256 i; i < parts.length; ++i) {
            address part = parts[i].account;
            uint256 length = part.code.length - 1;
            uint256 prefix;
            assembly ("memory-safe") {
                extcodecopy(part, 0, 0, 1)
                prefix := byte(0, mload(0))
                extcodecopy(part, add(add(creation, 0x20), offset), 1, length)
            }
            if (prefix != 0) revert InvalidPin(part);
            offset += length;
        }
        assembly ("memory-safe") {
            mcopy(add(add(creation, 0x20), offset), add(arguments, 0x20), mload(arguments))
            deployed := create(0, add(creation, 0x20), mload(creation))
        }
        if (deployed == address(0)) revert InvalidDeployment();
    }
}
