// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test, Vm} from "forge-std/Test.sol";
import {ERC8527} from "../../contracts/ERC8527.sol";
import {ERC8527Freezable} from "../../contracts/extensions/ERC8527Freezable.sol";
import {ERC8527Consolidation} from "../../contracts/extensions/ERC8527Consolidation.sol";
import {ERC8527HoldingsStack} from "../../contracts/holdings/ERC8527HoldingsStack.sol";

/// @dev A token whose freezer and unfreezer differ per reason, with one more freezing and one more
///      unfreezing function of its own (draft "Freezing and unfreezing", clause 11) built on _freeze and
///      _unfreeze. Forced operations belong to a separate enforcer. Setup functions are unrestricted.
contract RolesFreezeToken is ERC8527Freezable, ERC8527Consolidation, ERC8527HoldingsStack {
    error NotEnforcer(address caller);

    address public immutable enforcer;
    mapping(bytes32 reason => address) public freezer;
    mapping(bytes32 reason => address) public unfreezer;

    constructor(address enforcer_) ERC8527("Serial", "SRL") ERC8527HoldingsStack(0) {
        enforcer = enforcer_;
    }

    function mint(address to, uint256 value) external returns (uint256) {
        return _mint(to, value);
    }

    function setRoles(bytes32 reason, address freezer_, address unfreezer_, string calldata name_) external {
        freezer[reason] = freezer_;
        unfreezer[reason] = unfreezer_;
        _setReasonInfo(reason, name_, "");
    }

    function freezeSlices(uint256[] calldata starts, uint256[] calldata amounts, bytes32 reason) external {
        for (uint256 i; i < starts.length; ++i) {
            _freeze(starts[i], amounts[i], reason);
        }
    }

    function unfreezeSlices(uint256[] calldata starts, uint256[] calldata amounts, bytes32 reason) external {
        for (uint256 i; i < starts.length; ++i) {
            _unfreeze(starts[i], amounts[i], reason);
        }
    }

    function canFreeze(bytes32 reason, address account) public view override returns (bool) {
        return account != address(0) && account == freezer[reason];
    }

    function canUnfreeze(bytes32 reason, address account) public view override returns (bool) {
        return account != address(0) && account == unfreezer[reason];
    }

    function _authorizeForced(address caller, address, address) internal view override {
        if (caller != enforcer) revert NotEnforcer(caller);
    }

    function defragmentSlices(uint256[] calldata starts, uint256[] calldata amounts)
        public
        override(ERC8527, ERC8527Consolidation)
        returns (uint256)
    {
        return super.defragmentSlices(starts, amounts);
    }

    function consolidatedSpanAt(uint256 serial)
        public
        view
        override(ERC8527, ERC8527Consolidation)
        returns (bool, uint256, uint256)
    {
        return super.consolidatedSpanAt(serial);
    }

    function supportsInterface(bytes4 id) public view override(ERC8527, ERC8527Freezable) returns (bool) {
        return super.supportsInterface(id);
    }

    function _hasRestrictions() internal view override(ERC8527, ERC8527Freezable) returns (bool) {
        return super._hasRestrictions();
    }

    function _segmentAt(uint256 serial)
        internal
        view
        override(ERC8527, ERC8527Freezable)
        returns (uint256, uint256, bytes32)
    {
        return super._segmentAt(serial);
    }

    function _successorPieces(uint256 start, uint256 end)
        internal
        view
        override(ERC8527, ERC8527Consolidation)
        returns (uint256[] memory, uint256[] memory)
    {
        return super._successorPieces(start, end);
    }
}

