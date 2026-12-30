// SPDX-License-Identifier: CC0-1.0
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {AgentOrderAmendments} from "../src/AgentOrderAmendments.sol";
import {
    Status,
    AgentIntent,
    CoordinationPayload,
    AcceptanceAttestation,
    IAgentCoordination
} from "../src/interfaces/IERC8001.sol";
import {Terms, IOrderAmendments} from "../src/interfaces/IOrderAmendments.sol";
import {SigHarness, TestToken} from "./mocks/Mocks.sol";

/// Replays the chained vector (`order-amendment-v1-chained.json`, a byte-identical copy of the spec asset): a
/// published amendment and one built on it, every signature in 65-byte and ERC-2098 64-byte form.
contract ChainedVectorTest is Test {
    string internal json;
    AgentOrderAmendments internal coord;
    TestToken internal token;
    SigHarness internal sigs;

    address internal constant VERIFYING = 0x1000000000000000000000000000000000000001;

    function setUp() public {
        json = vm.readFile("test/vectors/order-amendment-v1-chained.json");
        deployCodeTo("AgentOrderAmendments.sol:AgentOrderAmendments", VERIFYING);
        coord = AgentOrderAmendments(VERIFYING);
        token = new TestToken();
        sigs = new SigHarness();
    }

    // ------------------------------------------------------------------ json helpers

    function _step(uint256 n, string memory key) internal pure returns (string memory) {
        return string.concat(".steps[", vm.toString(n), "]", key);
    }

    function _u(string memory key) internal view returns (uint256) {
        return vm.parseUint(vm.parseJsonString(json, key));
    }

    function _b32(string memory key) internal view returns (bytes32) {
        return vm.parseJsonBytes32(json, key);
    }

    function _addr(string memory key) internal view returns (address) {
        return vm.parseJsonAddress(json, key);
    }

    function _bytes(string memory key) internal view returns (bytes memory) {
        return vm.parseJsonBytes(json, key);
    }

    function _terms(string memory prefix) internal view returns (Terms memory t) {
        t.scopeHash = _b32(string.concat(prefix, ".scopeHash"));
        t.acceptanceHash = _b32(string.concat(prefix, ".acceptanceHash"));
        t.totalPrice = _u(string.concat(prefix, ".totalPrice"));
        t.deadline = uint64(_u(string.concat(prefix, ".deadline")));
    }

    function _payload(uint256 n) internal view returns (CoordinationPayload memory p) {
        p.version = _b32(_step(n, ".payload.version"));
        p.coordinationType = _b32(_step(n, ".payload.coordinationType"));
        p.coordinationData = _bytes(_step(n, ".payload.coordinationData"));
        p.conditionsHash = _b32(_step(n, ".payload.conditionsHash"));
        p.timestamp = _u(_step(n, ".payload.timestamp"));
        p.metadata = _bytes(_step(n, ".payload.metadata"));
    }

    function _intent(uint256 n) internal view returns (AgentIntent memory i) {
        i.payloadHash = _b32(_step(n, ".intent.payloadHash"));
        i.expiry = uint64(_u(_step(n, ".intent.expiry")));
        i.nonce = uint64(_u(_step(n, ".intent.nonce")));
        i.agentId = _addr(_step(n, ".intent.agentId"));
        i.coordinationType = _b32(_step(n, ".intent.coordinationType"));
        i.coordinationValue = _u(_step(n, ".intent.coordinationValue"));
        i.participants = vm.parseJsonAddressArray(json, _step(n, ".intent.participants"));
    }

    function _intentSig(uint256 n, bool compact) internal view returns (bytes memory) {
        return _bytes(_step(n, compact ? ".intentSignature.compact" : ".intentSignature.signature"));
    }

    function _acceptance(uint256 n, uint256 k, bool compact) internal view returns (AcceptanceAttestation memory a) {
        string memory base = _step(n, string.concat(".acceptances[", vm.toString(k), "]"));
        a.intentHash = _b32(string.concat(base, ".message.intentHash"));
        a.participant = _addr(string.concat(base, ".message.participant"));
        a.nonce = uint64(_u(string.concat(base, ".message.nonce")));
        a.expiry = uint64(_u(string.concat(base, ".message.expiry")));
        a.conditionsHash = _b32(string.concat(base, ".message.conditionsHash"));
        a.signature = _bytes(string.concat(base, compact ? ".compact" : ".signature"));
    }

    function _intentHash(uint256 n) internal view returns (bytes32) {
        return _b32(_step(n, ".expected.intentStructHash"));
    }

    function _other(AcceptanceAttestation memory a) internal view returns (address) {
        return a.participant == _addr(".buyer") ? _addr(".provider") : _addr(".buyer");
    }

    // ------------------------------------------------------------------ flow helpers

    function _createOrder() internal {
        address buyer = _addr(".buyer");
        token.mint(buyer, 220);
        vm.startPrank(buyer);
        token.approve(address(coord), type(uint256).max);
        coord.createOrder(_b32(_step(0, ".data.orderId")), _addr(".provider"), address(token), _terms(".originalTerms"));
        vm.stopPrank();
        vm.prank(_addr(".provider"));
        coord.agreeOrder(_b32(_step(0, ".data.orderId")), _b32(_step(0, ".data.baseTermsHash")));
    }

    function _proposeAndAccept(uint256 n, bool compact) internal returns (bytes32 ih) {
        ih = coord.proposeCoordination(_intent(n), _intentSig(n, compact), _payload(n));
        assertEq(ih, _intentHash(n), "intent hash");
        for (uint256 k = 0; k < 2; ++k) {
            AcceptanceAttestation memory a = _acceptance(n, k, compact);
            vm.prank(_other(a));
            coord.acceptCoordination(ih, a);
        }
        assertEq(uint8(_status(ih)), uint8(Status.Ready));
    }

    function _status(bytes32 ih) internal view returns (Status st) {
        (st,,,,) = coord.getCoordinationStatus(ih);
    }

    function _applied(uint256 n, bool ok, bytes memory result) internal view {
        assertTrue(ok, "application succeeds");
        assertEq(
            result,
            abi.encode(
                _b32(_step(n, ".data.orderId")),
                uint64(_u(_step(n, ".applies.revision"))),
                _b32(_step(n, ".expected.termsHash")),
                _u(_step(n, ".applies.supplement"))
            )
        );
    }

    // ------------------------------------------------------------------ hashes and both signature forms

    function test_chained_hashesAndBothSignatureForms() public view {
        for (uint256 n = 0; n < 2; ++n) {
            AgentIntent memory i = _intent(n);
            CoordinationPayload memory p = _payload(n);
            assertEq(coord.hashPayload(p), _b32(_step(n, ".expected.payloadHash")), "payload hash");
            assertEq(coord.getIntentHash(i), _intentHash(n), "intent struct hash");
            bytes32 digest = coord.toTypedDataDigest(_intentHash(n));
            assertEq(digest, _b32(_step(n, ".expected.intentDigest")), "intent digest");
            assertEq(i.agentId, _addr(_step(n, ".initiator")));
            assertEq(sigs.recover(digest, _intentSig(n, false)), i.agentId, "65-byte intent signature");
            assertEq(sigs.recover(digest, _intentSig(n, true)), i.agentId, "ERC-2098 intent signature");
            for (uint256 k = 0; k < 2; ++k) {
                AcceptanceAttestation memory a = _acceptance(n, k, false);
                bytes32 ad = coord.toTypedDataDigest(coord.getAcceptanceHash(a));
                string memory base = _step(n, string.concat(".acceptances[", vm.toString(k), "]"));
                assertEq(ad, _b32(string.concat(base, ".digest")), "acceptance digest");
                assertEq(sigs.recover(ad, a.signature), a.participant, "65-byte acceptance");
                assertEq(sigs.recover(ad, _acceptance(n, k, true).signature), a.participant, "ERC-2098 acceptance");
            }
        }
        // The second step is built on the first step's result.
        assertEq(_u(_step(1, ".data.baseRevision")), _u(_step(0, ".applies.revision")));
        assertEq(_b32(_step(1, ".data.baseTermsHash")), _b32(_step(0, ".expected.termsHash")));
    }

    // ------------------------------------------------------------------ replay rules

    function test_chained_appliesInOrderAndResubmissionsRevert() public {
        vm.warp(_u(_step(0, ".payload.timestamp")));
        _createOrder();
        bytes32 orderId = _b32(_step(0, ".data.orderId"));

        // First intent with the 65-byte form; the same intent again in either form reverts.
        bytes32 ih = coord.proposeCoordination(_intent(0), _intentSig(0, false), _payload(0));
        vm.expectRevert(IAgentCoordination.ERC8001_NonceTooLow.selector);
        coord.proposeCoordination(_intent(0), _intentSig(0, true), _payload(0));
        vm.expectRevert(IAgentCoordination.ERC8001_NonceTooLow.selector);
        coord.proposeCoordination(_intent(0), _intentSig(0, false), _payload(0));

        // Acceptance in the ERC-2098 form; the same participant again in either form reverts.
        AcceptanceAttestation memory a0 = _acceptance(0, 0, true);
        vm.prank(_other(a0));
        assertFalse(coord.acceptCoordination(ih, a0));
        for (uint256 f = 0; f < 2; ++f) {
            AcceptanceAttestation memory again = _acceptance(0, 0, f == 1);
            vm.prank(_other(again));
            vm.expectRevert(IAgentCoordination.ERC8001_DuplicateAcceptance.selector);
            coord.acceptCoordination(ih, again);
        }
        AcceptanceAttestation memory a1 = _acceptance(0, 1, false);
        vm.prank(_other(a1));
        assertTrue(coord.acceptCoordination(ih, a1));

        (bool ok, bytes memory result) = coord.executeCoordination(ih, _payload(0), "");
        _applied(0, ok, result);

        // The first intent is terminal.
        vm.expectRevert(IAgentCoordination.ERC8001_NotReady.selector);
        coord.executeCoordination(ih, _payload(0), "");

        // Second step, initiated by the provider, with the ERC-2098 forms.
        vm.warp(_u(_step(1, ".payload.timestamp")));
        bytes32 ih2 = _proposeAndAccept(1, true);
        (ok, result) = coord.executeCoordination(ih2, _payload(1), "");
        _applied(1, ok, result);

        (,,, uint64 revision, bytes32 termsHash, uint256 nonce, Terms memory terms,) = coord.getAmendmentState(orderId);
        assertEq(revision, 2);
        assertEq(nonce, 2);
        assertEq(termsHash, _b32(_step(1, ".expected.termsHash")));
        assertEq(terms.totalPrice, 220);
        assertEq(token.balanceOf(address(coord)), 220, "80 then 40 collected");
    }

    function test_chained_secondStepIsStaleBeforeTheFirst() public {
        vm.warp(_u(_step(1, ".payload.timestamp")));
        _createOrder();
        bytes32 ih2 = _proposeAndAccept(1, false);

        (bool ok, bytes memory result) = coord.executeCoordination(ih2, _payload(1), "");
        assertFalse(ok, "base revision and terms hash are not current");
        assertEq(bytes4(result), AgentOrderAmendments.StaleBaseState.selector);
        (,,, uint64 revision,,,,) = coord.getAmendmentState(_b32(_step(0, ".data.orderId")));
        assertEq(revision, 0);
        assertEq(token.balanceOf(address(coord)), 100);
    }
}
