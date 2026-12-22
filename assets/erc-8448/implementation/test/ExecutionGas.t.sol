// SPDX-License-Identifier: CC0-1.0
pragma solidity 0.8.30;

import "./Base.sol";

/// Records the gas left when the token calls it from inside the application.
contract GasProbe {
    uint256 public seen;

    function record() external {
        seen = gasleft();
    }
}

/// ERC-8448 "Execution gas": the application receives exactly getApplicationGas() whatever gas limit the caller
/// chose, and a caller that cannot forward it reverts whole, leaving the intent Ready.
contract ExecutionGasTest is Base {
    GasProbe internal probe;
    bytes32 internal ih;
    CoordinationPayload internal p;

    function setUp() public override {
        super.setUp();
        probe = new GasProbe();
        token.setReenter(address(probe), abi.encodeCall(GasProbe.record, ()));
        (ih, p) = _ready(ORDER, _terms(SCOPE_B, 180, DEADLINE + 1_000));
    }

    function _executeWith(uint256 gasLimit) internal returns (bool ok, bytes memory ret) {
        vm.prank(relayer);
        (ok, ret) = address(coord).call{gas: gasLimit}(abi.encodeCall(coord.executeCoordination, (ih, p, "")));
    }

    /// The smallest gas limit at which executeCoordination does not revert.
    function _threshold() internal returns (uint256 lo) {
        uint256 hi = 3_000_000;
        lo = coord.getApplicationGas();
        while (lo < hi) {
            uint256 mid = (lo + hi) / 2;
            uint256 snap = vm.snapshotState();
            (bool ok,) = _executeWith(mid);
            vm.revertToState(snap);
            if (ok) hi = mid;
            else lo = mid + 1;
        }
    }

    function _appliedWith(uint256 gasLimit) internal returns (uint256 seen) {
        uint256 snap = vm.snapshotState();
        (bool ok, bytes memory ret) = _executeWith(gasLimit);
        assertTrue(ok, "executeCoordination returns");
        (bool success,) = abi.decode(ret, (bool, bytes));
        assertTrue(success, "application succeeds");
        assertEq(_state(ORDER).revision, 1);
        seen = probe.seen();
        assertGt(seen, 0);
        vm.revertToState(snap);
    }

    function test_gas_oneBelowThresholdRevertsAndLeavesReady() public {
        uint256 t = _threshold();
        assertGt(t, coord.getApplicationGas() * 64 / 63, "threshold covers the forwarded gas");

        (bool ok, bytes memory ret) = _executeWith(t - 1);
        assertFalse(ok);
        assertEq(bytes4(ret), IOrderAmendments.InsufficientExecutionGas.selector);
        assertEq(uint8(_status(ih)), uint8(Status.Ready), "intent stays Ready");
        assertEq(_state(ORDER).revision, 0);
        assertEq(probe.seen(), 0, "application never ran");

        // The same intent still executes afterwards.
        _appliedWith(t);
    }

    function test_gas_applicationReceivesTheSameGasAtAnyLimit() public {
        uint256 t = _threshold();
        uint256 atThreshold = _appliedWith(t);
        assertEq(_appliedWith(t + 1), atThreshold);
        assertEq(_appliedWith(t + 1_000_000), atThreshold);
        assertEq(_appliedWith(10_000_000), atThreshold);
    }
}
