// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

// A small, self-contained example. Synchronization work scales with the number
// of whole units crossed. The issuer and metadata below are for illustration.
interface IDualNatureActivation {
    event Activated(uint256 indexed tokenId, address indexed owner, uint256 amount, bool permanent);
    event Redeemed(uint256 indexed tokenId, address indexed owner, uint256 amount);
    event RedemptionRenounced(uint256 indexed tokenId, address indexed owner);

    function unit() external view returns (uint256);
    function redeemableSupply() external view returns (uint256);
    function activationModes() external view returns (bool redeemable, bool permanent);
    function activate(uint256 tokenId) external;
    function activatePermanently(uint256 tokenId) external;
    function redeem(uint256 tokenId) external returns (uint256 amount);
    function renounceRedemption(uint256 tokenId) external;
}

interface IDualNatureActivationMirror {
    enum State {
        Linked,
        Redeemable,
        Permanent
    }

    function activationState(uint256 tokenId) external view returns (State);
}

interface IDualNatureCheckedTransfer {
    function safeTransferFromWithState(
        address from,
        address to,
        uint256 tokenId,
        IDualNatureActivationMirror.State expectedState,
        bytes calldata data
    ) external;
}

interface IERC721Receiver {
    function onERC721Received(address operator, address from, uint256 id, bytes calldata data) external returns (bytes4);
}

contract ActivationBase is IDualNatureActivation {
    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);
    event SkipNFTSet(address indexed owner, bool status);

    string public constant name = "Activation Base";
    string public constant symbol = "BASE";
    uint8 public constant decimals = 0;
    uint256 public immutable unit;
    uint256 public redeemableSupply;
    uint256 public totalSupply;
    uint256 public cap;

    address private immutable issuer;
    ActivationMirror private immutable mirror;
    bool private immutable canRedeem;
    bool private immutable canPermanentlyActivate;

    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    mapping(address => bool) public getSkipNFT;

    constructor(uint256 unit_, bool redeemable, bool permanent, uint256 cap_) {
        require(unit_ > 0 && (redeemable || permanent), "invalid configuration");
        issuer = msg.sender;
        unit = unit_;
        canRedeem = redeemable;
        canPermanentlyActivate = permanent;
        cap = cap_;
        mirror = new ActivationMirror();
    }

    function mirrorERC721() external view returns (address) {
        return address(mirror);
    }

    function activationModes() external view returns (bool redeemable, bool permanent) {
        return (canRedeem, canPermanentlyActivate);
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        _transfer(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        _transfer(from, to, amount);
        return true;
    }

    function _transfer(address from, address to, uint256 amount) private {
        _move(from, to, amount);
        if (from != to && amount != 0) {
            _sync(from);
            _sync(to);
        }
    }

    function _move(address from, address to, uint256 amount) private {
        require(from != address(0) && to != address(0), "zero address");
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        emit Transfer(from, to, amount);
    }

    // The mirror has already moved the exact linked ID. A second sync could
    // displace an unrelated ID. ERC-721 authorization covers this unit.
    function moveLinkedUnit(address from, address to) external {
        require(msg.sender == address(mirror), "mirror only");
        require(!getSkipNFT[to], "skipped recipient");
        _move(from, to, unit);
    }

    function setSkipNFT(bool skip) external {
        if (getSkipNFT[msg.sender] == skip) return;
        getSkipNFT[msg.sender] = skip;
        _sync(msg.sender);
        emit SkipNFTSet(msg.sender, skip);
    }

    function _sync(address account) private {
        mirror.sync(account, getSkipNFT[account] ? 0 : balanceOf[account] / unit);
    }

    // Independent issuance and cap changes share the same reservation check.
    function mint(address to, uint256 amount) external {
        require(msg.sender == issuer, "issuer only");
        _mint(to, amount);
    }

    function setCap(uint256 newCap) external {
        require(msg.sender == issuer, "issuer only");
        cap = newCap;
        _checkCapacity();
    }

    function _checkCapacity() private view {
        require(totalSupply <= cap && redeemableSupply <= (cap - totalSupply) / unit, "capacity");
    }

    function _mint(address to, uint256 amount) private {
        require(to != address(0), "zero recipient");
        totalSupply += amount;
        _checkCapacity();
        balanceOf[to] += amount;
        emit Transfer(address(0), to, amount);
        _sync(to);
    }

    function activate(uint256 id) external {
        require(canRedeem, "redeemable disabled");
        _activate(id, false);
    }

    function activatePermanently(uint256 id) external {
        require(canPermanentlyActivate, "permanent disabled");
        _activate(id, true);
    }

    function _activate(uint256 id, bool permanent) private {
        mirror.detach(msg.sender, id, permanent);
        // Detaching precisely one linked ID has already reconciled the burn.
        balanceOf[msg.sender] -= unit;
        totalSupply -= unit;
        if (!permanent) ++redeemableSupply;
        emit Transfer(msg.sender, address(0), unit);
        emit Activated(id, msg.sender, unit, permanent);
    }

    function redeem(uint256 id) external returns (uint256 amount) {
        require(canRedeem, "redeemable disabled");
        mirror.consume(msg.sender, id, false);
        --redeemableSupply;
        _mint(msg.sender, unit);
        emit Redeemed(id, msg.sender, unit);
        return unit;
    }

    function renounceRedemption(uint256 id) external {
        require(canRedeem && canPermanentlyActivate, "renunciation disabled");
        mirror.consume(msg.sender, id, true);
        --redeemableSupply;
        emit RedemptionRenounced(id, msg.sender);
    }
}

