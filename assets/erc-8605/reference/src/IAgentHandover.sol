// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

/// @title Agent Handover: control epochs, epoch-bound operators and an atomic sale for ERC-8004 agents controlled by an NFT.
/// @notice Working title "Tokyo Agent Handover" (TAH). Draft, unaudited, not submitted. Number-free.
///         It does not define how an NFT points to an agent (ERC-8004 and ERC-8217 do that). It defines what happens to the agent when control of that NFT changes hands.
interface IAgentControl {
    event ControlChanged(uint256 indexed agentId, uint64 indexed epoch, address indexed controller, address previousController);
    event OperatorGranted(uint256 indexed agentId, address indexed operator, bytes32 scope, uint64 epoch, uint64 expiresAt);
    event OperatorRevoked(uint256 indexed agentId, address indexed operator, bytes32 scope);

    error NotController();
    error Unsupported();      // the agent's binding is not an ERC-721 token
    error BadExpiry();
    error BadOperator();      // grantOperator: the zero address cannot be an operator
    error Unreadable();       // `sync` refuses to record a change of controller it could not read cleanly (starved gas, a hostile or broken token)

    /// @notice The ERC-721 whose owner controls the agent: the ERC-8217 bound token if the agent has an ERC721 binding, otherwise the ERC-8004 agent token itself.
    function controlToken(uint256 agentId) external view returns (address nft, uint256 tokenId);
    /// @notice Current controller, read live from `controlToken`'s `ownerOf`. Zero if it cannot be read cleanly (call failed, wrong length, dirty address word, zero owner) or the binding is of an unsupported standard (`controlToken` itself reverts `Unsupported` in that case). Never reverts for that reason.
    function controllerOf(uint256 agentId) external view returns (address);
    /// @notice The epoch as of now: the last recorded epoch, plus one if the live controller differs from the last recorded one. Starts at 1 at the first `sync`.
    function epochOf(uint256 agentId) external view returns (uint64);
    /// @notice True if the live controller differs from the last recorded one (a transfer happened and nobody has called `sync`).
    function isStale(uint256 agentId) external view returns (bool);
    /// @notice The epoch that was in force at time `t` according to the recorded changes. Exact for every change that was synced; a transfer that nobody synced is not visible until it is.
    function epochAt(uint256 agentId, uint64 t) external view returns (uint64);
    /// @notice Anyone may record a change of controller. Every state-changing function below calls it first. Reverts `Unreadable` instead of recording when the controller cannot be read cleanly, so a caller cannot manufacture an epoch change by starving gas.
    function sync(uint256 agentId) external returns (uint64 epoch);

    /// @notice The controller lets `operator` act for the agent for `scope` (an application-defined tag, `bytes32(0)` = any) until `expiresAt`. Void automatically when the epoch changes.
    function grantOperator(uint256 agentId, address operator, bytes32 scope, uint64 expiresAt) external;
    /// @notice Removes exactly the grant stored under `scope`. A wildcard grant (scope 0) is a separate grant: revoking a specific scope does NOT remove it; revoke scope 0 to remove it.
    function revokeOperator(uint256 agentId, address operator, bytes32 scope) external;
    function isOperator(uint256 agentId, address operator, bytes32 scope) external view returns (bool);
    /// @notice Number of grants and revocations ever made for the agent. Part of the sale snapshot, so a change after the buyer looked is detected.
    function operatorChanges(uint256 agentId) external view returns (uint256);
}

interface IAgentSale {
    struct Listing { address seller; address token; uint256 price; uint64 expiresAt; address onlyBuyer; }

    event Listed(uint256 indexed agentId, address indexed seller, address token, uint256 price, uint64 expiresAt, address onlyBuyer);
    event ListingCancelled(uint256 indexed agentId, address indexed by);
    /// @notice The public record of a handover. `snapshot` is the hash the buyer committed to; `epochAfter` is the new epoch.
    event AgentSold(uint256 indexed agentId, address indexed seller, address indexed buyer, address token, uint256 price, uint64 epochBefore, uint64 epochAfter, bytes32 snapshot);
    event Credited(uint256 indexed agentId, address indexed token, address indexed to, uint256 amount);
    event Withdrawn(address indexed token, address indexed account, address to, uint256 amount);

    error NotSeller();
    error NoListing();
    error ListingExpired();
    error NotForYou();
    error SnapshotMismatch(bytes32 expected, bytes32 actual);
    error OpenJobs(address market, uint256 count);
    error PriceTooHigh();
    error BadListing();
    error NotApproved();      // the sale contract is not approved to move the control token
    error AgentTokenNotWithSeller(); // the control token is a bound NFT, so the seller must own the ERC-8004 token too (it is handed over in the same purchase)
    error Stale();            // the listing's seller no longer controls the agent
    error BadToken();
    error Insolvent();
    error Reentrant();
    error NothingOwed();

    function control() external view returns (IAgentControl);
    function listingOf(uint256 agentId) external view returns (Listing memory);
    /// @notice The state the buyer is buying, as a hash: agent id, control token (contract and id), controller, the ERC-8004 token's own owner, epoch, operator changes, ERC-8004 `agentWallet`, the hash of the agent URI (`tokenURI`), the values of the ERC-8004 metadata keys the buyer lists, the listing terms (seller, token, price, expiry, onlyBuyer), and for each listed market the number of open jobs.
    ///         `markets` are contracts that implement `openJobsOf(agentId)` (see ITokyoWorkAgentJobs). A client SHOULD list every market that has emitted a job event for this agent; the snapshot only covers the markets it is given.
    function snapshotOf(uint256 agentId, address[] calldata markets, string[] calldata metadataKeys) external view returns (bytes32);
    /// @notice `token == address(0)` lists the agent for ETH.
    function list(uint256 agentId, address token, uint256 price, uint64 expiresAt, address onlyBuyer) external;
    function cancel(uint256 agentId) external;
    /// @notice Atomic purchase. Reverts unless the live snapshot (which includes the listing's token and price) equals `expectedSnapshot`, no listed market reports an open job, and `price <= maxPrice`. For an agent controlled through a bound NFT the seller MUST own the ERC-8004 token as well, and both tokens move to the buyer in this call (the seller approves the sale contract for both). `token == address(0)` means ETH: send exactly `price` as `msg.value`; for any other token `msg.value` MUST be zero.
    function buy(uint256 agentId, bytes32 expectedSnapshot, address[] calldata markets, string[] calldata metadataKeys, uint256 maxPrice) external payable;
    function owed(address token) external view returns (uint256);
    function claimable(address token, address account) external view returns (uint256);
    function withdraw(address token, address to) external;
}
