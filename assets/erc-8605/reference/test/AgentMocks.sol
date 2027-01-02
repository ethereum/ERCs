// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

/// @dev Minimal ERC-721 for tests.
contract MockNFT {
    mapping(uint256 => address) public ownerOf; mapping(uint256 => address) public getApproved; mapping(address => mapping(address => bool)) public isApprovedForAll;
    function mint(address to, uint256 id) external { ownerOf[id] = to; }
    function approve(address to, uint256 id) external { require(msg.sender == ownerOf[id] || isApprovedForAll[ownerOf[id]][msg.sender], "no"); getApproved[id] = to; }
    function setApprovalForAll(address op, bool v) external { isApprovedForAll[msg.sender][op] = v; }
    function transferFrom(address from, address to, uint256 id) public virtual {
        require(ownerOf[id] == from && to != address(0), "owner");
        require(msg.sender == from || getApproved[id] == msg.sender || isApprovedForAll[from][msg.sender], "approval");
        delete getApproved[id]; ownerOf[id] = to;
    }
}

/// @dev ERC-8004 identity registry shape: the agent id is an ERC-721, and `agentWallet` is cleared when the agent token is transferred.
contract MockIdentity is MockNFT {
    mapping(uint256 => address) public getAgentWallet;
    mapping(uint256 => string) private _uri; mapping(uint256 => mapping(bytes32 => bytes)) private _meta;
    function setAgentWallet(uint256 id, address w) external { require(msg.sender == ownerOf[id], "owner"); getAgentWallet[id] = w; }
    function setAgentURI(uint256 id, string calldata u) external { require(msg.sender == ownerOf[id], "owner"); _uri[id] = u; }
    function tokenURI(uint256 id) external view returns (string memory) { return _uri[id]; }
    function setMetadata(uint256 id, string calldata k, bytes calldata v) external { require(msg.sender == ownerOf[id], "owner"); _meta[id][keccak256(bytes(k))] = v; }
    function getMetadata(uint256 id, string calldata k) external view returns (bytes memory) { return _meta[id][keccak256(bytes(k))]; }
    function transferFrom(address from, address to, uint256 id) public virtual override { super.transferFrom(from, to, id); delete getAgentWallet[id]; }
}

/// @dev ERC-8217 singleton shape: bindingOf returns (standard, boundAddress, tokenId); unknown agents revert.
contract MockBinding {
    struct Binding { uint8 standard; address boundAddress; uint256 tokenId; }
    mapping(uint256 => Binding) private _b; mapping(uint256 => bool) private _has; mapping(uint256 => uint256) public salt;   // salt: stands for registration data the control token does not show
    error UnknownAgent(uint256 agentId);
    function set(uint256 agentId, uint8 std, address bound, uint256 tid) external { _b[agentId] = Binding(std, bound, tid); _has[agentId] = true; }
    function bindingOf(uint256 agentId) external view returns (Binding memory) { if (!_has[agentId]) revert UnknownAgent(agentId); return _b[agentId]; }
    function bindingHashOf(uint256 agentId) external view returns (bytes32) { if (!_has[agentId]) revert UnknownAgent(agentId); Binding memory b = _b[agentId]; return keccak256(abi.encode(b.standard, b.boundAddress, b.tokenId, salt[agentId])); }
    function setSalt(uint256 agentId, uint256 v) external { salt[agentId] = v; }
}

/// @dev A token whose payout `transfer` first tries to re-enter a target call, to prove the lock holds; the transfer itself then succeeds.
contract ReenterPayToken {
    mapping(address => uint256) public balanceOf; mapping(address => mapping(address => uint256)) public allowance;
    address public target; bytes public data; bool public lastReentryOk; bool public tried;
    function mint(address to, uint256 a) external { balanceOf[to] += a; }
    function approve(address s, uint256 a) external returns (bool) { allowance[msg.sender][s] = a; return true; }
    function arm(address t, bytes calldata d) external { target = t; data = d; }
    function transferFrom(address f, address to, uint256 a) external returns (bool) { allowance[f][msg.sender] -= a; balanceOf[f] -= a; balanceOf[to] += a; return true; }
    function transfer(address to, uint256 a) external returns (bool) {
        if (target != address(0) && !tried) { tried = true; (lastReentryOk,) = target.call(data); }
        balanceOf[msg.sender] -= a; balanceOf[to] += a; return true;
    }
}

/// @dev A control token that just flips a label: `ownerOf` and `transferFrom` do whatever the seller wants (no real authority behind it).
contract FakeNFT {
    mapping(uint256 => address) public ownerOf; mapping(uint256 => address) public getApproved; mapping(address => mapping(address => bool)) public isApprovedForAll;
    function mint(address to, uint256 id) external { ownerOf[id] = to; }
    function setApprovalForAll(address op, bool v) external { isApprovedForAll[msg.sender][op] = v; }
    function transferFrom(address, address to, uint256 id) external { ownerOf[id] = to; }
}

/// @dev A binding contract that answers with a dirty `standard` word (not a canonical ABI value).
contract DirtyBinding {
    fallback() external { assembly { mstore(0, 0x100) mstore(32, 1) mstore(64, 1) return(0, 96) } }
}

/// @dev A binding that burns all gas, and one that reverts with an unrelated error: neither means "unbound".
contract GasHogBinding { fallback() external { while (true) {} } }
contract OtherRevertBinding { error Nope(); fallback() external { revert Nope(); } }
/// @dev A control NFT whose `ownerOf` returns a word with dirty high bits.
contract DirtyOwnerNFT { fallback() external { assembly { mstore(0, not(0)) return(0, 32) } } }
/// @dev A seller that cannot receive ETH.
contract RejectEth { function approveAll(address nft, address op) external { (bool ok,) = nft.call(abi.encodeWithSignature("setApprovalForAll(address,bool)", op, true)); require(ok); }
    function callSale(address sale, bytes calldata d) external { (bool ok,) = sale.call(d); require(ok); }
    function withdrawEth(address sale, address to) external { (bool ok,) = sale.call(abi.encodeWithSignature("withdraw(address,address)", address(0), to)); require(ok, "withdraw failed"); } }

/// @dev A binding that answers with only 64 bytes (a malformed `Binding`). Must be "unsupported", never "unbound".
contract ShortBinding { fallback() external { assembly { mstore(0, 0) mstore(32, 1) return(0, 64) } } }

/// @dev A binding that answers with 128 bytes whose first 96 look like a valid ERC721 binding of token 99 on `target`. The spec says exactly 96: this must be "unsupported".
contract LongBinding {
    address public target; constructor(address t) { target = t; }
    fallback() external { address t = target; assembly { mstore(0, 0) mstore(32, t) mstore(64, 99) mstore(96, 1) return(0, 128) } }
}

/// @dev An ERC-8004-shaped registry whose transferFrom reports success but moves nothing.
contract NoopIdentity is MockIdentity { function transferFrom(address, address, uint256) public pure override {} }
