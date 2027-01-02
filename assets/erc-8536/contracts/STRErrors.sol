// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

// Call and mandate
error STR_ZeroAddress();
error STR_ZeroHash();
error STR_NotPublisher();          // mandate registration by someone other than the task's publisher
error STR_TaskMismatch();          // the task's live version or content hash differs from the reference
error STR_TaskCancelled();
error STR_UnknownMandate();
error STR_MandateNotHeld();        // the mandate names another recruiter, is revoked or has expired
error STR_MandateTaskMismatch();   // the mandate was registered for another task reference
error STR_UnknownCall();
error STR_NotRecruiter();
error STR_CallRetired();
error STR_CallLive();              // a round of the call is not CLOSED
error STR_NoRetireCause();         // anyone may retire a call only when the task is cancelled or the roster is gone
error STR_RequirementShape();

// Round
error STR_UnknownRound();
error STR_WrongRoundState();
error STR_WindowShape();
error STR_RoundLive();             // the call already has a round that is not CLOSED
error STR_NoRoles();
error STR_UnknownRole();
error STR_SelectorShape();         // MODULE selection with ROLLING intake, or a zero selector
error STR_BeforeDeadline();
error STR_AfterDeadline();

// Assent and screening
error STR_TermsMismatch();
error STR_ExpiryShape();
error STR_GroupShape();
error STR_AlreadyAssented();       // one standing assent per account and round
error STR_ScreenFailed();
error STR_NotScreened();           // selection on a DEFERRED or FAIL screen
error STR_SignatureExpired();
error STR_BadSignature();
error STR_NotRevocable();

// Selection
error STR_UnknownPlacement();
error STR_NotSelector();
error STR_WrongPlacementState();
error STR_SelectionShape();
error STR_PoolNotFrozen();
error STR_ModuleOrder();           // the module returned an id outside the pool or twice

// Delivery
error STR_NotDeliverable();
error STR_OfferExpired();
error STR_ConditionalOnly();       // a CONDITIONAL placement is delivered only inside a group
error STR_GroupUnmet();            // a group delivery does not satisfy every member's condition
error STR_GroupNotNew();           // a group member was not newly seated
error STR_NotSeated();             // the sink did not report an active seat after delivery
error STR_NoLapse();               // substitution needs a standing, uncured lapse on the predecessor
error STR_NotPredecessor();        // the predecessor placement is not a delivered seat of this call
error STR_Superseded();

// Receipt, duty and bond
error STR_NotDelivered();
error STR_NotObserver();
error STR_LapseOpen();
error STR_CureWindowOver();
error STR_NotAccount();
error STR_NoTermsOffer();          // a reaffirmation must accept exactly the terms the recruiter offered
error STR_StaleTermsVersion();     // an offer or an acceptance names a terms version that is not the current one
error STR_BondShape();
