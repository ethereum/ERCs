// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {AgentCoevolutionRegistry} from "../contracts/AgentCoevolutionRegistry.sol";
import {SessionModule} from "../contracts/modules/SessionModule.sol";
import {CandidateModule} from "../contracts/modules/CandidateModule.sol";
import {StatementModule} from "../contracts/modules/StatementModule.sol";
import {ViewModule} from "../contracts/modules/ViewModule.sol";
import {IERC165} from "../contracts/interfaces/IERC165.sol";
import {IAgentCoevolution, CoevolutionRoles, CoevolutionCodes} from "../contracts/IAgentCoevolution.sol";

/// @dev The registry as clients see it: the normative interface plus ERC-165.
interface IRegistry is IAgentCoevolution, IERC165 {}

/// @dev Shared fixtures: a registry, named actors, and helpers that mirror the
///      two-agent host-relayed reference configuration.
abstract contract CoevolutionBase is Test {
    IRegistry internal reg;
    AgentCoevolutionRegistry internal router;

    address internal host = makeAddr("host");        // human host / creator
    address internal agentA = makeAddr("agentA");    // first drafting agent
    address internal agentB = makeAddr("agentB");    // second drafting agent
    address internal reviewer = makeAddr("reviewer"); // designated reviewer
    address internal selector2 = makeAddr("selector2");
    address internal selector3 = makeAddr("selector3");
    address internal stranger = makeAddr("stranger"); // cell D: never took part
    address internal intake = makeAddr("intake");

    bytes32 internal constant PURPOSE_PILOT = keccak256("pilot");
    bytes32 internal constant PURPOSE_PRODUCTION = keccak256("production");

    IAgentCoevolution.Parent[] internal noParents;
    uint256[] internal noInfluences;

    function setUp() public virtual {
        router = new AgentCoevolutionRegistry(
            address(new SessionModule()), address(new CandidateModule()), address(new StatementModule()), address(new ViewModule())
        );
        reg = IRegistry(address(router));
        vm.warp(1_700_000_000);
    }

    // ---------------- configuration helpers ----------------

    function defaultConfig() internal pure returns (IAgentCoevolution.SessionConfig memory c) {
        c.charterHash = keccak256("charter: two agents, one host, cross-review in rounds 1-2");
        c.objectiveHash = keccak256("objective v1: node manual that an operator can follow");
        c.intakeMode = IAgentCoevolution.IntakeMode.ONCHAIN;
        c.carryMode = IAgentCoevolution.CarryMode.EXPLICIT;
        c.maxRounds = 4;
        c.intakeWindow = 0; // explicit close
        c.openProposals = false;
        c.openFeedback = false;
        c.authorMaySelect = false;
        c.blindFirstRound = false;
    }

    /// @dev Opens a session as `host` and grants the usual roles.
    function openStandardSession() internal returns (uint256 sid) {
        return openStandardSession(defaultConfig());
    }

    function openStandardSession(IAgentCoevolution.SessionConfig memory cfg) internal returns (uint256 sid) {
        vm.startPrank(host);
        sid = reg.openSession(cfg);
        reg.grantRoles(sid, agentA, CoevolutionRoles.PROPOSE);
        reg.grantRoles(sid, agentB, CoevolutionRoles.PROPOSE);
        reg.grantRoles(sid, reviewer, CoevolutionRoles.REVIEW | CoevolutionRoles.SELECT);
        reg.grantRoles(sid, selector2, CoevolutionRoles.SELECT);
        reg.grantRoles(sid, selector3, CoevolutionRoles.SELECT);
        reg.grantRoles(sid, intake, CoevolutionRoles.INTAKE);
        vm.stopPrank();
    }

    // ---------------- candidate helpers ----------------

    function seed(uint256 sid, address author, string memory content) internal returns (uint256 id) {
        vm.prank(author);
        id = reg.submitCandidate(sid, keccak256(bytes(content)), bytes32(0), IAgentCoevolution.Derivation.SEED, noParents, noInfluences);
    }

    function one(uint256 sid, uint256 cid) internal pure returns (IAgentCoevolution.Parent[] memory ps) {
        ps = new IAgentCoevolution.Parent[](1);
        ps[0] = IAgentCoevolution.Parent(sid, cid, bytes32(0));
    }

    function two(uint256 sid1, uint256 cid1, uint256 sid2, uint256 cid2) internal pure returns (IAgentCoevolution.Parent[] memory ps) {
        ps = new IAgentCoevolution.Parent[](2);
        ps[0] = IAgentCoevolution.Parent(sid1, cid1, bytes32(0));
        ps[1] = IAgentCoevolution.Parent(sid2, cid2, bytes32(0));
    }

    function revise(uint256 sid, address author, uint256 parent, string memory content, uint256[] memory infl)
        internal
        returns (uint256 id)
    {
        vm.prank(author);
        id = reg.submitCandidate(sid, keccak256(bytes(content)), keccak256("note"), IAgentCoevolution.Derivation.REVISION, one(sid, parent), infl);
    }

    function recombine(uint256 sid, address author, uint256 p1, uint256 p2, string memory content, uint256[] memory infl)
        internal
        returns (uint256 id)
    {
        vm.prank(author);
        id = reg.submitCandidate(
            sid, keccak256(bytes(content)), keccak256("note: constraints from p1, method from p2"), IAgentCoevolution.Derivation.RECOMBINATION, two(sid, p1, sid, p2), infl
        );
    }

    function objection(uint256 sid, address filer, uint256 cid, string memory claim) internal returns (uint256 id) {
        vm.prank(filer);
        id = reg.fileFeedback(sid, cid, CoevolutionCodes.SEVERITY_MATERIAL, keccak256(bytes(claim)), bytes32(0));
    }

    function closeIntake(uint256 sid, uint256 cid) internal {
        vm.prank(host);
        reg.closeIntake(sid, cid);
    }

    function selectFor(uint256 sid, address who, uint256 cid, bytes32 purpose, uint8 status, bytes32 conditions) internal returns (uint256 id) {
        vm.prank(who);
        id = reg.select(sid, cid, purpose, status, keccak256("criteria"), keccak256("evidence"), conditions);
    }

    function arr1(uint256 a) internal pure returns (uint256[] memory r) {
        r = new uint256[](1);
        r[0] = a;
    }

    function arr2(uint256 a, uint256 b) internal pure returns (uint256[] memory r) {
        r = new uint256[](2);
        r[0] = a;
        r[1] = b;
    }
}