contract ActivationMirror is IDualNatureActivationMirror, IDualNatureCheckedTransfer {
    event Transfer(address indexed from, address indexed to, uint256 indexed tokenId);
    event Approval(address indexed owner, address indexed approved, uint256 indexed tokenId);
    event ApprovalForAll(address indexed owner, address indexed operator, bool approved);
    event MetadataUpdate(uint256 tokenId);
    event BatchMetadataUpdate(uint256 fromTokenId, uint256 toTokenId);

    string public constant name = "Activation Mirror";
    string public constant symbol = "MIRROR";
    address public immutable baseERC20 = msg.sender;

    // Monotonic issuance avoids reusing retired IDs. Start at the first test ID.
    uint256 private nextId = 42;
    mapping(uint256 => address) private owners;
    mapping(address => uint256) private balances;
    mapping(uint256 => State) private states;
    mapping(uint256 => address) private approvals;
    mapping(address => mapping(address => bool)) public isApprovedForAll;

    // Only linked IDs participate in synchronization. Removing an arbitrary
    // selected ID takes constant time, regardless of the activated inventory.
    mapping(address => uint256[]) private linked;
    mapping(uint256 => uint256) private position;

    modifier onlyBase() {
        require(msg.sender == baseERC20, "base only");
        _;
    }

    function supportsInterface(bytes4 id) external pure returns (bool) {
        return id == 0x01ffc9a7 || id == 0x80ac58cd || id == 0x5b5e139f || id == 0x49064906
            || id == type(IDualNatureActivationMirror).interfaceId || id == type(IDualNatureCheckedTransfer).interfaceId;
    }

    function ownerOf(uint256 id) public view returns (address) {
        address owner = owners[id];
        require(owner != address(0), "absent ID");
        return owner;
    }

    function balanceOf(address owner) external view returns (uint256) {
        require(owner != address(0), "zero owner");
        return balances[owner];
    }

    function activationState(uint256 id) public view returns (State) {
        ownerOf(id);
        return states[id];
    }

    function tokenURI(uint256 id) external view returns (string memory) {
        State state = activationState(id);
        string memory label = state == State.Linked ? "Linked" : state == State.Redeemable ? "Redeemable" : "Permanent";
        return string.concat("data:application/json,%7B%22name%22%3A%22", label, "%22%7D");
    }

    function linkedCount(address account) external view returns (uint256) {
        return linked[account].length;
    }

    function linkedIdAt(address account, uint256 index) external view returns (uint256) {
        return linked[account][index];
    }

    function _addLinked(address owner, uint256 id) private {
        position[id] = linked[owner].length;
        linked[owner].push(id);
    }

    function _removeLinked(address owner, uint256 id) private {
        uint256[] storage ids = linked[owner];
        uint256 last = ids[ids.length - 1];
        uint256 index = position[id];
        ids[index] = last;
        position[last] = index;
        ids.pop();
        delete position[id];
    }

    function sync(address owner, uint256 target) external onlyBase {
        uint256[] storage ids = linked[owner];
        while (ids.length > target) {
            uint256 id = ids[ids.length - 1];
            _removeLinked(owner, id);
            _burn(owner, id);
        }
        while (ids.length < target) {
            uint256 id = nextId++;
            owners[id] = owner;
            ++balances[owner];
            _addLinked(owner, id);
            emit Transfer(address(0), owner, id);
        }
    }

    function _burn(address owner, uint256 id) private {
        delete approvals[id];
        delete owners[id];
        delete states[id];
        --balances[owner];
        emit Transfer(owner, address(0), id);
    }

    function detach(address owner, uint256 id, bool permanent) external onlyBase {
        require(ownerOf(id) == owner && states[id] == State.Linked, "not owner's linked ID");
        _removeLinked(owner, id);
        _changeState(owner, id, permanent ? State.Permanent : State.Redeemable);
    }

    function consume(address owner, uint256 id, bool renounce) external onlyBase {
        require(ownerOf(id) == owner && states[id] == State.Redeemable, "not owner's claim");
        if (renounce) _changeState(owner, id, State.Permanent);
        else _burn(owner, id);
    }

    function _changeState(address owner, uint256 id, State state) private {
        if (approvals[id] != address(0)) {
            delete approvals[id];
            emit Approval(owner, address(0), id);
        }
        states[id] = state;
        emit MetadataUpdate(id);
    }

    function getApproved(uint256 id) external view returns (address) {
        ownerOf(id);
        return approvals[id];
    }

    function approve(address approved, uint256 id) external {
        address owner = ownerOf(id);
        require(msg.sender == owner || isApprovedForAll[owner][msg.sender], "unauthorized approval");
        approvals[id] = approved;
        emit Approval(owner, approved, id);
    }

    function setApprovalForAll(address operator, bool approved) external {
        require(msg.sender != operator, "self approval");
        isApprovedForAll[msg.sender][operator] = approved;
        emit ApprovalForAll(msg.sender, operator, approved);
    }

    function transferFrom(address from, address to, uint256 id) public {
        address owner = ownerOf(id);
        require(owner == from && to != address(0), "invalid transfer");
        require(
            msg.sender == owner || approvals[id] == msg.sender || isApprovedForAll[owner][msg.sender], "unauthorized"
        );
        delete approvals[id];
        if (from != to) {
            owners[id] = to;
            --balances[from];
            ++balances[to];
            if (states[id] == State.Linked) {
                _removeLinked(from, id);
                _addLinked(to, id);
                ActivationBase(baseERC20).moveLinkedUnit(from, to);
            }
        }
        emit Transfer(from, to, id);
    }

    function safeTransferFrom(address from, address to, uint256 id) external {
        safeTransferFrom(from, to, id, "");
    }

    function safeTransferFrom(address from, address to, uint256 id, bytes memory data) public {
        transferFrom(from, to, id);
        // The new owner may exercise the right during receipt. No writes follow
        // this callback, and rejection unwinds both contracts.
        if (to.code.length != 0) {
            bytes4 accepted = IERC721Receiver(to).onERC721Received(msg.sender, from, id, data);
            require(accepted == IERC721Receiver.onERC721Received.selector, "receiver rejected");
        }
    }

    function safeTransferFromWithState(address from, address to, uint256 id, State expectedState, bytes calldata data)
        external
    {
        // No external code can run between this check and changing ownership.
        require(activationState(id) == expectedState, "state mismatch");
        safeTransferFrom(from, to, id, data);
    }
}
