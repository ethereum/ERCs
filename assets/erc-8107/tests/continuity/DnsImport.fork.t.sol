// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {TrustRegistry} from "../../contracts/TrustRegistry.sol";
import {
    TrustLevel,
    TrustAttestation,
    TrustPath,
    ValidationParams,
    InvalidSignature,
    NotAuthorized
} from "../../contracts/ITrustRegistry.sol";
import {RegistrationBoundary as RB} from "./RegistrationBoundary.sol";
import {BoundaryRecorder} from "./BoundaryRecorder.sol";

interface IRegistryD {
    function owner(bytes32 node) external view returns (address);
    function setResolver(bytes32 node, address resolver) external;
    function setApprovalForAll(address operator, bool approved) external;
}

interface IBaseD {
    function owner() external view returns (address);
    function addController(address controller) external;
    function register(uint256 id, address owner, uint256 duration) external returns (uint256);
    function nameExpires(uint256 id) external view returns (uint256);
}

interface IWrapperD {
    function wrap(bytes calldata name, address wrappedOwner, address resolver) external;
    function ownerOf(uint256 id) external view returns (address);
    function getData(uint256 id) external view returns (address, uint32, uint64);
}

interface IResolverD {
    function setAddr(bytes32 node, address a) external;
}

struct RRSetWithSignature {
    bytes rrset;
    bytes sig;
}

/// RRUtils.SignedSet of the deployed DNSSEC oracle
struct SignedSet {
    uint16 typeCovered;
    uint8 algorithm;
    uint8 labels;
    uint32 ttl;
    uint32 expiration;
    uint32 inception;
    uint16 keytag;
    bytes signerName;
    bytes data;
    bytes name;
}

interface IDnssecOracleD {
    function verifyRRSetNow(RRSetWithSignature[] memory input) external view returns (SignedSet[] memory);
}

interface IDnsRegistrarD {
    error StaleProof(bytes, uint16, uint32, bytes28, uint32, bytes28);

    function oracle() external view returns (address);
    function proveAndClaim(bytes memory name, RRSetWithSignature[] memory input) external;
}

/// A contract controller that accepts any ERC-1271 signature while it controls the name
contract ContractHolder {
    function isValidSignature(bytes32, bytes calldata) external pure returns (bytes4) {
        return 0x1626ba7e;
    }
}

