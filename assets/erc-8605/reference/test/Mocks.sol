// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {ITokyoWork} from "../src/ITokyoWork.sol";

contract MockToken {
    string public name = "Mock"; uint8 public decimals = 6;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    mapping(address => bool) public blocked;       // USDC-style blocklist: transfers to or from it revert
    mapping(address => bool) public bombed;        // transfers to it burn all gas
    uint256 public feeBps;                         // fee on transfer
    function mint(address to, uint256 a) external { balanceOf[to] += a; }
    function setBlocked(address a, bool b) external { blocked[a] = b; }
    function setBombed(address a, bool b) external { bombed[a] = b; }
    function setFee(uint256 b) external { feeBps = b; }
    function shrink(address who, uint256 a) external { balanceOf[who] -= a; }   // negative rebase
    function approve(address s, uint256 a) external returns (bool) { allowance[msg.sender][s] = a; return true; }
    function transfer(address to, uint256 a) external virtual returns (bool) { _move(msg.sender, to, a); return true; }
    function transferFrom(address f, address to, uint256 a) external virtual returns (bool) {
        allowance[f][msg.sender] -= a; _move(f, to, a); return true;
    }
    function _move(address f, address to, uint256 a) internal {
        require(!blocked[f] && !blocked[to], "blocked");
        if (bombed[to]) { while (true) {} }
        uint256 fee = a * feeBps / 10_000;
        balanceOf[f] -= a; balanceOf[to] += a - fee;
    }
}

/// @dev On a transfer to `victim` it calls back into the market with `payload` (swallowing a revert), then completes the transfer.
contract ReenterToken is MockToken {
    address public market; bytes public payload; address public victim; uint256 public hits; bool public lastCallOk;
    /// @dev lets the token itself act as a funded, approved caller, so a re-entrant call would SUCCEED if the market did not stop it
    function selfFund(address m, uint256 a) external { balanceOf[address(this)] += a; allowance[address(this)][m] = type(uint256).max; }
    function arm(address m, address v, bytes calldata p) external { market = m; victim = v; payload = p; }
    function transfer(address to, uint256 a) external override returns (bool) {
        if (to == victim && market != address(0)) { hits++; (lastCallOk,) = market.call(payload); }
        _move(msg.sender, to, a); return true;
    }
    function transferFrom(address f, address to, uint256 a) external override returns (bool) {
        if (to == market && market != address(0) && payload.length > 0 && f == victim) { hits++; (lastCallOk,) = market.call(payload); }
        allowance[f][msg.sender] -= a; _move(f, to, a); return true;
    }
}

contract MockRegistry {
    struct F { uint256 agentId; int128 value; string tag2; bytes32 h; }
    F[] public log; mapping(uint256 => address) public ownerOf; mapping(uint256 => address) public getAgentWallet;
    uint8 public mode;   // 0 ok, 1 revert, 2 burn gas
    uint8 public lastDec;
    function setMode(uint8 m) external { mode = m; }
    function setOwner(uint256 id, address o) external { ownerOf[id] = o; }
    function setWallet(uint256 id, address o) external { getAgentWallet[id] = o; }
    function n() external view returns (uint256) { return log.length; }
    function giveFeedback(uint256 id, int128 v, uint8 d, string calldata, string calldata t2, string calldata, string calldata, bytes32 h) external {
        if (mode == 1) revert("no");
        if (mode == 2) { while (true) {} }
        lastDec = d; log.push(F(id, v, t2, h));
    }
}

contract MockTender {
    enum Phase { None, Commit, Reveal, Awarded, Void }
    struct TenderTerms { bytes32 targetRef; address mechanism; uint256 reserve; uint256 units; uint64 commitDeadline; uint64 revealDeadline; uint256 bond; address bondAsset; address slashRecipient; uint256 maxBidders; bytes4 integrationProfile; bytes32 contentHash; }
    struct Award { address winner; uint256 price; }
    address public req; Phase public ph; bytes32 public ref; bytes32 public content = keccak256("c"); Award[] public aw;
    uint256 public units = 1; uint64 public revealAt;   // v0.7.2: one unit, reveal time already past by default
    function setContent(bytes32 c) external { content = c; }
    function setUnits(uint256 u) external { units = u; }
    function setRevealAt(uint64 t) external { revealAt = t; }
    function set(address r, Phase p, bytes32 t, address w, uint256 price) external { req = r; ph = p; ref = t; delete aw; aw.push(Award(w, price)); }
    function requesterOf(bytes32) external view returns (address) { return req; }
    function phaseOf(bytes32) external view returns (Phase) { return ph; }
    function termsOf(bytes32) external view returns (TenderTerms memory t) { t.targetRef = ref; t.contentHash = content; t.units = units; t.revealDeadline = revealAt; }
    function awardOf(bytes32) external view returns (Award[] memory) { return aw; }
}

/// @dev USDT-style: transfer and transferFrom return nothing.
contract NoReturnToken {
    mapping(address => uint256) public balanceOf; mapping(address => mapping(address => uint256)) public allowance;
    function mint(address to, uint256 a) external { balanceOf[to] += a; }
    function approve(address s, uint256 a) external { allowance[msg.sender][s] = a; }
    function transfer(address to, uint256 a) external { balanceOf[msg.sender] -= a; balanceOf[to] += a; }
    function transferFrom(address f, address to, uint256 a) external { allowance[f][msg.sender] -= a; balanceOf[f] -= a; balanceOf[to] += a; }
}

/// @dev A contract admitter (ERC-1271): says yes to any digest it was told to approve.
contract Mock1271 {
    mapping(bytes32 => bool) public ok;
    function approveDigest(bytes32 d) external { ok[d] = true; }
    function isValidSignature(bytes32 h, bytes calldata) external view returns (bytes4) { return ok[h] ? bytes4(0x1626ba7e) : bytes4(0xffffffff); }
}

/// @dev `transfer` really moves the funds but returns two odd bytes instead of a bool (interop review TWP-15).
contract OddReturnToken is MockToken {
    function transfer(address to, uint256 a) external override returns (bool) {
        _move(msg.sender, to, a);
        assembly { mstore(0, 0x0101) return(0, 2) }
    }
}

/// @dev `transfer` moves nothing and returns false.
contract FalseReturnToken is MockToken {
    function transfer(address, uint256) external pure override returns (bool) { return false; }
}

/// @dev Simplified ERC-2612 stand-in: the "signature" is valid if r == keccak256(owner, spender, value, deadline). Enough to test how a market uses `permit`.
contract PermitToken is MockToken {
    function permit(address owner, address spender, uint256 value, uint256 deadline, uint8, bytes32 r, bytes32) external {
        require(block.timestamp <= deadline && r == keccak256(abi.encode(owner, spender, value, deadline)), "bad permit");
        allowance[owner][spender] = value;
    }
}
