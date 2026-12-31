// SPDX-License-Identifier: CC0-1.0
pragma solidity 0.8.30;

import "./Base.sol";

/// Disposable EIP-7702 delegate. An EOA delegating here answers ERC-1271 for 65-byte signatures by its own key,
/// unless slot 0 (`reject`, in the delegating account's storage) is set. Never use for value.
contract Test7702Delegate {
    bool public reject;

    function isValidSignature(bytes32 digest, bytes calldata signature) external view returns (bytes4) {
        if (reject || signature.length != 65) return 0xffffffff;
        address recovered = ecrecover(digest, uint8(signature[64]), bytes32(signature[0:32]), bytes32(signature[32:64]));
        return recovered != address(0) && recovered == address(this) ? bytes4(0x1626ba7e) : bytes4(0xffffffff);
    }
}

/// An EIP-7702 delegated buyer has code, so the profile validates its signatures through ERC-1271 only. While its
/// delegate accepts, it can propose and accept; once the delegate rejects, its key's valid ECDSA signature is not
/// used as a fallback. Needs `evm_version = "prague"`.
contract Delegate7702Test is Base {
    function setUp() public override {
        super.setUp();
        vm.etch(buyer, abi.encodePacked(hex"ef0100", address(new Test7702Delegate())));
        assertEq(buyer.code.length, 23, "delegation indicator");
    }

    function _reject() internal {
        vm.store(buyer, bytes32(0), bytes32(uint256(1)));
        assertTrue(Test7702Delegate(buyer).reject());
    }

    function test_7702_delegatedBuyerProposesAcceptsAndApplies() public {
        (bytes32 ih, CoordinationPayload memory p) = _ready(ORDER, _terms(SCOPE_B, 180, DEADLINE + 1_000));
        (bool ok,) = _execute(ih, p);
        assertTrue(ok);
        assertEq(_state(ORDER).revision, 1);
    }

    function test_7702_rejectingDelegateBlocksTheBuyersProposal() public {
        _reject();
        CoordinationPayload memory p = _payload(_dataFor(ORDER, _terms(SCOPE_B, 180, DEADLINE + 1_000)));
        AgentIntent memory i = _intent(p, buyer);
        bytes32 digest = _digest(_intentHash(i));
        bytes memory sig = _sig(buyerKey, digest);
        assertEq(ecrecover(digest, uint8(sig[64]), bytes32(_slice(sig, 0)), bytes32(_slice(sig, 32))), buyer);

        vm.expectRevert(IAgentCoordination.ERC8001_BadSignature.selector);
        coord.proposeCoordination(i, sig, p);
    }

    function test_7702_rejectingDelegateBlocksTheBuyersAcceptance() public {
        CoordinationPayload memory p = _payload(_dataFor(ORDER, _terms(SCOPE_B, 180, DEADLINE + 1_000)));
        bytes32 ih = _propose(providerKey, p);
        _reject();

        AcceptanceAttestation memory a = _attestation(ih, buyerKey);
        vm.prank(provider);
        vm.expectRevert(IAgentCoordination.ERC8001_BadSignature.selector);
        coord.acceptCoordination(ih, a);
        assertEq(uint8(_status(ih)), uint8(Status.Proposed));
    }

    function _slice(bytes memory b, uint256 offset) internal pure returns (bytes32 word) {
        assembly ("memory-safe") {
            word := mload(add(add(b, 0x20), offset))
        }
    }
}