/// A second-level name imported from DNS, on deployed mainnet ENS after the ENSv2 launch.
/// The DNSRegistrar, the registry, the NameWrapper and the resolver are the deployed
/// contracts. Only the DNSSEC oracle's answer is mocked: it stands for a proof that verifies,
/// from whoever can sign for the domain at that time. These tests therefore say nothing about
/// how such a proof is obtained. G is an unwrapped `.eth` second-level name, D the DNS name.
/// Run: forge test --fork-url <mainnet> --fork-block-number 26682985 --match-contract DnsImportForkTest -vv
contract DnsImportForkTest is BoundaryRecorder {
    uint256 constant PINNED_BLOCK = 26_682_985;
    IRegistryD constant ENS = IRegistryD(0x00000000000C2E074eC69A0dFb2997BA6C7d2e1e);
    IWrapperD constant WRAPPER = IWrapperD(0xD4416b13d2b3a9aBae7AcD5D6C2BbDBE25686401);
    IBaseD constant BASE = IBaseD(0x57f1887a8BF19b14fC0dF6Fd9B2acc9Af147eA85);
    IResolverD constant RESOLVER = IResolverD(0x231b0Ee14048e9dCcD1d247744d114a4EB5E8E63);

    string constant G_LABEL = "erc8107-dns-gate";
    string constant D_LABEL = "erc8107-dns-import";
    bytes32 constant TYPE = keccak256("erc-8107 dns");

    uint256 constant G_KEY = uint256(keccak256("erc-8107 dns G"));
    uint256 constant H1_KEY = uint256(keccak256("erc-8107 dns H1"));
    uint256 constant H2_KEY = uint256(keccak256("erc-8107 dns H2"));
    address immutable H1 = vm.addr(H1_KEY);
    address immutable H2 = vm.addr(H2_KEY);
    address immutable RELAYER = vm.addr(uint256(keccak256("erc-8107 dns relayer")));

    TrustRegistry registry;
    IDnsRegistrarD dnsRegistrar;
    bytes32 G;
    bytes32 D;
    bytes32 X;
    uint64 firstBlock;
    uint32 proofTime;

    function setUp() public {
        if (block.chainid != 1 || block.number != PINNED_BLOCK) vm.skip(true);
        registry = new TrustRegistry(address(ENS), address(WRAPPER), 50_000);
        G = _node(RB.ETH_NODE, G_LABEL);
        bytes32 com = _node(bytes32(0), "com");
        D = _node(com, D_LABEL);
        X = _node(RB.ETH_NODE, "erc8107-dns-x");
        dnsRegistrar = IDnsRegistrarD(ENS.owner(com));
        assertEq(ENS.owner(D), address(0), "name unused at the pinned block");
        proofTime = uint32(block.timestamp) - 1 days;

        firstBlock = uint64(block.number) + 1;
        vm.recordLogs();
        _step();
        // ENSv1 registration closed with the ENSv2 launch, so the test registers G as a controller
        vm.prank(BASE.owner());
        BASE.addController(address(this));
        BASE.register(uint256(keccak256(bytes(G_LABEL))), vm.addr(G_KEY), 3650 days);
        _pushRecorded();
    }

    // ── harness ────────────────────────────────────────────────────────────────

    function _step() internal {
        vm.warp(block.timestamp + 12);
        vm.roll(block.number + 1);
        _beginBlock(uint64(block.number));
        _nextTx();
    }

    /// `erc8107-dns-import.com` in DNS wire format
    function _wire() internal pure returns (bytes memory) {
        return abi.encodePacked(uint8(bytes(D_LABEL).length), D_LABEL, uint8(3), "com", uint8(0));
    }

    /// The oracle verifies a TXT record `a=<owner>` at `_ens.<name>`, signed at `inception`
    function _dnsNames(address owner, uint32 inception) internal {
        bytes memory name = abi.encodePacked(uint8(4), "_ens", _wire());
        bytes memory txt = abi.encodePacked("a=", vm.toString(owner));
        bytes memory rdata = abi.encodePacked(uint8(txt.length), txt);
        SignedSet[] memory sets = new SignedSet[](1);
        sets[0] = SignedSet({
            typeCovered: 16,
            algorithm: 13,
            labels: 3,
            ttl: 3600,
            expiration: inception + 14 days,
            inception: inception,
            keytag: 0,
            signerName: _wire(),
            data: abi.encodePacked(name, uint16(16), uint16(1), uint32(3600), uint16(rdata.length), rdata),
            name: name
        });
        vm.mockCall(
            dnsRegistrar.oracle(), abi.encodeWithSelector(IDnssecOracleD.verifyRRSetNow.selector), abi.encode(sets)
        );
    }

    /// An account with no authority over the name submits the proof
    function _claim() internal {
        _step();
        vm.prank(RELAYER);
        dnsRegistrar.proveAndClaim(_wire(), new RRSetWithSignature[](1));
        _pushRecorded();
    }

    function _claimFor(address owner) internal {
        _dnsNames(owner, ++proofTime);
        _claim();
        assertEq(ENS.owner(D), owner, "registry owner");
    }

    function _setAddr(address holder, address a) internal {
        vm.startPrank(holder);
        ENS.setResolver(D, address(RESOLVER));
        RESOLVER.setAddr(D, a);
        vm.stopPrank();
    }

    function _sign(uint256 key, bytes32 from, bytes32 to, uint64 expiry)
        internal
        view
        returns (TrustAttestation memory att, bytes memory sig)
    {
        att = TrustAttestation(from, to, TrustLevel.Full, bytes32(0), expiry, registry.getNonce(from) + 1);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, registry.hashAttestation(att));
        sig = abi.encodePacked(r, s, v);
    }

    function _attest(uint256 key, bytes32 from, bytes32 to, uint64 expiry) internal {
        (TrustAttestation memory att, bytes memory sig) = _sign(key, from, to, expiry);
        _step();
        registry.setTrust(att, sig);
        _pushRecorded();
    }

    function _params() internal pure returns (ValidationParams memory) {
        return ValidationParams(3, TrustLevel.Full, bytes32(0), true, new bytes32[](0));
    }

    function _p(bytes32 a, bytes32 b) internal pure returns (bytes32[] memory n) {
        n = new bytes32[](2);
        (n[0], n[1]) = (a, b);
    }

    function _p(bytes32 a, bytes32 b, bytes32 c) internal pure returns (bytes32[] memory n) {
        n = new bytes32[](3);
        (n[0], n[1], n[2]) = (a, b, c);
    }

    function _admits(bytes32[] memory nodes, address participant) internal view returns (bool) {
        return registry.validateParticipantAddress(address(this), TYPE, participant, TrustPath(nodes));
    }

    /// The continuity check on G -> D, with the logs of every block since setUp
    function _continuity() internal view returns (RB.Result memory) {
        string[] memory d = new string[](2);
        (d[0], d[1]) = (D_LABEL, "com");
        RB.NameProof[] memory proofs = new RB.NameProof[](2);
        (proofs[0], proofs[1]) = (_proof(G_LABEL), _proof(d));
        uint64 head = uint64(block.number);
        return RB.evaluate(
            registry, address(BASE), address(WRAPPER), _p(G, D), bytes32(0), proofs, _history(firstBlock, head), head
        );
    }

    function _assertNoCheckObjects() internal view {
        RB.Result memory r = _continuity();
        assertEq(uint8(r.verdict), uint8(RB.Verdict.Eligible), "continuity check");
        assertEq(uint8(r.reason), uint8(RB.Reason.None), "continuity reason");
        assertEq(BASE.nameExpires(uint256(keccak256(bytes(D_LABEL)))), 0, "D has no registrar expiry");
    }

    // ── cases ──────────────────────────────────────────────────────────────────

    /// A newer proof replaces the holder without its consent. The next holder inherits the
    /// attestation naming D, points D at its own address and passes the gate
    function test_Trustee_NextHolderInherits() public {
        registry.setIdentityGate(TYPE, G, _params());
        _claimFor(H1);
        _setAddr(H1, H1);
        _attest(G_KEY, G, D, 0);
        assertTrue(_admits(_p(G, D), H1), "H1 admitted");

        _claimFor(H2);
        assertTrue(registry.validateParticipantWithPath(address(this), TYPE, D, TrustPath(_p(G, D))), "by node");
        assertTrue(_admits(_p(G, D), H1), "addr record survives until H2 changes it");
        assertFalse(_admits(_p(G, D), H2), "H2 before it sets the record");
        _setAddr(H2, H2);
        assertTrue(_admits(_p(G, D), H2), "H2 admitted");
        assertFalse(_admits(_p(G, D), H1), "H1 replaced");
        _assertNoCheckObjects();
    }

    /// The next holder endorses from D at once, and the previous one loses all authority
    function test_Trustor_NextHolderEndorses() public {
        _claimFor(H1);
        _attest(G_KEY, G, D, 0);
        _claimFor(H2);

        (TrustAttestation memory att, bytes memory sig) = _sign(H1_KEY, D, X, 0);
        vm.expectRevert(InvalidSignature.selector);
        registry.setTrust(att, sig);
        vm.prank(H1);
        vm.expectRevert(abi.encodeWithSelector(NotAuthorized.selector, D, H1));
        registry.setDenial(D, X, bytes32(0), bytes32(0));

        assertFalse(registry.verifyPath(TrustPath(_p(G, D, X)), _params()), "no path yet");
        _attest(H2_KEY, D, X, 0);
        assertTrue(registry.verifyPath(TrustPath(_p(G, D, X)), _params()), "path through H2");
        _assertNoCheckObjects();
    }

    /// Where D is a gatekeeper, one attestation by the next holder admits an agent
    function test_Gatekeeper_NextHolderAdmits() public {
        _claimFor(H1);
        registry.setIdentityGate(TYPE, D, _params());
        assertFalse(registry.validateParticipantWithPath(address(this), TYPE, X, TrustPath(_p(D, X))), "before");
        _claimFor(H2);
        _attest(H2_KEY, D, X, 0);
        assertTrue(registry.validateParticipantWithPath(address(this), TYPE, X, TrustPath(_p(D, X))), "after");
    }

    /// The holder's own signature scheme does not matter: a contract holder is never called
    function test_ContractHolder_NotConsulted() public {
        address holder = address(new ContractHolder());
        _claimFor(holder);
        TrustAttestation memory att = TrustAttestation(D, X, TrustLevel.Full, bytes32(0), 0, 1);
        registry.setTrust(att, "");
        vm.expectCall(holder, "", 0);
        _claimFor(H2);
        att.nonce = 2;
        vm.expectRevert(InvalidSignature.selector);
        registry.setTrust(att, "");
    }

    /// Wrapping does not help. The NameWrapper still reports the previous holder, but the
    /// registry owner is no longer the NameWrapper, so control follows the new proof
    function test_Wrapped_NextHolderReplaces() public {
        _claimFor(H1);
        _step();
        vm.startPrank(H1);
        ENS.setApprovalForAll(address(WRAPPER), true);
        WRAPPER.wrap(_wire(), H1, address(0));
        vm.stopPrank();
        _pushRecorded();
        (, uint32 fuses,) = WRAPPER.getData(uint256(D));
        assertEq(fuses, 0, "not emancipated");
        _attest(G_KEY, G, D, 0);
        _attest(H1_KEY, D, X, 0);

        _claimFor(H2);
        assertEq(WRAPPER.ownerOf(uint256(D)), H1, "the NameWrapper still reports H1");
        (TrustAttestation memory att, bytes memory sig) = _sign(H1_KEY, D, G, 0);
        vm.expectRevert(InvalidSignature.selector);
        registry.setTrust(att, sig);
        _attest(H2_KEY, D, _node(X, "y"), 0);
        _assertNoCheckObjects();
    }

    /// An expiry on the attestation naming D bounds the inheritance
    function test_AttestationExpiryBounds() public {
        _claimFor(H1);
        uint64 expiry = uint64(block.timestamp + 30 days);
        _attest(G_KEY, G, D, expiry);
        _claimFor(H2);
        assertTrue(registry.verifyPath(TrustPath(_p(G, D)), _params()), "inherited until it expires");
        vm.warp(expiry + 1);
        assertFalse(registry.verifyPath(TrustPath(_p(G, D)), _params()), "expired");
    }

    /// Control: the registrar refuses a proof older than the last one, so H1's earlier proof
    /// does not take the name back
    function test_OlderProofRefused() public {
        _claimFor(H1);
        uint32 old = proofTime;
        _claimFor(H2);
        _dnsNames(H1, old);
        _step();
        vm.prank(RELAYER);
        vm.expectPartialRevert(IDnsRegistrarD.StaleProof.selector);
        dnsRegistrar.proveAndClaim(_wire(), new RRSetWithSignature[](1));
        assertEq(ENS.owner(D), H2, "H2 keeps the name");
    }
}
