// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "forge-std/Test.sol";
import "../contracts/AgentCoordination.sol";
import "../contracts/IAgentCoordination.sol";

contract AgentCoordinationCoreTest is Test {
    AgentCoordination core;

    address alice;
    address bob;
    address charlie;

    uint256 aliceKey = 0xa11ce;
    uint256 bobKey = 0xb0b;
    uint256 charlieKey = 0xc0de;

    function setUp() public {
        core = new AgentCoordination();
        alice = vm.addr(aliceKey);
        bob = vm.addr(bobKey);
        charlie = vm.addr(charlieKey);
        vm.deal(alice, 10 ether);
        vm.deal(bob, 10 ether);
        vm.deal(charlie, 10 ether);
    }

    function _participants(address a, address b) internal pure returns (address[] memory p) {
        p = new address[](2);
        if (a < b) {
            p[0] = a;
            p[1] = b;
        } else {
            p[0] = b;
            p[1] = a;
        }
    }

    function _intent(address[] memory parts, address agent, bytes32 ctype, uint64 nonce)
    internal
    view
    returns (IAgentCoordination.AgentIntent memory it)
    {
        it = IAgentCoordination.AgentIntent({
            payloadHash: bytes32(0),
            expiry: uint64(block.timestamp + 3600),
            nonce: nonce,
            agentId: agent,
            coordinationType: ctype,
            coordinationValue: 1 ether,
            participants: parts
        });
    }

    function _payload(bytes32 ctype) internal view returns (IAgentCoordination.CoordinationPayload memory p) {
        p = IAgentCoordination.CoordinationPayload({
            version: keccak256("v1"),
            coordinationType: ctype,
            coordinationData: abi.encode("data"),
            conditionsHash: keccak256("ok"),
            timestamp: block.timestamp,
            metadata: ""
        });
    }

    function _signIntent(IAgentCoordination.AgentIntent memory intent, uint256 key)
    internal
    view
    returns (bytes memory sig, bytes32 ih)
    {
        ih = core.getIntentHash(intent);
        bytes32 digest = core.getTypedDataDigest(ih);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        sig = abi.encodePacked(r, s, v);
    }

    function _signAcceptance(IAgentCoordination.AcceptanceAttestation memory att, uint256 key)
    internal
    view
    returns (bytes memory sig, bytes32 ah)
    {
        ah = core.getAcceptanceHash(att);
        bytes32 digest = core.getTypedDataDigest(ah);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        sig = abi.encodePacked(r, s, v);
    }

    function testProposeAcceptExecute() public {
        address[] memory parts = _participants(alice, bob);
        bytes32 ctype = keccak256("TEST_V1");

        IAgentCoordination.AgentIntent memory it = _intent(parts, alice, ctype, 1);
        IAgentCoordination.CoordinationPayload memory pl = _payload(ctype);
        it.payloadHash = core.getPayloadHash(pl);

        (bytes memory sig, bytes32 ih) = _signIntent(it, aliceKey);

        vm.prank(alice);
        bytes32 rh = core.proposeCoordination(it, sig, pl);
        assertEq(rh, ih);

        // bob accepts first
        IAgentCoordination.AcceptanceAttestation memory att = IAgentCoordination.AcceptanceAttestation({
            intentHash: ih,
            participant: bob,
            nonce: 1,
            expiry: uint64(block.timestamp + 1200),
            conditionsHash: keccak256("ok"),
            signature: ""
        });
        (bytes memory asig,) = _signAcceptance(att, bobKey);
        att.signature = asig;
        vm.prank(bob);
        bool all = core.acceptCoordination(ih, att);
        assertFalse(all);

        // alice accepts
        IAgentCoordination.AcceptanceAttestation memory att2 = IAgentCoordination.AcceptanceAttestation({
            intentHash: ih,
            participant: alice,
            nonce: 1,
            expiry: uint64(block.timestamp + 3600),
            conditionsHash: keccak256("ok"),
            signature: ""
        });
        (bytes memory asig2,) = _signAcceptance(att2, aliceKey);
        att2.signature = asig2;
        vm.prank(alice);
        bool all2 = core.acceptCoordination(ih, att2);
        assertTrue(all2);

        // execute
        vm.prank(alice);
        (bool success, bytes memory res) = core.executeCoordination(ih, pl, "");
        assertTrue(success);
        assertEq(res, pl.coordinationData);
    }

    function testAcceptanceMustBeFreshAtExecute() public {
        address[] memory parts = _participants(alice, bob);
        bytes32 ctype = keccak256("TEST_V1");

        IAgentCoordination.AgentIntent memory it = _intent(parts, alice, ctype, 2);
        IAgentCoordination.CoordinationPayload memory pl = _payload(ctype);
        it.payloadHash = core.getPayloadHash(pl);

        (bytes memory sig, bytes32 ih) = _signIntent(it, aliceKey);
        vm.prank(alice);
        core.proposeCoordination(it, sig, pl);

        // bob accepts but with short expiry
        IAgentCoordination.AcceptanceAttestation memory att = IAgentCoordination.AcceptanceAttestation({
            intentHash: ih,
            participant: bob,
            nonce: 1,
            expiry: uint64(block.timestamp + 1),
            conditionsHash: keccak256("ok"),
            signature: ""
        });
        (bytes memory asig,) = _signAcceptance(att, bobKey);
        att.signature = asig;
        vm.prank(bob);
        core.acceptCoordination(ih, att);

        // alice accepts with a long expiry so status becomes READY
        IAgentCoordination.AcceptanceAttestation memory att2 = IAgentCoordination.AcceptanceAttestation({
            intentHash: ih,
            participant: alice,
            nonce: 1,
            expiry: uint64(block.timestamp + 3600),
            conditionsHash: keccak256("ok"),
            signature: ""
        });
        (bytes memory asig2,) = _signAcceptance(att2, aliceKey);
        att2.signature = asig2;
        vm.prank(alice);
        bool allNow = core.acceptCoordination(ih, att2);
        assertTrue(allNow);

        // wait until bob's acceptance expires
        vm.warp(block.timestamp + 2);

        vm.prank(alice);
        vm.expectRevert("Acceptance expired");
        core.executeCoordination(ih, pl, "");
    }

    function testRejectUnsortedParticipants() public {
        // Build intentionally unsorted participants
        address[] memory parts = new address[](2);
        if (alice < bob) {
            parts[0] = alice;
            parts[1] = bob;
        } else {
            parts[0] = bob;
            parts[1] = alice;
        } // ascending
        // Flip them to force unsorted
        address tmp = parts[0];
        parts[0] = parts[1];
        parts[1] = tmp;

        bytes32 ctype = keccak256("TEST_V1");
        IAgentCoordination.AgentIntent memory it = _intent(parts, alice, ctype, 1);
        IAgentCoordination.CoordinationPayload memory pl = _payload(ctype);
        it.payloadHash = core.getPayloadHash(pl);

        (bytes memory sig,) = _signIntent(it, aliceKey);
        vm.prank(alice);
        vm.expectRevert("Participants not canonical");
        core.proposeCoordination(it, sig, pl);
    }

    function testReplayByNonceFails() public {
        address[] memory parts = _participants(alice, bob);
        bytes32 ctype = keccak256("TEST_V1");

        IAgentCoordination.AgentIntent memory it = _intent(parts, alice, ctype, 10);
        IAgentCoordination.CoordinationPayload memory pl = _payload(ctype);
        it.payloadHash = core.getPayloadHash(pl);

        (bytes memory sig,) = _signIntent(it, aliceKey);
        vm.prank(alice);
        core.proposeCoordination(it, sig, pl);

        // reuse same nonce
        vm.prank(alice);
        vm.expectRevert("Nonce not strictly increasing");
        core.proposeCoordination(it, sig, pl);
    }

    // ============ Specification conformance ============

    function _proposeSimple(uint64 expiry) internal returns (bytes32 ih, IAgentCoordination.CoordinationPayload memory pl) {
        bytes32 ctype = keccak256("TEST_V1");
        IAgentCoordination.AgentIntent memory it = _intent(_participants(alice, bob), alice, ctype, 1);
        it.expiry = expiry;
        pl = _payload(ctype);
        it.payloadHash = core.getPayloadHash(pl);
        bytes memory sig;
        (sig, ih) = _signIntent(it, aliceKey);
        core.proposeCoordination(it, sig, pl);
    }

    function _acceptAs(bytes32 ih, address who, uint256 key, uint64 expiry) internal {
        IAgentCoordination.AcceptanceAttestation memory att = IAgentCoordination.AcceptanceAttestation({
            intentHash: ih,
            participant: who,
            nonce: 1,
            expiry: expiry,
            conditionsHash: keccak256("ok"),
            signature: ""
        });
        (att.signature,) = _signAcceptance(att, key);
        vm.prank(who);
        core.acceptCoordination(ih, att);
    }

    function _status(bytes32 ih) internal view returns (Status s) {
        (s,,,,) = core.getCoordinationStatus(ih);
    }

    /// The domain is derived from the specification text, not read back from the contract.
    function testDomainMatchesSpecification() public {
        bytes32 specDomain = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("ERC-8001"),
                keccak256("1"),
                block.chainid,
                address(core)
            )
        );
        assertEq(core.getDomainSeparator(), specDomain);

        bytes32 ctype = keccak256("TEST_V1");
        IAgentCoordination.AgentIntent memory it = _intent(_participants(alice, bob), alice, ctype, 1);
        IAgentCoordination.CoordinationPayload memory pl = _payload(ctype);
        it.payloadHash = core.getPayloadHash(pl);
        bytes32 digest = keccak256(abi.encodePacked(hex"1901", specDomain, core.getIntentHash(it)));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(aliceKey, digest);
        core.proposeCoordination(it, abi.encodePacked(r, s, v), pl);
    }

    function testStatusReportsExpired() public {
        uint64 expiry = uint64(block.timestamp + 3600);
        (bytes32 ih,) = _proposeSimple(expiry);
        assertEq(uint8(_status(ih)), uint8(Status.Proposed));
        vm.warp(expiry);
        assertEq(uint8(_status(ih)), uint8(Status.Expired));
    }

    function testReadyReportsExpiredAtIntentExpiry() public {
        uint64 expiry = uint64(block.timestamp + 3600);
        (bytes32 ih,) = _proposeSimple(expiry);
        _acceptAs(ih, alice, aliceKey, expiry + 100);
        _acceptAs(ih, bob, bobKey, expiry + 100);
        vm.warp(expiry - 1);
        assertEq(uint8(_status(ih)), uint8(Status.Ready));
        vm.warp(expiry);
        assertEq(uint8(_status(ih)), uint8(Status.Expired));
        (Status details,,,,,,,) = core.getCoordinationDetails(ih);
        assertEq(uint8(details), uint8(Status.Expired));
    }

    /// Every participant accepted, the intent is live, one acceptance lapsed: never executable, and not consumed.
    function testReadyWithLapsedAcceptanceReportsExpired() public {
        (bytes32 ih, IAgentCoordination.CoordinationPayload memory pl) = _proposeSimple(uint64(block.timestamp + 3600));
        uint64 lapse = uint64(block.timestamp + 10);
        _acceptAs(ih, bob, bobKey, lapse);
        _acceptAs(ih, alice, aliceKey, uint64(block.timestamp + 3600));
        vm.warp(lapse - 1);
        assertEq(uint8(_status(ih)), uint8(Status.Ready));
        vm.warp(lapse);
        assertEq(uint8(_status(ih)), uint8(Status.Expired));
        vm.expectRevert("Acceptance expired");
        core.executeCoordination(ih, pl, "");
        assertEq(uint8(_status(ih)), uint8(Status.Expired));
    }

    /// While an acceptance is still missing, a lapsed one does not change the status.
    function testProposedWithLapsedAcceptanceStaysProposed() public {
        (bytes32 ih,) = _proposeSimple(uint64(block.timestamp + 3600));
        uint64 lapse = uint64(block.timestamp + 10);
        _acceptAs(ih, bob, bobKey, lapse);
        vm.warp(lapse);
        assertEq(uint8(_status(ih)), uint8(Status.Proposed));
    }

    function testCancelBeforeExpiryRecordsCancelled() public {
        uint64 expiry = uint64(block.timestamp + 3600);
        (bytes32 ih,) = _proposeSimple(expiry);
        vm.warp(expiry - 1);
        vm.expectEmit(true, true, false, true, address(core));
        emit IAgentCoordination.CoordinationCancelled(ih, alice, "x", uint8(Status.Cancelled));
        vm.prank(alice);
        core.cancelCoordination(ih, "x");
        assertEq(uint8(_status(ih)), uint8(Status.Cancelled));
    }

    function testAcceptAtIntentExpiryReverts() public {
        uint64 expiry = uint64(block.timestamp + 3600);
        (bytes32 ih,) = _proposeSimple(expiry);
        vm.warp(expiry);
        IAgentCoordination.AcceptanceAttestation memory att = IAgentCoordination.AcceptanceAttestation({
            intentHash: ih,
            participant: bob,
            nonce: 1,
            expiry: expiry + 3600,
            conditionsHash: keccak256("ok"),
            signature: ""
        });
        (att.signature,) = _signAcceptance(att, bobKey);
        vm.prank(bob);
        vm.expectRevert("Intent expired");
        core.acceptCoordination(ih, att);
    }

    function testExecuteAtIntentExpiryReverts() public {
        uint64 expiry = uint64(block.timestamp + 3600);
        (bytes32 ih, IAgentCoordination.CoordinationPayload memory pl) = _proposeSimple(expiry);
        _acceptAs(ih, alice, aliceKey, expiry + 3600);
        _acceptAs(ih, bob, bobKey, expiry + 3600);
        vm.warp(expiry);
        vm.expectRevert("Intent expired");
        core.executeCoordination(ih, pl, "");
    }

    function testExecuteAtAcceptanceExpiryReverts() public {
        uint64 expiry = uint64(block.timestamp + 7200);
        (bytes32 ih, IAgentCoordination.CoordinationPayload memory pl) = _proposeSimple(expiry);
        uint64 acceptanceExpiry = uint64(block.timestamp + 3600);
        _acceptAs(ih, alice, aliceKey, acceptanceExpiry);
        _acceptAs(ih, bob, bobKey, expiry);
        vm.warp(acceptanceExpiry);
        vm.expectRevert("Acceptance expired");
        core.executeCoordination(ih, pl, "");
    }

    function testCancelAfterExpirySetsCancelled() public {
        uint64 expiry = uint64(block.timestamp + 3600);
        (bytes32 ih,) = _proposeSimple(expiry);
        vm.prank(charlie);
        vm.expectRevert("Not authorised");
        core.cancelCoordination(ih, "too early");
        vm.warp(expiry);
        vm.expectEmit(true, true, false, true, address(core));
        emit IAgentCoordination.CoordinationCancelled(ih, charlie, "cleanup", uint8(Status.Cancelled));
        vm.prank(charlie);
        core.cancelCoordination(ih, "cleanup");
        assertEq(uint8(_status(ih)), uint8(Status.Cancelled));
    }

    /// A signer with code, an EIP-7702 delegated EOA included, is validated by ERC-1271 only.
    function testDelegatedEoaUsesErc1271Only() public {
        vm.signAndAttachDelegation(address(new NoopDelegate()), aliceKey);
        assertEq(alice.code.length, 23);
        bytes32 ctype = keccak256("TEST_V1");
        IAgentCoordination.AgentIntent memory it = _intent(_participants(alice, bob), alice, ctype, 1);
        IAgentCoordination.CoordinationPayload memory pl = _payload(ctype);
        it.payloadHash = core.getPayloadHash(pl);
        (bytes memory sig,) = _signIntent(it, aliceKey);
        vm.expectRevert(bytes("Bad intent signature"));
        core.proposeCoordination(it, sig, pl);
    }

    function _attest(bytes32 ih, address who, uint256 key)
    internal
    view
    returns (IAgentCoordination.AcceptanceAttestation memory att)
    {
        att = IAgentCoordination.AcceptanceAttestation({
            intentHash: ih,
            participant: who,
            nonce: 1,
            expiry: uint64(block.timestamp + 1200),
            conditionsHash: keccak256("ok"),
            signature: ""
        });
        (att.signature,) = _signAcceptance(att, key);
    }

    /// acceptCoordination MUST revert if the caller is not listed as a participant, even with a valid attestation.
    function testAcceptByNonParticipantCallerReverts() public {
        (bytes32 ih,) = _proposeSimple(uint64(block.timestamp + 3600));
        IAgentCoordination.AcceptanceAttestation memory att = _attest(ih, bob, bobKey);
        vm.prank(charlie);
        vm.expectRevert("Caller not participant");
        core.acceptCoordination(ih, att);
        assertFalse(core.hasAccepted(ih, bob));

        // The refused call consumed nothing: the same attestation still works from a participant
        vm.prank(bob);
        core.acceptCoordination(ih, att);
        assertTrue(core.hasAccepted(ih, bob));
    }

    /// One participant may collect the attestations and submit them all.
    function testParticipantSubmitsAnothersAcceptance() public {
        (bytes32 ih,) = _proposeSimple(uint64(block.timestamp + 3600));
        IAgentCoordination.AcceptanceAttestation memory bobs = _attest(ih, bob, bobKey);
        IAgentCoordination.AcceptanceAttestation memory alices = _attest(ih, alice, aliceKey);

        vm.prank(alice);
        assertFalse(core.acceptCoordination(ih, bobs));
        assertTrue(core.hasAccepted(ih, bob));
        assertFalse(core.hasAccepted(ih, alice)); // the signer accepted, not the caller

        vm.prank(alice);
        assertTrue(core.acceptCoordination(ih, alices));
        assertEq(uint8(_status(ih)), uint8(Status.Ready));
    }

    /// A participant cannot submit an attestation for somebody who is not one.
    function testParticipantCannotAcceptForOutsider() public {
        (bytes32 ih,) = _proposeSimple(uint64(block.timestamp + 3600));
        IAgentCoordination.AcceptanceAttestation memory att = _attest(ih, charlie, charlieKey);
        vm.prank(alice);
        vm.expectRevert("Not participant");
        core.acceptCoordination(ih, att);
    }
}

/// An EIP-7702 delegate that does not implement ERC-1271.
contract NoopDelegate {}
