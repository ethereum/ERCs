// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {IAgentCreditLine} from "../src/IAgentCreditLine.sol";
import {IAgentCreditRecovery} from "../src/IAgentCreditRecovery.sol";
import {SimpleCreditLine} from "../src/SimpleCreditLine.sol";
import {SimpleCreditLineRecovery} from "../src/SimpleCreditLineRecovery.sol";
import {MockDefaultRegistry, MockRegistry, MockToken} from "./mocks/Mocks.sol";

contract SimpleCreditLineRecoveryTest is Test {
    event Defaulted(uint256 indexed loanId, uint256 indexed agentId, address indexed owner, uint256 principal);
    event LineSet(uint256 indexed agentId, uint256 limit, uint16 feeBps);
    event DefaultSettled(
        uint256 indexed loanId, uint256 indexed agentId, address indexed payer, uint256 amount, uint256 recordId
    );
    event DefaultRecorded(
        uint256 indexed recordId,
        address indexed reporter,
        uint256 indexed agentId,
        address primary,
        address owner,
        address asset,
        uint256 principal,
        bytes32 loanRef
    );
    event DefaultCureRecorded(uint256 indexed recordId, address indexed reporter, uint256 recovered);

    uint256 constant AGENT = 6197;
    uint64 constant GRACE = 3 days;
    uint64 constant MAX_TERM = 30 days;
    uint16 constant FEE_BPS = 100; // 1% per 30 days
    uint256 constant LIQUIDITY = 1_000e6;

    MockRegistry registry;
    MockDefaultRegistry defaults;
    MockToken usd;
    SimpleCreditLineRecovery lender;
    address admin = makeAddr("admin");
    address owner = makeAddr("owner");
    address wallet = makeAddr("wallet");
    address payer = makeAddr("payer");
    address buyer = makeAddr("buyer");

    function setUp() public {
        registry = new MockRegistry();
        defaults = new MockDefaultRegistry(address(registry));
        usd = new MockToken();
        lender =
            new SimpleCreditLineRecovery(address(registry), address(usd), GRACE, MAX_TERM, admin, address(defaults));
        registry.mint(owner, AGENT);
        usd.mint(address(lender), LIQUIDITY);
        vm.prank(admin);
        lender.setLine(AGENT, 50e6, FEE_BPS);
    }

    /// @dev A 10-unit draw for 7 days, past due and defaulted. Returns the loan and the amount that settles it.
    function _defaulted() internal returns (uint256 loanId, uint256 due) {
        vm.prank(owner);
        loanId = lender.borrow(AGENT, 10e6, 7 days, wallet, type(uint256).max);
        due = lender.amountDue(loanId);
        vm.warp(lender.loanInfo(loanId).defaultableAt);
        lender.markDefault(loanId);
    }

    function _fund(address who, uint256 amount) internal {
        usd.mint(who, amount);
        vm.prank(who);
        usd.approve(address(lender), amount);
    }

    // ------------------------------------------------------------- discovery

    function test_supportsInterface_recoveryCoreAndErc165() public {
        bytes4 expected = bytes4(keccak256("defaultRegistry()")) ^ bytes4(keccak256("defaultRecordOf(uint256)"))
            ^ bytes4(keccak256("settlementDue(uint256)")) ^ bytes4(keccak256("settleDefault(uint256,uint256)"));
        assertEq(expected, bytes4(0xc29d0de5)); // the identifier the ERC text gives
        assertEq(type(IAgentCreditRecovery).interfaceId, expected);

        assertTrue(lender.supportsInterface(0xc29d0de5));
        assertTrue(lender.supportsInterface(type(IAgentCreditLine).interfaceId));
        assertTrue(lender.supportsInterface(0x01ffc9a7)); // ERC-165
        assertFalse(lender.supportsInterface(0xffffffff));

        // A lender without the extension does not claim it.
        SimpleCreditLine plain = new SimpleCreditLine(address(registry), address(usd), GRACE, MAX_TERM, admin);
        assertFalse(plain.supportsInterface(0xc29d0de5));
        assertTrue(plain.supportsInterface(type(IAgentCreditLine).interfaceId));
    }

    function test_defaultRegistry_isTheOneNamed_andMustServeTheSameIdentities() public {
        assertEq(lender.defaultRegistry(), address(defaults));
        MockDefaultRegistry other = new MockDefaultRegistry(makeAddr("another identity registry"));
        vm.expectRevert(SimpleCreditLineRecovery.RegistryMismatch.selector);
        new SimpleCreditLineRecovery(address(registry), address(usd), GRACE, MAX_TERM, admin, address(other));
    }

    // ------------------------------------------------------------- the default is recorded by the lending contract

    function test_markDefault_recordsTheDefault_inTheSameCall_withTheLenderAsReporter() public {
        vm.prank(owner);
        uint256 loanId = lender.borrow(AGENT, 10e6, 7 days, wallet, type(uint256).max);
        assertEq(lender.defaultRecordOf(loanId), 0);
        assertEq(lender.settlementDue(loanId), 0); // active: repay, not settle
        uint256 due = lender.amountDue(loanId);
        vm.prank(owner);
        registry.transfer(AGENT, buyer); // sold after drawing
        vm.warp(lender.loanInfo(loanId).defaultableAt);

        bytes32 ref = keccak256(abi.encode(block.chainid, address(lender), loanId)); // ERC-8461's recommended loanRef
        vm.expectEmit(true, true, true, true, address(lender));
        emit Defaulted(loanId, AGENT, owner, 10e6);
        vm.expectEmit(true, true, true, true, address(defaults));
        emit DefaultRecorded(1, address(lender), AGENT, address(lender), owner, address(usd), 10e6, ref);
        lender.markDefault(loanId);

        uint256 recordId = lender.defaultRecordOf(loanId);
        assertEq(recordId, 1);
        assertEq(lender.loanRef(loanId), ref);
        MockDefaultRegistry.DefaultRecord memory r = defaults.getRecord(recordId);
        assertEq(r.reporter, address(lender));
        assertEq(r.owner, owner); // the owner at the draw, not the buyer
        assertEq(r.principal, 10e6);
        assertEq(r.loanRef, ref);
        assertEq(r.curedAt, 0);
        assertEq(lender.settlementDue(loanId), due); // principal and fee recorded at the draw
    }

    function test_markDefault_emitsLineSetWithAZeroLimit_throughTheCoreDefault() public {
        vm.prank(owner);
        uint256 loanId = lender.borrow(AGENT, 10e6, 7 days, wallet, type(uint256).max);
        vm.warp(lender.loanInfo(loanId).defaultableAt);
        vm.expectEmit(true, true, true, true, address(lender));
        emit LineSet(AGENT, 0, FEE_BPS); // from super.markDefault
        vm.expectEmit(true, true, true, true, address(lender));
        emit Defaulted(loanId, AGENT, owner, 10e6);
        lender.markDefault(loanId);

        (uint256 limit,, uint16 feeBps) = lender.lines(AGENT);
        assertEq(limit, 0);
        assertEq(feeBps, FEE_BPS);
        assertEq(lender.defaultRecordOf(loanId), 1); // and recorded, in the same call
    }

    function test_markDefault_revertsWhenTheRegistryRefuses_andTheLoanStaysActive() public {
        vm.prank(owner);
        uint256 loanId = lender.borrow(AGENT, 10e6, 7 days, wallet, type(uint256).max);
        vm.warp(lender.loanInfo(loanId).defaultableAt);
        defaults.refuse(true, false);
        vm.expectRevert(bytes("refused"));
        lender.markDefault(loanId);
        assertEq(uint8(lender.loanInfo(loanId).status), uint8(IAgentCreditLine.LoanStatus.Active));

        uint256 due = lender.amountDue(loanId);
        _fund(payer, due);
        vm.prank(payer);
        lender.repay(loanId, due); // still open to repayment
    }

    // ------------------------------------------------------------- settling a defaulted loan

    function test_settleDefault_byAnyone_curesTheRecordInTheSameCall_andTheLoanStaysDefaulted() public {
        (uint256 loanId, uint256 due) = _defaulted();
        uint256 recordId = lender.defaultRecordOf(loanId);
        uint256 before = usd.balanceOf(address(lender));
        _fund(payer, due);

        vm.expectEmit(true, true, true, true, address(lender));
        emit DefaultSettled(loanId, AGENT, payer, due, recordId);
        vm.expectEmit(true, true, true, true, address(defaults));
        emit DefaultCureRecorded(recordId, address(lender), due);
        vm.prank(payer);
        uint256 paid = lender.settleDefault(loanId, due);

        assertEq(paid, due);
        assertEq(usd.balanceOf(payer), 0);
        assertEq(usd.balanceOf(address(lender)), before + due); // back into the lender's liquidity
        MockDefaultRegistry.DefaultRecord memory r = defaults.getRecord(recordId);
        assertEq(r.curedAt, block.timestamp);
        assertEq(r.recovered, due);

        assertEq(uint8(lender.loanInfo(loanId).status), uint8(IAgentCreditLine.LoanStatus.Defaulted));
        assertEq(lender.amountDue(loanId), 0);
        assertEq(lender.settlementDue(loanId), 0);
        assertEq(lender.availableCredit(AGENT), 0); // the line stays closed
        vm.expectRevert(SimpleCreditLine.NotActive.selector);
        lender.repay(loanId, type(uint256).max); // never Repaid after Defaulted
    }

    function test_settleDefault_twice_reverts() public {
        (uint256 loanId, uint256 due) = _defaulted();
        _fund(payer, 2 * due);
        vm.startPrank(payer);
        lender.settleDefault(loanId, due);
        vm.expectRevert(SimpleCreditLineRecovery.AlreadySettled.selector);
        lender.settleDefault(loanId, due);
        vm.stopPrank();
        assertEq(usd.balanceOf(payer), due); // the second payment took nothing
    }

    function test_settleDefault_dueAboveMaxDue_reverts() public {
        (uint256 loanId, uint256 due) = _defaulted();
        _fund(payer, due);
        vm.prank(payer);
        vm.expectRevert(abi.encodeWithSelector(SimpleCreditLine.DueAboveMax.selector, due));
        lender.settleDefault(loanId, due - 1);
        assertEq(usd.balanceOf(payer), due);
        assertEq(lender.settlementDue(loanId), due);

        vm.prank(payer);
        assertEq(lender.settleDefault(loanId, due), due);
    }

    function test_settleDefault_revertsWhenTheCureReverts_andMovesNothing() public {
        (uint256 loanId, uint256 due) = _defaulted();
        uint256 recordId = lender.defaultRecordOf(loanId);
        uint256 before = usd.balanceOf(address(lender));
        _fund(payer, due);
        defaults.refuse(false, true);

        vm.prank(payer);
        vm.expectRevert(bytes("refused"));
        lender.settleDefault(loanId, due);

        assertEq(usd.balanceOf(payer), due);
        assertEq(usd.balanceOf(address(lender)), before);
        assertEq(defaults.getRecord(recordId).curedAt, 0);
        assertEq(lender.settlementDue(loanId), due); // not marked settled either

        defaults.refuse(false, false);
        vm.prank(payer);
        assertEq(lender.settleDefault(loanId, due), due);
    }

    function test_settleDefault_afterTheRecordWasCuredOtherwise_reverts() public {
        (uint256 loanId, uint256 due) = _defaulted();
        uint256 recordId = lender.defaultRecordOf(loanId);
        vm.prank(address(lender)); // stands for a cure recorded outside the payment, e.g. by the lender's primary
        defaults.recordCure(recordId, 0);
        assertEq(lender.settlementDue(loanId), 0);

        _fund(payer, due);
        vm.prank(payer);
        vm.expectRevert(bytes("already cured"));
        lender.settleDefault(loanId, due);
        assertEq(usd.balanceOf(payer), due);
    }

    function test_settleDefault_ofALoanNotDefaulted_reverts() public {
        vm.prank(owner);
        uint256 loanId = lender.borrow(AGENT, 10e6, 7 days, wallet, type(uint256).max);
        vm.expectRevert(SimpleCreditLineRecovery.NotDefaulted.selector);
        lender.settleDefault(loanId, type(uint256).max); // active
        vm.expectRevert(SimpleCreditLineRecovery.NotDefaulted.selector);
        lender.settleDefault(999, type(uint256).max); // never issued

        uint256 due = lender.amountDue(loanId);
        _fund(payer, due);
        vm.prank(payer);
        lender.repay(loanId, due);
        vm.expectRevert(SimpleCreditLineRecovery.NotDefaulted.selector);
        lender.settleDefault(loanId, type(uint256).max); // repaid
        assertEq(lender.defaultRecordOf(loanId), 0); // a repayment records nothing
    }
}
