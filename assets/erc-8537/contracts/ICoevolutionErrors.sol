// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.28;

/// @title Agent Coevolution reference registry: custom errors
/// @notice Errors raised by the reference registry and its modules. Not part of the
///         normative interface; listed in the vectors file with their selectors.
interface ICoevolutionErrors {
    error AC_UnknownSession();
    error AC_UnknownCandidate();
    error AC_UnknownStatement();
    error AC_SessionNotOpen();
    error AC_NotAuthorised(uint32 required);
    error AC_InvalidConfig();
    error AC_InvalidDerivation();
    error AC_InvalidParent(uint256 index);
    error AC_InvalidInfluence(uint256 index);
    error AC_InvalidCode();
    error AC_WrongSession();
    error AC_WrongKind();
    error AC_NotAuthor();
    error AC_AuthorMayNotSelect();
    error AC_ConditionsRequired();
    error AC_BlindRoundActive();
    error AC_CommitWindowClosed();
    error AC_RevealWindowClosed();
    error AC_AlreadyCommitted();
    error AC_NothingToReveal();
    error AC_CommitmentMismatch();
    error AC_RevealsPending();
    error AC_RoundLimit();
    error AC_IntakeClosed();
    error AC_IntakeOpen();
    error AC_IntakeTooEarly(uint48 earliest);
    error AC_NotInScope();
    error AC_CarryNotAllowed();
    error AC_NotSelector();
    error AC_NothingSelected();
    error AC_AlreadyClosed();
    error AC_UnknownFunction(bytes4 selector);
    error AC_NoModuleCode();
}
