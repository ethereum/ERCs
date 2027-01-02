// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {IEligibility} from "../interfaces/IEligibility.sol";
import {IERC8004Identity} from "./interfaces/IERC8004Identity.sol";

/// @title  ERC8004Eligibility — a member must be a registered agent it holds (reference v0.5)
/// @notice An account declares, for one swarm, the agent it acts for and posts a bond with the
///         declaration. The declaration is accepted only if the account is the agent's owner or its
///         agent wallet at that moment, and it counts, for that swarm only, once it has stood for
///         `maturity` seconds. `isEligible` also re-reads the predicate live, so a transfer of the
///         agent or a change of its wallet makes a later `challenge` suspend the member.
///
///         The bond is what gives the period a meaning. An agent is an ERC-721 token: it can be lent
///         for one transaction, and ownership keeps no history, so a predicate read at declaration
///         and again at admission is met by borrowing the agent twice, and nothing in between shows.
///         While a declaration stands, anyone who finds the predicate failing may void it
///         (`voidDeclaration`): the voider is paid `tip` and the module keeps the rest for good
///         (`forfeited`, paid to no one), so a lapse costs the declarer the bond less the tip even
///         when it voids its own declaration. The bond comes back only through a withdrawal in two
///         steps: after `requestWithdrawal` the declaration no longer counts, but it stands, and can
///         be voided, until `completeWithdrawal`, `maturity` seconds later, returns the bond to an
///         account that holds the agent then. Holding the agent through the maturity and through
///         any withdrawal is the only way to be sure of keeping the bond against anyone who looks;
///         a borrower that is not looked at during those windows gets it back. What the bond does
///         not do is bind a seat after the declaration ends: that remains the work of `challenge`,
///         as for any module whose answer turns false.
///
///         Declarations are kept per swarm: an account holds at most one seat in a swarm, and swarm
///         identifiers are unique across registries (ERC-8447 Section 12), so one bond backs one
///         seat, and an instance shared by many swarms gates each of them with that swarm's own
///         declarations. One standing declaration per account and per agent in each swarm. An
///         account is eligible in a swarm only a maturity after declaring for it — to be admitted,
///         substituted in, or carried into a successor, whose members declare for it before
///         accepting its charter — so a spec binding the module allows for the maturity in its
///         windows. The initiator role is not served, and `isEligible` answers `false` for it: the
///         registry checks that role once, while it forms the swarm, and the check opens no seat, so
///         a declaration made for it would be read once, with no seat for a later challenge.
///
///         A read the module cannot interpret is "unknown": `isEligible` reverts (the registry reads
///         that as unevaluable) and voiding and withdrawal refuse. Only the registry's own report
///         that an agent does not exist (`ERC721NonexistentToken`, as the ERC-8004 reference registry
///         raises it) counts as an answer among failed reads, and a read naming someone else counts
///         only if at least one eighth of the gas it started with is left — the registry's remainder
///         rule, applied here so that a starved lookup can neither take a holder's bond nor suspend
///         it. A registry that never answers again therefore freezes every declaration on it: no
///         bond moves and no member is suspended through this module, which leaves removal to the
///         swarm's `REMOVE` authority; a registry that reports nonexistence differently needs a
///         module that recognizes its report.
///         The module stores no claim about trust: it binds a seat to an identity and nothing more.
///         Compose it with assertion or state modules for trust conditions.
/// @dev    v0.3: a declaration is a flag of its own, not the value of the agent id (ERC-8004
///         registries number agents from 0; Agent #0 exists on the official Sepolia deployment).
///         v0.4 (ERC-8447 revision 2.3): bond, tip, maturity, two-step withdrawal, voiding, one
///         declaration per agent, three-valued reads; the forfeited remainder stays in the module.
///         v0.5 (revision 2.4): declarations keyed by swarm; the initiator role answered `false`.
contract ERC8004Eligibility is IEligibility {
    /// Same divisor as the registry's gas-remainder rule (ERC-8447 Section 6.4).
    uint256 private constant GAS_RESERVE_DIVISOR = 8;
    /// `ERC721NonexistentToken(uint256)` of OpenZeppelin 5, which the ERC-8004 reference registry uses.
    bytes4 private constant NONEXISTENT_TOKEN = 0x7e273289;
    /// The reserved initiator role of ERC-8447, checked at formation and never seated.
    bytes32 private constant ROLE_INITIATOR = keccak256("sai.role.initiator");

    enum Hold { HELD, NOT_HELD, UNKNOWN }

    struct Declaration {
        bool declared;               // tells a declaration of agent 0 from no declaration
        uint64 declaredAt;
        uint64 withdrawalRequestedAt; // 0 while no withdrawal has been requested
        uint256 agentId;
    }

    IERC8004Identity public immutable identity;

    /// @notice Wei held with every declaration.
    uint256 public immutable bond;

    /// @notice Wei paid to whoever voids a lapsed declaration; the module keeps the rest for good.
    uint256 public immutable tip;

    /// @notice Seconds a declaration must stand before it counts, and a withdrawal before it
    ///         completes; at least one, so a declaration never counts in the block it was made in.
    uint64 public immutable maturity;

    mapping(bytes32 => mapping(address => Declaration)) private _declarations;

    /// @notice The account whose standing declaration in the swarm names the agent; zero when none.
    mapping(bytes32 => mapping(uint256 => address)) public declarantOf;

    /// @notice Wei kept from voided declarations (each bond less its tip). No function pays it out.
    uint256 public forfeited;

    event AgentDeclared(bytes32 indexed swarmId, address indexed account, uint256 indexed agentId);
    event WithdrawalRequested(bytes32 indexed swarmId, address indexed account, uint256 indexed agentId);
    event DeclarationWithdrawn(bytes32 indexed swarmId, address indexed account, uint256 indexed agentId, address to);
    event DeclarationVoided(bytes32 indexed swarmId, address indexed account, uint256 agentId, address indexed voider);

    constructor(IERC8004Identity identity_, uint256 bond_, uint256 tip_, uint64 maturity_) {
        require(address(identity_) != address(0), "ERC8004Eligibility: zero registry");
        require(tip_ != 0 && tip_ < bond_, "ERC8004Eligibility: tip must be non-zero and below the bond");
        require(maturity_ != 0, "ERC8004Eligibility: zero maturity");
        identity = identity_;
        bond = bond_;
        tip = tip_;
        maturity = maturity_;
    }

    /// @notice The account's declaration in the swarm: whether one stands, the agent it names (0
    ///         both for agent 0 and for none — read `declared`), when it was made, and when a
    ///         withdrawal was requested (0 when none was).
    function declarationOf(bytes32 swarmId, address account)
        external view returns (bool declared, uint256 agentId, uint64 declaredAt, uint64 withdrawalRequestedAt)
    {
        Declaration storage d = _declarations[swarmId][account];
        return (d.declared, d.agentId, d.declaredAt, d.withdrawalRequestedAt);
    }

    /// @notice Declare, for one swarm, the agent this account acts for, with the bond. Any id the
    ///         registry knows is accepted, agent 0 included; the account must be the agent's owner or
    ///         its agent wallet now, and neither the account nor the agent may have another standing
    ///         declaration in that swarm.
    function declareAgent(bytes32 swarmId, uint256 agentId) external payable {
        require(swarmId != bytes32(0), "ERC8004Eligibility: zero swarm");
        Declaration storage d = _declarations[swarmId][msg.sender];
        require(!d.declared, "ERC8004Eligibility: declaration standing");
        require(declarantOf[swarmId][agentId] == address(0), "ERC8004Eligibility: agent declared by another account");
        require(msg.value == bond, "ERC8004Eligibility: wrong bond");
        Hold h = _hold(msg.sender, agentId);
        require(h != Hold.UNKNOWN, "ERC8004Eligibility: unevaluable");
        require(h == Hold.HELD, "ERC8004Eligibility: not the agent's owner or wallet");
        d.declared = true;
        d.declaredAt = uint64(block.timestamp);
        d.agentId = agentId;
        declarantOf[swarmId][agentId] = msg.sender;
        emit AgentDeclared(swarmId, msg.sender, agentId);
    }

    /// @notice Ask for the bond back. The declaration stops counting at once; it still stands, and
    ///         can be voided, until the withdrawal completes. A request cannot be taken back.
    function requestWithdrawal(bytes32 swarmId) external {
        Declaration storage d = _declarations[swarmId][msg.sender];
        require(d.declared, "ERC8004Eligibility: no declaration");
        require(d.withdrawalRequestedAt == 0, "ERC8004Eligibility: withdrawal requested");
        Hold h = _hold(msg.sender, d.agentId);
        require(h != Hold.UNKNOWN, "ERC8004Eligibility: unevaluable");
        require(h == Hold.HELD, "ERC8004Eligibility: not held");
        d.withdrawalRequestedAt = uint64(block.timestamp);
        emit WithdrawalRequested(swarmId, msg.sender, d.agentId);
    }

    /// @notice Recover the bond, `maturity` seconds after the request, while still holding the
    ///         agent. The bond goes to `to`, so an account that cannot receive value names one that can.
    function completeWithdrawal(bytes32 swarmId, address payable to) external {
        Declaration storage d = _declarations[swarmId][msg.sender];
        uint64 requested = d.withdrawalRequestedAt;
        require(d.declared && requested != 0, "ERC8004Eligibility: no withdrawal requested");
        require(block.timestamp >= uint256(requested) + maturity, "ERC8004Eligibility: withdrawal not yet due");
        uint256 agentId = d.agentId;
        Hold h = _hold(msg.sender, agentId);
        require(h != Hold.UNKNOWN, "ERC8004Eligibility: unevaluable");
        require(h == Hold.HELD, "ERC8004Eligibility: not held");
        _clear(swarmId, msg.sender, agentId);
        emit DeclarationWithdrawn(swarmId, msg.sender, agentId, to);
        _send(to, bond);
    }

    /// @notice Void a standing declaration whose predicate no longer holds — the agent moved, its
    ///         wallet changed, it no longer exists — including while a withdrawal is pending. Anyone
    ///         may call, the account itself included; the caller is paid the tip and the module keeps
    ///         the rest.
    function voidDeclaration(bytes32 swarmId, address account) external {
        Declaration storage d = _declarations[swarmId][account];
        require(d.declared, "ERC8004Eligibility: no declaration");
        uint256 agentId = d.agentId;
        Hold h = _hold(account, agentId);
        require(h != Hold.UNKNOWN, "ERC8004Eligibility: unevaluable");
        require(h == Hold.NOT_HELD, "ERC8004Eligibility: still held");
        _clear(swarmId, account, agentId);
        emit DeclarationVoided(swarmId, account, agentId, msg.sender);
        forfeited += bond - tip;
        _send(payable(msg.sender), tip);
    }

    /// @notice `true` iff the account's declaration in this swarm has matured, no withdrawal has
    ///         been requested and the account is still the agent's owner or its agent wallet; `false`
    ///         for the initiator role. Reverts when the registry's answer cannot be read: unknown is
    ///         not `false`.
    function isEligible(bytes32 swarmId, bytes32 roleId, address account) external view returns (bool) {
        if (roleId == ROLE_INITIATOR) return false;
        Declaration storage d = _declarations[swarmId][account];
        if (!d.declared || d.withdrawalRequestedAt != 0) return false;
        if (block.timestamp < uint256(d.declaredAt) + maturity) return false;
        Hold h = _hold(account, d.agentId);
        require(h != Hold.UNKNOWN, "ERC8004Eligibility: unevaluable");
        return h == Hold.HELD;
    }

    /// Whether the account is the agent's owner or its wallet: HELD, NOT_HELD, or UNKNOWN when the
    /// registry's answer cannot be read. A nonexistent agent is held by nobody, whatever its wallet
    /// entry says; any other failed read is unknown; a read that names someone else is an answer
    /// only if at least one eighth of the gas it started with is left.
    function _hold(address account, uint256 agentId) private view returns (Hold) {
        uint256 g0 = gasleft();
        (bool ok, bytes memory ret) = address(identity).staticcall(abi.encodeWithSelector(IERC8004Identity.ownerOf.selector, agentId));
        if (!ok) {
            if (keccak256(ret) != keccak256(abi.encodeWithSelector(NONEXISTENT_TOKEN, agentId))) return Hold.UNKNOWN;
            return gasleft() < g0 / GAS_RESERVE_DIVISOR ? Hold.UNKNOWN : Hold.NOT_HELD;
        }
        if (ret.length != 32) return Hold.UNKNOWN;
        if (abi.decode(ret, (address)) == account) return Hold.HELD;
        if (gasleft() < g0 / GAS_RESERVE_DIVISOR) return Hold.UNKNOWN;
        uint256 g1 = gasleft();
        (ok, ret) = address(identity).staticcall(abi.encodeWithSelector(IERC8004Identity.getAgentWallet.selector, agentId));
        if (!ok || ret.length != 32) return Hold.UNKNOWN;
        if (abi.decode(ret, (address)) == account) return Hold.HELD;
        return gasleft() < g1 / GAS_RESERVE_DIVISOR ? Hold.UNKNOWN : Hold.NOT_HELD;
    }

    function _clear(bytes32 swarmId, address account, uint256 agentId) private {
        delete _declarations[swarmId][account];
        delete declarantOf[swarmId][agentId];
    }

    function _send(address payable to, uint256 amount) private {
        (bool ok,) = to.call{value: amount}("");
        require(ok, "ERC8004Eligibility: payment failed");
    }
}
