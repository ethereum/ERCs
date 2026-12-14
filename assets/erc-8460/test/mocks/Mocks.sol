// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

/// @notice An ERC-721-shaped identity registry reduced to what the tests need: mint, transfer, ownerOf.
contract MockRegistry {
    mapping(uint256 => address) private _owners;

    function mint(address to, uint256 id) external {
        _owners[id] = to;
    }

    function transfer(uint256 id, address to) external {
        require(_owners[id] == msg.sender, "not owner");
        _owners[id] = to;
    }

    function ownerOf(uint256 id) external view returns (address o) {
        o = _owners[id];
        require(o != address(0), "no token");
    }
}

/// @notice An ERC-8461 default registry reduced to the calls the recovery extension makes, with ERC-8461's rules for
///         them (every reporter is its own primary): one live record per reporter and loan reference, no zero owner,
///         principal or reference, a cure by the reporter only and only once. `refuse` makes either call revert, as a
///         registry that refuses it would.
contract MockDefaultRegistry {
    struct DefaultRecord {
        address reporter;
        address primary;
        uint256 agentId;
        address owner;
        address asset;
        uint256 principal;
        bytes32 loanRef;
        uint64 recordedAt;
        uint64 curedAt;
        uint64 voidedAt;
        uint256 recovered;
    }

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

    address public immutable identityRegistry;
    bool public refuseDefaults;
    bool public refuseCures;
    DefaultRecord[] private _records; // index 0 is a sentinel
    mapping(address => mapping(bytes32 => uint256)) public recordOf;

    constructor(address identityRegistry_) {
        identityRegistry = identityRegistry_;
        _records.push();
    }

    function refuse(bool defaults, bool cures) external {
        refuseDefaults = defaults;
        refuseCures = cures;
    }

    function recordDefault(uint256 agentId, address owner, address asset, uint256 principal, bytes32 loanRef)
        external
        returns (uint256 recordId)
    {
        require(!refuseDefaults, "refused");
        require(owner != address(0) && principal != 0 && loanRef != bytes32(0), "bad record");
        require(recordOf[msg.sender][loanRef] == 0, "already recorded");
        recordId = _records.length;
        _records.push(
            DefaultRecord(
                msg.sender, msg.sender, agentId, owner, asset, principal, loanRef, uint64(block.timestamp), 0, 0, 0
            )
        );
        recordOf[msg.sender][loanRef] = recordId;
        emit DefaultRecorded(recordId, msg.sender, agentId, msg.sender, owner, asset, principal, loanRef);
    }

    function recordCure(uint256 recordId, uint256 recovered) external {
        require(!refuseCures, "refused");
        require(recordId != 0 && recordId < _records.length, "unknown record");
        DefaultRecord storage r = _records[recordId];
        require(msg.sender == r.reporter, "not reporter");
        require(r.voidedAt == 0, "voided");
        require(r.curedAt == 0, "already cured");
        r.curedAt = uint64(block.timestamp);
        r.recovered = recovered;
        emit DefaultCureRecorded(recordId, msg.sender, recovered);
    }

    function getRecord(uint256 recordId) external view returns (DefaultRecord memory) {
        require(recordId != 0 && recordId < _records.length, "unknown record");
        return _records[recordId];
    }
}

/// @notice A plain ERC-20 with a public mint.
contract MockToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}
