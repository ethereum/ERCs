// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {IAgentControl, IAgentSale} from "./IAgentHandover.sol";

/// @dev Reference implementation of IAgentSale. No custody of the NFT (the seller approves this contract; the transfer happens inside `buy`), no owner, no fee, no upgrade.
contract AgentSale is IAgentSale {
    IAgentControl public immutable control;
    address public immutable identity;        // the ERC-8004 identity registry, read for `getAgentWallet`
    uint64 public constant MAX_LISTING = 30 days;
    uint256 private constant TRANSFER_GAS = 200_000;

    mapping(uint256 => Listing) private _listings;
    mapping(uint256 => uint64) private _listedEpoch;   // the control epoch the listing was made in
    mapping(address => uint256) private _owed;
    mapping(address => mapping(address => uint256)) private _credit;
    uint256 private _lock = 1;

    constructor(IAgentControl control_, address identity_) {
        control = control_; identity = identity_;
        (bool ok, bytes memory r) = address(control_).staticcall(abi.encodeWithSignature("identity()"));
        if (!ok || r.length != 32 || abi.decode(r, (address)) != identity_) revert BadListing();   // one sale per identity registry: the control and the sale must agree
    }

    modifier nonReentrant() { if (_lock != 1) revert Reentrant(); _lock = 2; _; _lock = 1; }

    function supportsInterface(bytes4 i) external pure returns (bool) { return i == 0x01ffc9a7 || i == type(IAgentSale).interfaceId; }

    function listingOf(uint256 agentId) external view returns (Listing memory) { return _listings[agentId]; }

    // ---------------------------------------------------------------- snapshot
    /// @dev A clean address word (high 96 bits zero), else zero. Never reverts on dirty return data.
    function _addr(bool ok, bytes memory r) private pure returns (address a) {
        if (ok && r.length == 32) { uint256 w = abi.decode(r, (uint256)); if (w <= type(uint160).max) a = address(uint160(w)); }
    }

    function _wallet(uint256 agentId) internal view returns (address w) {
        (bool ok, bytes memory r) = identity.staticcall{gas: 50_000}(abi.encodeWithSignature("getAgentWallet(uint256)", agentId));
        return _addr(ok, r);
    }

    /// @dev The ERC-8004 token's own owner. For an agent controlled through an ERC-8217 binding this can differ from the controller; the buyer sees it in the snapshot.
    function _agentTokenOwner(uint256 agentId) internal view returns (address o) {
        (bool ok, bytes memory r) = identity.staticcall{gas: 150_000}(abi.encodeWithSelector(0x6352211e, agentId));
        return _addr(ok, r);
    }

    function _controlTokenOrZero(uint256 agentId) internal view returns (address nft, uint256 tid) {
        try control.controlToken(agentId) returns (address n, uint256 t) { return (n, t); } catch { return (address(0), 0); }
    }

    function _open(address market, uint256 agentId) internal view returns (uint256 n) {
        (bool ok, bytes memory r) = market.staticcall{gas: 50_000}(abi.encodeWithSignature("openJobsOf(uint256)", agentId));
        if (!ok || r.length != 32) revert BadListing();           // a market that cannot answer cannot be vouched for
        n = abi.decode(r, (uint256));
    }

    function _detachedCount(address market, uint256 agentId) internal view returns (uint256 n) {
        (bool ok, bytes memory r) = market.staticcall{gas: 50_000}(abi.encodeWithSignature("detachedCountOf(uint256)", agentId));
        if (!ok || r.length != 32) revert BadListing();
        n = abi.decode(r, (uint256));
    }

    /// @dev ERC-8004 agent URI (the registry is an ERC-721, so `tokenURI`) hashed; unreadable = hash of nothing.
    function _uriHash(uint256 agentId) internal view returns (bytes32) {
        (bool ok, bytes memory r) = identity.staticcall{gas: 1_000_000}(abi.encodeWithSelector(0xc87b56dd, agentId));
        if (!ok) revert BadListing();     // an unreadable URI must not hash like "no value": two different oversized URIs would give the same snapshot
        return keccak256(r);
    }

    /// @dev Hash of the ERC-8004 metadata values for the keys the buyer cares about (`getMetadata(uint256,string)`).
    function _metaHash(uint256 agentId, string[] calldata keys) internal view returns (bytes32 h) {
        for (uint256 i; i < keys.length; i++) {
            if (keccak256(bytes(keys[i])) == keccak256("agentWallet")) revert BadListing();   // the ERC-8004 registry clears this reserved key on every transfer, so a buyer pinning it could never complete a purchase: the wallet is read on its own (`_wallet`)
            (bool ok, bytes memory r) = identity.staticcall{gas: 1_000_000}(abi.encodeWithSignature("getMetadata(uint256,string)", agentId, keys[i]));
            if (!ok) revert BadListing();   // same rule as the URI: a value that cannot be read cannot be vouched for
            h = keccak256(abi.encode(h, keys[i], keccak256(r)));
        }
    }

    /// @dev URI and listed metadata only (the wallet is cleared by an ERC-8004 transfer, so it is not compared).
    function _contentHash(uint256 agentId, string[] calldata keys) internal view returns (bytes32) {
        return keccak256(abi.encode(_uriHash(agentId), _metaHash(agentId, keys)));
    }

    function _listingHash(uint256 agentId) internal view returns (bytes32) {
        Listing storage l = _listings[agentId];
        return keccak256(abi.encode(l.seller, l.token, l.price, l.expiresAt, l.onlyBuyer));
    }

    /// @dev ERC-8217 `bindingHashOf(agentId)` read from the control contract's binding singleton, so the buyer also pins the exact registration (standard, bound address, token id).
    ///      Zero when there is no singleton or the singleton reverts exactly `UnknownAgent(agentId)` (the agent is unbound). A binding to the agent's own token is a registration like any other and keeps its hash.
    ///      Any other failure (another revert, out of gas, a short answer) reverts `BadListing`: a hash that could not be read must not hash like "no registration".
    function _bindingHash(uint256 agentId) internal view returns (bytes32 h) {
        (bool ok, bytes memory r) = address(control).staticcall{gas: 50_000}(abi.encodeWithSignature("binding8217()"));
        address b = _addr(ok, r);
        if (b == address(0) || b.code.length == 0) return bytes32(0);
        (ok, r) = b.staticcall{gas: 100_000}(abi.encodeWithSignature("bindingHashOf(uint256)", agentId));
        if (ok && r.length == 32) return abi.decode(r, (bytes32));
        uint256 eid; if (r.length == 36) assembly { eid := mload(add(r, 36)) }
        if (ok || r.length != 36 || bytes4(r) != bytes4(keccak256("UnknownAgent(uint256)")) || eid != agentId) revert BadListing();
    }

    function _whoHash(uint256 agentId) internal view returns (bytes32) {
        (address nft, uint256 tid) = _controlTokenOrZero(agentId);
        return keccak256(abi.encode(block.chainid, address(this), agentId, nft, tid, control.controllerOf(agentId), _agentTokenOwner(agentId), _bindingHash(agentId)));
    }

    function _stateHash(uint256 agentId, string[] calldata metadataKeys) internal view returns (bytes32) {
        return keccak256(abi.encode(control.epochOf(agentId), control.operatorChanges(agentId), _wallet(agentId), _uriHash(agentId), _metaHash(agentId, metadataKeys)));
    }

    function _workHash(uint256 agentId, address[] calldata markets) internal view returns (bytes32) {
        uint256[] memory open = new uint256[](markets.length); uint256[] memory det = new uint256[](markets.length);
        for (uint256 i; i < markets.length; i++) { open[i] = _open(markets[i], agentId); det[i] = _detachedCount(markets[i], agentId); }   // a job detached after the buyer looked changes the snapshot, even if nothing else did
        return keccak256(abi.encode(markets, open, det));
    }

    /// @dev Built from four hashes (who controls it, its state, its work, the listing) so each piece stays readable and the stack shallow.
    function snapshotOf(uint256 agentId, address[] calldata markets, string[] calldata metadataKeys) public view returns (bytes32) {
        return keccak256(abi.encode(_whoHash(agentId), _stateHash(agentId, metadataKeys), _workHash(agentId, markets), _listingHash(agentId)));
    }

    // ---------------------------------------------------------------- listing
    function _approved(address nft, uint256 tid, address owner) internal view returns (bool) {
        (bool ok, bytes memory r) = nft.staticcall{gas: 50_000}(abi.encodeWithSignature("getApproved(uint256)", tid));
        if (ok && r.length == 32 && abi.decode(r, (uint256)) == uint256(uint160(address(this)))) return true;   // compared as a word: a dirty answer is just a no
        (ok, r) = nft.staticcall{gas: 50_000}(abi.encodeWithSignature("isApprovedForAll(address,address)", owner, address(this)));
        return ok && r.length == 32 && abi.decode(r, (uint256)) == 1;
    }

    function list(uint256 agentId, address token, uint256 price, uint64 expiresAt, address onlyBuyer) external nonReentrant {
        control.sync(agentId);
        if (control.controllerOf(agentId) != msg.sender || msg.sender == address(0)) revert NotSeller();
        if ((token != address(0) && token.code.length == 0) || price == 0 || expiresAt <= block.timestamp || expiresAt > block.timestamp + MAX_LISTING || onlyBuyer == msg.sender) revert BadListing();
        if (token != address(0)) { (bool nftOk, bytes memory nftR) = token.staticcall{gas: 30_000}(abi.encodeWithSignature("supportsInterface(bytes4)", bytes4(0x80ac58cd))); if (nftOk && nftR.length == 32 && abi.decode(nftR, (uint256)) == 1) revert BadListing(); }   // an NFT contract is not a price token
        (address nft, uint256 tid) = control.controlToken(agentId);
        _bindingHash(agentId);   // a binding whose hash cannot be read is refused at listing, not hashed as zero
        if (!_approved(nft, tid, msg.sender)) revert NotApproved();
        if (!(nft == identity && tid == agentId) && _agentTokenOwner(agentId) != msg.sender) revert AgentTokenNotWithSeller();   // a bound agent whose ERC-8004 token sits elsewhere could never be sold: refuse the listing now
        _listings[agentId] = Listing(msg.sender, token, price, expiresAt, onlyBuyer);
        _listedEpoch[agentId] = control.epochOf(agentId);
        emit Listed(agentId, msg.sender, token, price, expiresAt, onlyBuyer);
    }

    /// @dev The seller can cancel at any time; anyone can cancel a listing that has expired or whose seller no longer controls the agent.
    function cancel(uint256 agentId) external nonReentrant {
        Listing memory l = _listings[agentId];
        if (l.seller == address(0)) revert NoListing();
        if (msg.sender != l.seller && block.timestamp < l.expiresAt) {
            address c = control.controllerOf(agentId);
            if (c == l.seller || c == address(0)) revert NotSeller();   // a stranger may cancel only when the controller is readable and is someone else
        }
        try control.sync(agentId) {} catch {}                                   // every state-changing function syncs first, so a stale operator grant cannot be revived by a cancel in between
        delete _listings[agentId];
        emit ListingCancelled(agentId, msg.sender);
    }

    // ---------------------------------------------------------------- purchase
    function buy(uint256 agentId, bytes32 expectedSnapshot, address[] calldata markets, string[] calldata metadataKeys, uint256 maxPrice) external payable nonReentrant {
        Listing memory l = _listings[agentId];
        (uint64 epochBefore, bool bound) = _preflight(agentId, l, expectedSnapshot, markets, metadataKeys, maxPrice);
        bytes32 fp = _fingerprint(agentId, markets);                          // operator changes, binding and detach counts as the buyer saw them
        bytes32 contentBefore = _contentHash(agentId, metadataKeys);          // read while the listing still stands: the baseline is what the buyer's snapshot saw
        delete _listings[agentId];                                            // effects first
        (address nft0, uint256 tid0) = control.controlToken(agentId);       // fixed now: a callback during the payment cannot point the sale at another token
        _pull(l.token, msg.sender, l.price);
        _handover(agentId, l, bound, nft0, tid0);
        if (_contentHash(agentId, metadataKeys) != contentBefore) revert Stale();   // a payment token or control NFT called back and changed the URI or metadata after the snapshot check
        uint64 epochAfter = _complete(agentId, l, epochBefore, expectedSnapshot);
        if (_contentHash(agentId, metadataKeys) != contentBefore) revert Stale();   // and again after the seller's payout: its callback must not change the URI or metadata the buyer checked
        _verifyEnd(agentId, bound, nft0, tid0);                              // after the seller was paid: a payout callback must not take the agent back (revert undoes the whole sale)
        _noOpenJobs(agentId, markets);                                       // a callback during the payment or payout must not have opened work for the buyer
        if (control.epochOf(agentId) != epochAfter || _fingerprint(agentId, markets) != fp) revert Stale();   // nor changed the epoch, an operator grant, the binding or a market's detach count after the check
    }

    function _fingerprint(uint256 agentId, address[] calldata markets) internal view returns (bytes32) {
        uint256[] memory det = new uint256[](markets.length);
        for (uint256 i; i < markets.length; i++) det[i] = _detachedCount(markets[i], agentId);
        return keccak256(abi.encode(control.operatorChanges(agentId), _bindingHash(agentId), det));
    }

    /// @dev Final check, after the last external call: the same control token, held by the buyer, and for a bound agent the ERC-8004 token too.
    function _verifyEnd(uint256 agentId, bool bound, address nft0, uint256 tid0) internal view {
        (address nft1, uint256 tid1) = control.controlToken(agentId);
        if (nft1 != nft0 || tid1 != tid0 || control.controllerOf(agentId) != msg.sender) revert Stale();
        if (bound && _agentTokenOwner(agentId) != msg.sender) revert Stale();
    }

    function _complete(uint256 agentId, Listing memory l, uint64 epochBefore, bytes32 snapshot) internal returns (uint64 epochAfter) {
        epochAfter = control.sync(agentId);
        emit AgentSold(agentId, l.seller, msg.sender, l.token, l.price, epochBefore, epochAfter, snapshot);
        _send(agentId, l.token, l.seller, l.price);
    }

    /// @dev Everything that can be checked without moving anything. Returns the epoch before the sale and whether the agent is controlled through a bound NFT (so the ERC-8004 token must travel too).
    function _preflight(uint256 agentId, Listing memory l, bytes32 expectedSnapshot, address[] calldata markets, string[] calldata metadataKeys, uint256 maxPrice) internal returns (uint64 epochBefore, bool bound) {
        if (l.seller == address(0)) revert NoListing();
        if (block.timestamp >= l.expiresAt) revert ListingExpired();
        if (l.onlyBuyer != address(0) && l.onlyBuyer != msg.sender) revert NotForYou();
        if (msg.sender == l.seller) revert NotForYou();
        if (l.price > maxPrice) revert PriceTooHigh();
        epochBefore = control.sync(agentId);
        if (control.controllerOf(agentId) != l.seller || epochBefore != _listedEpoch[agentId]) revert Stale();   // left the seller and came back: list again
        bytes32 actual = snapshotOf(agentId, markets, metadataKeys);
        if (actual != expectedSnapshot) revert SnapshotMismatch(expectedSnapshot, actual);
        _noOpenJobs(agentId, markets);
        (address nft, uint256 tid) = control.controlToken(agentId);
        bound = !(nft == identity && tid == agentId);   // a control token that is another token of the same registry is still a bound agent
        if (bound) {   // the ERC-8004 token must be the seller's and travel with the bound NFT: nobody else may keep authority over the agent's URI, metadata and wallet
            if (_agentTokenOwner(agentId) != l.seller) revert AgentTokenNotWithSeller();
            if (!_approved(identity, agentId, l.seller)) revert NotApproved();
        }
    }

    function _noOpenJobs(uint256 agentId, address[] calldata markets) internal view {
        for (uint256 i; i < markets.length; i++) { uint256 n = _open(markets[i], agentId); if (n != 0) revert OpenJobs(markets[i], n); }
    }

    /// @dev Moves the control token and, for a bound agent, the ERC-8004 token. Reverts unless both really moved.
    function _handover(uint256 agentId, Listing memory l, bool bound, address nft, uint256 tid) internal {
        if (!_approved(nft, tid, l.seller)) revert NotApproved();
        (bool ok,) = nft.call(abi.encodeWithSignature("transferFrom(address,address,uint256)", l.seller, msg.sender, tid));
        if (!ok || control.controllerOf(agentId) != msg.sender) revert Stale();   // the NFT really moved, or nothing happened
        if (bound) {
            (ok,) = identity.call(abi.encodeWithSignature("transferFrom(address,address,uint256)", l.seller, msg.sender, agentId));
            if (!ok || _agentTokenOwner(agentId) != msg.sender) revert Stale();
        }
    }

    // ---------------------------------------------------------------- money: same pattern as the work escrow (balance-delta pull, credit fallback)
    function owed(address token) external view returns (uint256) { return _owed[token]; }
    function claimable(address token, address account) external view returns (uint256) { return _credit[token][account]; }

    /// @dev ETH when `token == address(0)`: exactly `amount` must arrive as msg.value. Any other token: balance-delta pull, and no ETH may come with it.
    function _pull(address token, address from, uint256 amount) internal {
        if (token == address(0)) {
            if (msg.value != amount) revert BadToken();
            _owed[token] += amount;
            if (address(this).balance < _owed[token]) revert Insolvent();
            return;
        }
        if (msg.value != 0) revert BadToken();
        uint256 before = _bal(token);
        if (before == type(uint256).max) revert BadToken();
        (bool ok, bytes memory r) = token.call(abi.encodeWithSelector(0x23b872dd, from, address(this), amount));
        if (!ok || (r.length != 0 && !(r.length == 32 && abi.decode(r, (uint256)) == 1))) revert BadToken();
        uint256 after_ = _bal(token);
        if (after_ == type(uint256).max || after_ < before || after_ - before != amount) revert BadToken();   // a short or odd balance answer is BadToken, never a panic
        _owed[token] += amount;
        if (after_ < _owed[token]) revert Insolvent();
    }

    function _bal(address token) private view returns (uint256) {
        if (token == address(0)) return address(this).balance;
        (bool ok, bytes memory r) = token.staticcall{gas: 30_000}(abi.encodeWithSelector(0x70a08231, address(this)));
        return (ok && r.length == 32) ? abi.decode(r, (uint256)) : type(uint256).max;
    }

    /// @dev Same rule as the work escrow: every transfer that succeeds is judged by the balance, so funds that did not leave are credited and funds that left are never also credited.
    function _send(uint256 agentId, address token, address to, uint256 amount) internal {
        bool ok; uint256 out;                                               // out: what really left
        if (token == address(0)) {
            (ok,) = to.call{value: amount, gas: TRANSFER_GAS}("");
            if (ok) out = amount;
        } else {
            uint256 b0 = _bal(token);
            bytes memory data = abi.encodeWithSelector(0xa9059cbb, to, amount); uint256 g = TRANSFER_GAS;
            assembly { ok := call(g, token, 0, add(data, 32), mload(data), 0, 32) }
            if (ok) {                                                       // judged by what the balance did, never by the return value
                uint256 b1 = _bal(token);
                if (b0 == type(uint256).max || b1 == type(uint256).max) revert BadToken();   // nobody can say whether the money left, so the sale is undone rather than guessed
                out = b0 > b1 ? b0 - b1 : 0;
                if (out > amount) revert BadToken();                           // a token that takes more than asked would drain other sellers' money: undo the sale
            }
        }
        if (out > 0) _owed[token] -= out;
        if (out < amount) { _credit[token][to] += amount - out; emit Credited(agentId, token, to, amount - out); }   // only the part that did not leave: a partial payout is never credited in full (v0.7.1, ApeBucket M3)
    }

    function withdraw(address token, address to) external nonReentrant {
        uint256 a = _credit[token][msg.sender];
        if (a == 0) revert NothingOwed();
        if (to == address(this) || to == address(0)) revert BadToken();   // sending a credit to this contract or to nowhere would burn it
        _credit[token][msg.sender] = 0; _owed[token] -= a;
        if (token == address(0)) {
            (bool sent,) = to.call{value: a}("");
            if (!sent) revert BadToken();
        } else {
            uint256 b0 = _bal(token);
            (bool ok,) = token.call(abi.encodeWithSelector(0xa9059cbb, to, a));
            if (!ok) revert BadToken();
            uint256 b1 = _bal(token);                                     // judged by the balance, as in the market: an odd return value must never lock a credit
            if (b0 == type(uint256).max || b1 == type(uint256).max || b0 <= b1 || b0 - b1 > a) revert BadToken();   // nothing left, or more than asked: undo
            if (b0 - b1 < a) { uint256 rest = a - (b0 - b1); _credit[token][msg.sender] = rest; _owed[token] += rest; a -= rest; }   // a partial transfer pays what left and keeps the rest as credit
        }
        emit Withdrawn(token, msg.sender, to, a);
    }
}