/// @dev canFreeze and canUnfreeze against every freezing and unfreezing function (draft "Freeze queries",
///      clause 8), and the operator of every freeze and forced event (draft "Freezing and unfreezing",
///      clause 12, including propagation; "Forced transfer and destruction", clause 7).
contract FreezeQueriesTest is Test {
    event SliceFrozen(bytes32 indexed reason, address indexed operator, uint256 start, uint256 amount);
    event SliceUnfrozen(bytes32 indexed reason, address indexed operator, uint256 start, uint256 amount);
    event SliceForciblyTransferred(
        address indexed from, address indexed to, address indexed operator, uint256 start, uint256 amount
    );

    bytes32 internal constant FROZEN_SIG = keccak256("SliceFrozen(bytes32,address,uint256,uint256)");
    bytes32 internal constant UNFROZEN_SIG = keccak256("SliceUnfrozen(bytes32,address,uint256,uint256)");
    bytes32 internal constant R1 = "r1";
    bytes32 internal constant R2 = "r2";
    bytes32 internal constant R3 = "r3 (no roles)";

    address internal F1 = makeAddr("freezer r1");
    address internal U1 = makeAddr("unfreezer r1");
    address internal F2 = makeAddr("freezer r2");
    address internal U2 = makeAddr("unfreezer r2");
    address internal E = makeAddr("enforcer");
    address internal A = makeAddr("A");
    address internal B = makeAddr("B");
    address internal X = makeAddr("anyone");

    RolesFreezeToken internal t;

    function setUp() public {
        t = new RolesFreezeToken(E);
        t.setRoles(R1, F1, U1, "Reason one");
        t.setRoles(R2, F2, U2, "Reason two");
        t.mint(A, 100); // serials 0 to 99
    }

    function _arr(uint256 x, uint256 y) internal pure returns (uint256[] memory r) {
        r = new uint256[](2);
        (r[0], r[1]) = (x, y);
    }

    function _callers() internal view returns (address[7] memory) {
        return [F1, U1, F2, U2, E, A, X];
    }

    function test_queriesFollowReasonAndDirection() public view {
        assertTrue(t.canFreeze(R1, F1));
        assertFalse(t.canFreeze(R1, U1), "the unfreezer of r1 cannot freeze");
        assertFalse(t.canFreeze(R1, F2), "the freezer of r2 cannot freeze for r1");
        assertTrue(t.canUnfreeze(R1, U1));
        assertFalse(t.canUnfreeze(R1, F1), "the freezer of r1 cannot release");
        assertFalse(t.canUnfreeze(R1, U2), "the unfreezer of r2 cannot release r1");
        assertTrue(t.canFreeze(R2, F2));
        assertTrue(t.canUnfreeze(R2, U2));
        address[7] memory cs = _callers();
        for (uint256 i; i < cs.length; ++i) {
            assertFalse(t.canFreeze(R3, cs[i]), "nobody can freeze for a reason without roles");
            assertFalse(t.canUnfreeze(R3, cs[i]), "nobody can release a reason without roles");
        }
    }

    /// @dev For every caller and reason, freezeSlice and the token's own freezeSlices succeed exactly when
    ///      canFreeze returns true, and otherwise revert with ERC8527FreezeNotPermitted.
    function test_everyFreezingFunctionFollowsCanFreeze() public {
        address[7] memory cs = _callers();
        bytes32[3] memory rs = [R1, R2, R3];
        uint256 permitted;
        for (uint256 i; i < cs.length; ++i) {
            for (uint256 j; j < rs.length; ++j) {
                bool ok = t.canFreeze(rs[j], cs[i]);
                bytes memory err =
                    abi.encodeWithSelector(ERC8527Freezable.ERC8527FreezeNotPermitted.selector, rs[j], cs[i]);
                vm.prank(cs[i]);
                if (!ok) vm.expectRevert(err);
                t.freezeSlice(0, 10, rs[j]);
                vm.prank(cs[i]);
                if (!ok) vm.expectRevert(err);
                t.freezeSlices(_arr(20, 40), _arr(5, 5), rs[j]);
                if (ok) ++permitted;
            }
        }
        assertEq(permitted, 2, "F1 for r1 and F2 for r2");
    }

    /// @dev The same for unfreezeSlice, the token's own unfreezeSlices and canUnfreeze.
    function test_everyUnfreezingFunctionFollowsCanUnfreeze() public {
        vm.prank(F1);
        t.freezeSlice(0, 50, R1);
        vm.prank(F2);
        t.freezeSlice(0, 50, R2);
        address[7] memory cs = _callers();
        bytes32[3] memory rs = [R1, R2, R3];
        uint256 permitted;
        for (uint256 i; i < cs.length; ++i) {
            for (uint256 j; j < rs.length; ++j) {
                bool ok = t.canUnfreeze(rs[j], cs[i]);
                bytes memory err =
                    abi.encodeWithSelector(ERC8527Freezable.ERC8527UnfreezeNotPermitted.selector, rs[j], cs[i]);
                vm.prank(cs[i]);
                if (!ok) vm.expectRevert(err);
                t.unfreezeSlice(0, 10, rs[j]);
                vm.prank(cs[i]);
                if (!ok) vm.expectRevert(err);
                t.unfreezeSlices(_arr(20, 40), _arr(5, 5), rs[j]);
                if (ok) ++permitted;
            }
        }
        assertEq(permitted, 2, "U1 for r1 and U2 for r2");
        assertEq(t.frozenBalanceOf(A), 30, "serials 10 to 19, 25 to 39 and 45 to 49 are still frozen");
    }

    /// @dev The caller is checked before the arguments: a refused caller gets the not-permitted error even
    ///      for arguments that are invalid, and a permitted caller can still be rejected on other grounds.
    function test_callerCheckedFirst() public {
        vm.prank(X);
        vm.expectRevert(abi.encodeWithSelector(ERC8527Freezable.ERC8527FreezeNotPermitted.selector, R1, X));
        t.freezeSlice(0, 0, R1);
        vm.prank(F1);
        vm.expectRevert(abi.encodeWithSelector(ERC8527Freezable.ERC8527UnfreezeNotPermitted.selector, R1, F1));
        t.unfreezeSlice(500, 1, R1);
        vm.prank(F1);
        vm.expectRevert(abi.encodeWithSelector(ERC8527.ERC8527InvalidRange.selector, 0, 0));
        t.freezeSlice(0, 0, R1);
        vm.prank(U1);
        vm.expectRevert(abi.encodeWithSelector(ERC8527.ERC8527InvalidRange.selector, 500, 1));
        t.unfreezeSlice(500, 1, R1);
    }

    function test_operatorOfFreezeAndForcedEvents() public {
        vm.expectEmit(address(t));
        emit SliceFrozen(R1, F1, 0, 10);
        vm.prank(F1);
        t.freezeSlice(0, 10, R1);

        vm.expectEmit(address(t));
        emit SliceFrozen(R1, F1, 20, 5);
        vm.expectEmit(address(t));
        emit SliceFrozen(R1, F1, 40, 5);
        vm.prank(F1);
        t.freezeSlices(_arr(20, 40), _arr(5, 5), R1);

        vm.expectEmit(address(t));
        emit SliceForciblyTransferred(A, B, E, 20, 5);
        vm.prank(E);
        t.forcedTransferSlice(A, B, 20, 5);

        vm.expectEmit(address(t));
        emit SliceForciblyTransferred(A, address(0), E, 40, 2);
        vm.prank(E);
        t.destroySlice(A, 40, 2);

        (, bytes32 pile, uint256 index,,) = t.serialPositionOf(A, 42);
        vm.expectEmit(address(t));
        emit SliceForciblyTransferred(A, B, E, 42, 1);
        vm.prank(E);
        t.forcedTransferSliceAt(A, B, 42, 1, pile, index);

        (, pile, index,,) = t.serialPositionOf(A, 43);
        vm.expectEmit(address(t));
        emit SliceForciblyTransferred(A, address(0), E, 43, 1);
        vm.prank(E);
        t.destroySliceAt(A, 43, 1, pile, index);

        vm.expectEmit(address(t));
        emit SliceUnfrozen(R1, U1, 0, 10);
        vm.prank(U1);
        t.unfreezeSlice(0, 10, R1);

        vm.expectEmit(address(t));
        emit SliceUnfrozen(R1, U1, 20, 5);
        vm.expectEmit(address(t));
        emit SliceUnfrozen(R1, U1, 40, 5);
        vm.prank(U1);
        t.unfreezeSlices(_arr(20, 40), _arr(5, 5), R1);
    }

    /// @dev The events for the successors that a freeze or release reaches carry the caller as well.
    function test_propagatedEventsCarryTheCaller() public {
        vm.prank(A);
        assertEq(t.defragmentSlices(_arr(0, 20), _arr(10, 10)), 100); // successors 100 to 119
        vm.recordLogs();
        vm.prank(F1);
        t.freezeSlice(0, 30, R1);
        _assertCoveredBy(vm.getRecordedLogs(), FROZEN_SIG, F1);
        assertEq(t.frozenBalanceOf(A), 30, "serials 10 to 19 and the successors 100 to 119");
        vm.prank(U1);
        t.unfreezeSlice(0, 30, R1);
        _assertCoveredBy(vm.getRecordedLogs(), UNFROZEN_SIG, U1);
        assertEq(t.frozenBalanceOf(A), 0);
    }

    /// @dev The events with signature sig cover exactly the serials 0 to 29 and 100 to 119, and each has
    ///      reason r1 and the given operator.
    function _assertCoveredBy(Vm.Log[] memory logs, bytes32 sig, address operator) internal view {
        bool[] memory hit = new bool[](120);
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(t) || logs[i].topics[0] != sig) continue;
            assertEq(logs[i].topics[1], R1, "reason");
            assertEq(address(uint160(uint256(logs[i].topics[2]))), operator, "operator");
            (uint256 start, uint256 amount) = abi.decode(logs[i].data, (uint256, uint256));
            for (uint256 s = start; s < start + amount; ++s) {
                hit[s] = true;
            }
        }
        for (uint256 s; s < 120; ++s) {
            assertEq(hit[s], s < 30 || s >= 100, "coverage");
        }
    }
}
