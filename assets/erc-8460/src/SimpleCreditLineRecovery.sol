// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {IAgentCreditRecovery} from "./IAgentCreditRecovery.sol";
import {SimpleCreditLine} from "./SimpleCreditLine.sol";

/// @notice The calls of an ERC-8461 default registry that the recovery extension makes.
interface IDefaultRegistryMinimal {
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

    function identityRegistry() external view returns (address);
    function recordDefault(uint256 agentId, address owner, address asset, uint256 principal, bytes32 loanRef)
        external
        returns (uint256 recordId);
    function recordCure(uint256 recordId, uint256 recovered) external;
    function getRecord(uint256 recordId) external view returns (DefaultRecord memory);
}

/// @title SimpleCreditLineRecovery
/// @notice SimpleCreditLine with the optional recovery extension. `markDefault` records the default in the named
///         ERC-8461 registry, with this contract as the reporter. Anyone may then settle the loan once, for the
///         principal and fee recorded at the draw: the payment comes to this contract, as liquidity, and the cure is
///         recorded in the same call. The loan stays `Defaulted` and the identity's line stays closed.
/// @dev A reference for the interface, not a lender to deploy with real money.
contract SimpleCreditLineRecovery is SimpleCreditLine, IAgentCreditRecovery {
    IDefaultRegistryMinimal private immutable _defaultRegistry;

    mapping(uint256 => uint256) private _recordOf; // loanId => the registry's recordId
    mapping(uint256 => bool) private _settled;

    error RegistryMismatch();
    error NotDefaulted();
    error AlreadySettled();

    constructor(
        address registry_,
        address asset_,
        uint64 grace_,
        uint64 maxTerm_,
        address admin_,
        address defaultRegistry_
    ) SimpleCreditLine(registry_, asset_, grace_, maxTerm_, admin_) {
        if (IDefaultRegistryMinimal(defaultRegistry_).identityRegistry() != registry_) {
            revert RegistryMismatch();
        }
        _defaultRegistry = IDefaultRegistryMinimal(defaultRegistry_);
    }

    // ---------------------------------------------------------------- views

    function defaultRegistry() external view returns (address) {
        return address(_defaultRegistry);
    }

    function defaultRecordOf(uint256 loanId) external view returns (uint256) {
        return _recordOf[loanId];
    }

    /// @notice ERC-8461's recommended loan reference: keccak256(abi.encode(chainId, lendingContract, loanId)).
    function loanRef(uint256 loanId) public view returns (bytes32) {
        return keccak256(abi.encode(block.chainid, address(this), loanId));
    }

    function settlementDue(uint256 loanId) public view returns (uint256) {
        LoanInfo storage loan = _loans[loanId];
        if (loan.status != LoanStatus.Defaulted || _settled[loanId]) return 0;
        IDefaultRegistryMinimal.DefaultRecord memory r = _defaultRegistry.getRecord(_recordOf[loanId]);
        if (r.curedAt != 0 || r.voidedAt != 0) return 0;
        return loan.principal + loan.fee;
    }

    function supportsInterface(bytes4 interfaceId) public pure override returns (bool) {
        return interfaceId == type(IAgentCreditRecovery).interfaceId || super.supportsInterface(interfaceId);
    }

    // ---------------------------------------------------------------- actions

    /// @notice The core default, then its record in the registry, in the same call: if the registry refuses the
    ///         record, the default reverts and the loan stays `Active`.
    function markDefault(uint256 loanId) public override {
        super.markDefault(loanId);
        LoanInfo storage loan = _loans[loanId];
        _recordOf[loanId] =
            _defaultRegistry.recordDefault(loan.agentId, loan.owner, address(_asset), loan.principal, loanRef(loanId));
    }

    function settleDefault(uint256 loanId, uint256 maxDue) external returns (uint256 paid) {
        LoanInfo storage loan = _loans[loanId];
        if (loan.status != LoanStatus.Defaulted) revert NotDefaulted();
        if (_settled[loanId]) revert AlreadySettled();
        paid = loan.principal + loan.fee;
        if (paid > maxDue) revert DueAboveMax(paid);

        _settled[loanId] = true;
        uint256 recordId = _recordOf[loanId];
        emit DefaultSettled(loanId, loan.agentId, msg.sender, paid, recordId);
        if (!_asset.transferFrom(msg.sender, address(this), paid)) revert TransferFailed();
        _defaultRegistry.recordCure(recordId, paid); // a refused cure reverts the whole payment
    }
}
