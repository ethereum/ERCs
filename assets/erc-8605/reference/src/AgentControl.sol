// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {IAgentControl} from "./IAgentHandover.sol";

/// @dev Reference implementation of IAgentControl. No owner, no admin, no upgrade. One instance per identity registry.
///      `identity` is an ERC-8004 identity registry (an ERC-721 whose token id is the agent id). `binding8217` is the chain's ERC-8217 singleton, or address(0) if bindings are not used.
contract AgentControl is IAgentControl {
    address public immutable identity;
    address public immutable binding8217;

    struct State { address controller; uint64 epoch; }
    mapping(uint256 => State) private _s;
    mapping(uint256 => uint64[]) private _changeTimes;      // _changeTimes[id][e-1] = time epoch e began
    struct Grant { uint64 epoch; uint64 expiresAt; }
    mapping(uint256 => mapping(address => mapping(bytes32 => Grant))) private _grants;
    mapping(uint256 => uint256) private _opChanges;
    mapping(uint256 => bool) private _elsewhere;   // a one-way latch: the record was once seen naming another binding contract, so an erased record never again means "unbound"
    event BoundElsewhere(uint256 indexed agentId);

    constructor(address identity_, address binding8217_) { if (identity_ == address(0)) revert Unsupported(); identity = identity_; binding8217 = binding8217_; }

    // ---------------------------------------------------------------- who controls the agent
    /// @dev Reverts `Unsupported` for a binding that is not an ERC-721 token. Views that third parties call (`controllerOf`, `isOperator`, `epochOf`) never revert for that reason.
    function controlToken(uint256 agentId) external view returns (address nft, uint256 tokenId) {
        bool ok; (ok, nft, tokenId) = _tryResolve(agentId);
        if (!ok) revert Unsupported();
    }

    /// @dev The ERC-8004 metadata record `agent-binding` (ERC-8217: exactly the 20-byte address of the canonical binding contract). 0 = cannot be read cleanly or is malformed; 1 = no record; 2 = the record names this singleton; 3 = the record is a clean 20-byte address of another contract (the agent is bound elsewhere).
    ///      Only the first 96 bytes of the answer are copied, so a long record costs nothing.
    function _record(uint256 agentId) internal view returns (uint8) {
        bytes memory cd = abi.encodeWithSignature("getMetadata(uint256,string)", agentId, "agent-binding");
        bytes memory out = new bytes(96); address idr = identity; bool ok; uint256 n; uint256 off; uint256 len; uint256 v;
        assembly { ok := staticcall(150000, idr, add(cd, 32), mload(cd), add(out, 32), 96) n := returndatasize() off := mload(add(out, 32)) len := mload(add(out, 64)) v := mload(add(out, 96)) }
        if (!ok || n < 64 || off != 0x20) return 0;
        if (len == 0) return 1;
        if (len != 20 || n < 96 || (v >> 96) == 0) return 0;
        return (v >> 96) == uint256(uint160(binding8217)) ? 2 : 3;
    }

    /// @dev Resolves the control token. `bindingOf(uint256)` returns `(uint8 standard, address boundAddress, uint256 tokenId)`, a static struct: exactly 96 bytes with clean words.
    ///      The ERC-8004 record `agent-binding` is read first (`_record`): an unreadable record, or one that names another contract, makes the agent unsupported (it is bound somewhere this version does not read; it must not look unbound).
    ///      - answered, ERC721 (standard 0): the bound token controls the agent (a binding to the agent token itself is a binding like any other);
    ///      - answered with any other standard, a wrong length, or a dirty word: unsupported in this version (nobody controls it);
    ///      - reverted with exactly `UnknownAgent(uint256)` carrying THIS agent id and no record naming the singleton, or the singleton has no code: the agent is not bound, so the ERC-8004 token itself controls it;
    ///      - reverted any other way (including out of gas, or `UnknownAgent` for another id, or `UnknownAgent` while the record names the singleton): unsupported. A caller cannot switch control to the agent token by starving the call.
    ///      A singleton that answers while the record is absent is still read (a non-compliant deployment, trusted as the configured singleton); the record is only used to refuse, never to admit.
    function _tryResolve(uint256 agentId) internal view returns (bool ok, address nft, uint256 tokenId) {
        if (binding8217 != address(0) && binding8217.code.length != 0) {
            (bool s_, bytes memory r) = binding8217.staticcall{gas: 100_000}(abi.encodeWithSignature("bindingOf(uint256)", agentId));
            if (s_) {   // the singleton answered: it decides, whatever the ERC-8004 record says (the record is writable by the agent token's owner, who must not be able to switch a controller off)
                if (r.length != 96) return (false, address(0), 0);
                uint256 std = uint256(bytes32(r)); uint256 bound; uint256 tid;
                assembly { bound := mload(add(r, 64)) tid := mload(add(r, 96)) }
                if (std == 0 && bound != 0 && bound <= type(uint160).max) return (true, address(uint160(bound)), tid);   // a binding to the zero address controls nothing
                return (false, address(0), 0);
            }
            uint256 eid; if (r.length == 36) assembly { eid := mload(add(r, 36)) }
            if (!(r.length == 36 && bytes4(r) == bytes4(keccak256("UnknownAgent(uint256)")) && eid == agentId)) return (false, address(0), 0);
            if (_record(agentId) != 1 || _elsewhere[agentId]) return (false, address(0), 0);   // unbound here: the record may only refuse (it names another contract, or is unreadable or malformed)
        }
        return (true, identity, agentId);
    }

    /// @dev The controller if it can be read cleanly. `ok == false` for unsupported bindings, failed or malformed `ownerOf`, a dirty address word, or a zero owner.
    function _controller(uint256 agentId) internal view returns (bool ok, address c) {
        (bool good, address nft, uint256 tid) = _tryResolve(agentId);
        if (!good) return (false, address(0));
        (bool s_, bytes memory r) = nft.staticcall{gas: 150_000}(abi.encodeWithSelector(0x6352211e, tid));   // ownerOf(uint256); generous cap for ERC-721A style scans
        if (!s_ || r.length != 32) return (false, address(0));
        uint256 w = abi.decode(r, (uint256));
        if (w == 0 || w > type(uint160).max) return (false, address(0));
        return (true, address(uint160(w)));
    }

    function controllerOf(uint256 agentId) public view returns (address c) {
        (, c) = _controller(agentId);
    }

    // ---------------------------------------------------------------- epochs
    function epochOf(uint256 agentId) public view returns (uint64) {
        (bool ok, address c) = _controller(agentId);
        return _epochGiven(agentId, ok, c);
    }

    /// @dev The epoch for a controller read already made. `isOperator` uses this so the controller is read ONCE: two reads under a gas cap could disagree and revive a grant.
    function _epochGiven(uint256 agentId, bool ok, address c) internal view returns (uint64) {
        State memory st = _s[agentId];
        if (!ok) return st.epoch;                                   // unreadable: report what was recorded, never a manufactured change
        return (st.epoch == 0 || c != st.controller) ? st.epoch + 1 : st.epoch;
    }

    function isStale(uint256 agentId) external view returns (bool) {
        State memory st = _s[agentId];
        (bool ok, address c) = _controller(agentId);
        return ok && st.epoch != 0 && c != st.controller;
    }

    function epochAt(uint256 agentId, uint64 t) external view returns (uint64) {
        uint64[] storage ts = _changeTimes[agentId];
        uint256 lo; uint256 hi = ts.length;                  // binary search: the number of recorded changes at or before t
        while (lo < hi) { uint256 mid = (lo + hi) / 2; if (ts[mid] <= t) lo = mid + 1; else hi = mid; }
        return uint64(lo);      // 0 = before the first recorded epoch
    }

    /// @notice Anyone: if the ERC-8004 record `agent-binding` names another binding contract right now, remember it for good. Afterwards an erased record never makes this agent look unbound here, so the owner of the ERC-8004 token cannot regain control by erasing the record after it was seen. Call it for any agent that is bound through a contract other than this chain's ERC-8217 singleton; it costs one read. It cannot be undone and it never blocks an agent that is bound through the singleton.
    function observe(uint256 agentId) external returns (bool) {
        if (!_elsewhere[agentId] && binding8217 != address(0) && _record(agentId) == 3) { _elsewhere[agentId] = true; emit BoundElsewhere(agentId); }
        return _elsewhere[agentId];
    }

    function sync(uint256 agentId) public returns (uint64) {
        State storage st = _s[agentId];
        (bool ok, address c) = _controller(agentId);
        if (!ok) revert Unreadable();
        if (st.epoch == 0 || c != st.controller) {
            address prev = st.controller;
            st.epoch += 1; st.controller = c;
            _changeTimes[agentId].push(uint64(block.timestamp));
            emit ControlChanged(agentId, st.epoch, c, prev);
        }
        return st.epoch;
    }

    // ---------------------------------------------------------------- epoch-bound operators
    function grantOperator(uint256 agentId, address operator, bytes32 scope, uint64 expiresAt) external {
        uint64 e = sync(agentId);
        if (msg.sender != _s[agentId].controller || msg.sender == address(0)) revert NotController();
        if (operator == address(0)) revert BadOperator();
        if (expiresAt <= block.timestamp || expiresAt > block.timestamp + 365 days) revert BadExpiry();
        _grants[agentId][operator][scope] = Grant(e, expiresAt);
        _opChanges[agentId] += 1;
        emit OperatorGranted(agentId, operator, scope, e, expiresAt);
    }

    function revokeOperator(uint256 agentId, address operator, bytes32 scope) external {
        sync(agentId);
        if (msg.sender != _s[agentId].controller || msg.sender == address(0)) revert NotController();
        if (_grants[agentId][operator][scope].expiresAt == 0) return;   // nothing to revoke: no event, no change counted, so a snapshot is not spoiled by a no-op
        delete _grants[agentId][operator][scope];
        _opChanges[agentId] += 1;
        emit OperatorRevoked(agentId, operator, scope);
    }

    function supportsInterface(bytes4 i) external pure returns (bool) { return i == 0x01ffc9a7 || i == type(IAgentControl).interfaceId; }

    function isOperator(uint256 agentId, address operator, bytes32 scope) external view returns (bool) {
        (bool readable, address c) = _controller(agentId);                // one read, used for both the check and the epoch
        if (!readable || operator == address(0)) return false;            // an unsupported binding or an unreadable or burned control token has no operators; the zero address is never one
        uint64 e = _epochGiven(agentId, readable, c);
        Grant memory g = _grants[agentId][operator][scope];
        if (g.epoch == e && block.timestamp < g.expiresAt) return true;
        if (scope == bytes32(0)) return false;
        g = _grants[agentId][operator][bytes32(0)];                       // a valid wildcard grant covers every scope, even if a specific one went stale
        return g.epoch == e && g.epoch != 0 && block.timestamp < g.expiresAt;
    }

    function operatorChanges(uint256 agentId) external view returns (uint256) { return _opChanges[agentId]; }
}
