// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

import {Test} from "forge-std/Test.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {StandaloneExecutor} from "../contracts/StandaloneExecutor.sol";
import {AgentMandate} from "../contracts/AgentMandate.sol";
import {ComplianceProvider} from "../contracts/ComplianceProvider.sol";
import {IAgentMandate} from "../contracts/interfaces/IAgentMandate.sol";

contract StandaloneExecutorTest is Test {
    AgentMandate agentMandate;
    ERC20Mock token;
    StandaloneExecutor executor;
    address principal = makeAddr("principal");
    address agent = makeAddr("agent");
    address recipient = makeAddr("recipient");
    address enforcer = makeAddr("enforcer");
    address spender = makeAddr("spender");

    function setUp() public {
        agentMandate = new AgentMandate(address(this));
        agentMandate.grantRole(agentMandate.ENFORCER_ROLE(), enforcer);
        ComplianceProvider complianceProvider = new ComplianceProvider(address(this));
        complianceProvider.grantPrincipal(principal, keccak256("kyc"), 0);

        executor = new StandaloneExecutor(agentMandate, principal);
        agentMandate.grantRole(agentMandate.RECORDER_ROLE(), address(executor));
        token = new ERC20Mock();
        token.mint(address(executor), 1000);

        IAgentMandate.Action[] memory actions = new IAgentMandate.Action[](2);
        actions[0].action = bytes32(token.transfer.selector);
        actions[0].constraints = new IAgentMandate.Constraint[](1);
        actions[0].constraints[0] =
            IAgentMandate.Constraint(0, IAgentMandate.Check.EQUALS, bytes32(uint256(uint160(recipient))));
        actions[1].action = bytes32(token.approve.selector);
        actions[1].constraints = new IAgentMandate.Constraint[](2);
        actions[1].constraints[0] =
            IAgentMandate.Constraint(0, IAgentMandate.Check.EQUALS, bytes32(uint256(uint160(spender))));
        actions[1].constraints[1] = IAgentMandate.Constraint(1, IAgentMandate.Check.AT_MOST, bytes32(uint256(300)));
        IAgentMandate.Limit[] memory limits = new IAgentMandate.Limit[](1);
        limits[0] = IAgentMandate.Limit(
            address(token), IAgentMandate.Direction.OUTFLOW, 0, 100, type(uint256).max, 0, 0, 500, 0
        );
        IAgentMandate.GrantMandateParams memory params = IAgentMandate.GrantMandateParams({
            agent: agent,
            validFrom: 0,
            validUntil: uint48(block.timestamp + 1 days),
            principal: principal,
            complianceProvider: address(complianceProvider),
            identityRef: keccak256("kyc"),
            target: address(token),
            actions: actions,
            limits: limits,
            metadata: bytes32(0),
            deadline: 0
        });
        vm.prank(principal);
        agentMandate.grantMandate(params, "");
    }

    function test_AgentTransfersInsideMandate() public {
        vm.prank(agent);
        executor.execute(address(token), abi.encodeCall(token.transfer, (recipient, 100)));
        assertEq(token.balanceOf(recipient), 100);
        assertEq(token.balanceOf(address(executor)), 900);
        assertEq(agentMandate.getLimits(agent, principal, address(token))[0].cumulativeUsed, 100);
    }

    function test_RevertsOutsideMandate() public {
        vm.prank(agent);
        vm.expectRevert(
            abi.encodeWithSelector(
                StandaloneExecutor.CannotExecute.selector,
                agent,
                address(token),
                token.transfer.selector,
                IAgentMandate.MandateReason.CONSTRAINT_FAILED
            )
        );
        executor.execute(address(token), abi.encodeCall(token.transfer, (agent, 100)));
    }

    function test_RevertsOverCumulativeCap() public {
        vm.startPrank(agent);
        for (uint256 index = 0; index < 5; index++) {
            executor.execute(address(token), abi.encodeCall(token.transfer, (recipient, 100)));
        }
        vm.expectRevert(
            abi.encodeWithSelector(
                IAgentMandate.MandateBlocked.selector, IAgentMandate.MandateReason.OVER_CUMULATIVE_CAP
            )
        );
        executor.execute(address(token), abi.encodeCall(token.transfer, (recipient, 100)));
        vm.stopPrank();
    }

    function test_RevertsApproveOverAmount() public {
        vm.prank(agent);
        vm.expectRevert(
            abi.encodeWithSelector(
                StandaloneExecutor.CannotExecute.selector,
                agent,
                address(token),
                token.approve.selector,
                IAgentMandate.MandateReason.CONSTRAINT_FAILED
            )
        );
        executor.execute(address(token), abi.encodeCall(token.approve, (spender, 301)));
    }

    function test_OnlyPrincipalCalls() public {
        bytes memory withdrawal = abi.encodeCall(token.transfer, (principal, 1000));
        vm.prank(agent);
        vm.expectRevert(StandaloneExecutor.NotPrincipal.selector);
        executor.call(address(token), withdrawal);

        vm.prank(principal);
        executor.call(address(token), withdrawal);
        assertEq(token.balanceOf(principal), 1000);
        assertEq(agentMandate.getLimits(agent, principal, address(token))[0].cumulativeUsed, 0);
    }

    function test_PrincipalWithdrawsWhileFrozen() public {
        vm.prank(enforcer);
        agentMandate.freezePrincipal(principal);

        vm.prank(agent);
        vm.expectRevert(
            abi.encodeWithSelector(
                StandaloneExecutor.CannotExecute.selector,
                agent,
                address(token),
                token.transfer.selector,
                IAgentMandate.MandateReason.PRINCIPAL_FROZEN
            )
        );
        executor.execute(address(token), abi.encodeCall(token.transfer, (recipient, 100)));

        vm.prank(principal);
        executor.call(address(token), abi.encodeCall(token.transfer, (principal, 1000)));
        assertEq(token.balanceOf(principal), 1000);
    }

    function test_PrincipalRevokesAgentApprovalWhileFrozen() public {
        vm.prank(agent);
        executor.execute(address(token), abi.encodeCall(token.approve, (spender, 300)));
        assertEq(token.allowance(address(executor), spender), 300);

        vm.prank(enforcer);
        agentMandate.freezePrincipal(principal);

        vm.prank(principal);
        executor.call(address(token), abi.encodeCall(token.approve, (spender, 0)));
        assertEq(token.allowance(address(executor), spender), 0);

        vm.prank(spender);
        vm.expectRevert();
        token.transferFrom(address(executor), spender, 300);
    }

    function test_PrincipalRevokesAgentApprovalAfterRevoke() public {
        vm.prank(agent);
        executor.execute(address(token), abi.encodeCall(token.approve, (spender, 300)));

        vm.startPrank(principal);
        agentMandate.revokeMandate(agent, principal, address(token), 0, "");
        executor.call(address(token), abi.encodeCall(token.approve, (spender, 0)));
        vm.stopPrank();
        assertEq(token.allowance(address(executor), spender), 0);
    }

    function test_CallRevertsWhenTargetReverts() public {
        bytes memory reason = abi.encodeWithSignature(
            "ERC20InsufficientBalance(address,uint256,uint256)", address(executor), 1000, 1001
        );
        vm.prank(principal);
        vm.expectRevert(abi.encodeWithSelector(StandaloneExecutor.CallFailed.selector, reason));
        executor.call(address(token), abi.encodeCall(token.transfer, (principal, 1001)));
    }
}
