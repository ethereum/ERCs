// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

/// @title Agent Credit Lines, recovery extension (draft ERC, optional)
/// @notice Lets any account pay a defaulted loan of an Agent Credit Lines lender through one ABI. The lender reports its
///         defaults itself to one ERC-8461 default registry, and records the payment there as the default's cure in the
///         same call, so a payment cannot succeed while the record stays open. The loan stays `Defaulted`.
/// @dev The ERC-165 identifier is `type(IAgentCreditRecovery).interfaceId`. A lender that implements this also
///      implements `IAgentCreditLine`.
interface IAgentCreditRecovery {
    /// @notice A defaulted loan was settled: `payer` paid `amount`, recorded as the cure of `recordId`.
    event DefaultSettled(
        uint256 indexed loanId, uint256 indexed agentId, address indexed payer, uint256 amount, uint256 recordId
    );

    /// @notice The ERC-8461 registry the lender reports its defaults and cures to. Fixed.
    function defaultRegistry() external view returns (address);

    /// @notice The registry's record of the loan's default, or 0 if the loan has not defaulted.
    function defaultRecordOf(uint256 loanId) external view returns (uint256 recordId);

    /// @notice What `settleDefault` would take to settle the loan now; 0 unless the loan is defaulted, not settled, and
    ///         its record is neither cured nor voided.
    function settlementDue(uint256 loanId) external view returns (uint256);

    /// @notice Pays a defaulted loan in full, from the caller, and records the cure. Anyone may call it, once per loan.
    function settleDefault(uint256 loanId, uint256 maxDue) external returns (uint256 paid);
}
