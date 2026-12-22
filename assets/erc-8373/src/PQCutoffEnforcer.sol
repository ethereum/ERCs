// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

import {
    IPQKeyBindingConsumer,
    IPQAnchorRegistry,
    IPQCompanionVerifier,
    PQDecision,
    PQEvidence,
    PQReason,
    PQRule
} from "./IPQKeyBindingConsumer.sol";
import {TerminalRecord} from "./TerminalRecord.sol";

/// @title A reference ERC-8373 cutoff enforcer
/// @notice Implements the consumer half of the ERC-8373 verification procedure on-chain: read the
///         anchor time from the substrate, apply the cutoff, resolve the in-force binding from the
///         anchored chain, and delegate the companion check.
/// @dev    Reference implementation. Not audited, not gas-tuned, and deliberately readable rather
///         than clever, because its job is to pin the semantics of the rule.
contract PQCutoffEnforcer is IPQKeyBindingConsumer {
    struct Binding {
        bytes32 contentAddress;
        bytes32 predecessor; // bytes32(0) for the genesis binding
        bool anchored; // false when the substrate has no anchor for it
        uint64 anchorTime; // read from the substrate, never supplied
        uint64 activatedAt; // declared if given, else the binding's own anchor
        uint64 revokedAt; // 0 while live
        bool malformed; // activation precedes its own anchor, which cannot reopen the past
        bool holderDeclared; // the statement carries `holder_cutoff`
        uint64 holderCutoff; // its value; read only by the pq_key_binding.v2 profile
        bytes pqPubkey;
    }

    /// @notice What a terminal record's authority check established. A refuted record is never
    ///         stored: it is not in the terminal history and affects no decision.
    enum TerminalAuthority {
        Verified,
        Unverifiable,
        Refuted
    }

    enum TerminalKind {
        Owner,
        Incident,
        Unknown
    }

    /// @notice An `agent_terminal` record anchored here. Its anchor time is the block timestamp of
    ///         the transaction that recorded it, so the terminal history is this array.
    struct Terminal {
        bytes32 contentAddress;
        bytes32 authorityBinding;
        uint64 anchorTime;
        TerminalKind kind;
        TerminalAuthority authority;
        bytes signature; // kept so an unverifiable authority can be checked again
    }

    uint64 public immutable override cutoff;
    IPQAnchorRegistry public immutable override anchorRegistry;
    IPQCompanionVerifier public immutable companionVerifier;

    /// @notice The classical address whose transactions anchor this identity's bindings.
    address public immutable classicalAddress;

    /// @notice The registry the identity's subject names, or zero when it names none.
    /// @dev    With no registry the terminal history is empty by construction and no terminal record
    ///         can be issued. With one, this contract is where the identity's `agent_terminal`
    ///         records are anchored, so it is deployed on the registry's chain.
    address public immutable identityRegistry;

    /// @notice The identity's agent id in `identityRegistry`.
    uint256 public immutable agentId;

    Binding[] internal _chain;
    Terminal[] internal _terminal;
    mapping(bytes32 => uint256) private _indexPlusOne;

    /// @notice Whether a chain has been loaded at all.
    /// @dev    This is the fix for the defect the published case 12 exists to catch. Before it,
    ///         "the chain could not be fetched" and "the chain was fetched and resolves to
    ///         nothing" were the same zero-length array, so an unresolved dependency read as a
    ///         determinate refusal. They are opposite facts: one is unverifiable, the other is
    ///         refuted. False is the zero value, so a consumer that has loaded nothing says so.
    bool public chainLoaded;

    error NotAnchored(bytes32 contentAddress);
    error WrongAnchorer(address expected, address actual);
    error AlreadyRegistered(bytes32 contentAddress);
    error UnknownBinding(bytes32 contentAddress);
    error PredecessorNotInChain(bytes32 predecessor);
    error ChainIsTerminal();
    error RotationNotForward(uint64 predecessorAnchor, uint64 anchorTime);
    error NotChainTip(bytes32 predecessor);
    error NotClassicalAddress(address expected, address actual);
    error UnhandledReason(PQReason reason);
    error NoRegistry();
    error TerminalAuthorityNotTip(bytes32 tip, bytes32 named);
    error TerminalSignatureRefuted();
    error TerminalHistoryUnverifiable(uint64 anchorTime);
    error TerminalAuthorityUnverifiable();
    error TerminalSubtypeUnknown();
    error TerminalIncidentUnlifted();

    event TerminalRecorded(
        uint256 indexed index,
        bytes32 indexed recordContentAddress,
        bytes32 indexed authorityBinding,
        string subtype,
        uint64 anchorTime,
        TerminalAuthority authority
    );

    constructor(
        uint64 cutoff_,
        IPQAnchorRegistry anchorRegistry_,
        IPQCompanionVerifier companionVerifier_,
        address classicalAddress_,
        address identityRegistry_,
        uint256 agentId_
    ) {
        cutoff = cutoff_;
        anchorRegistry = anchorRegistry_;
        companionVerifier = companionVerifier_;
        classicalAddress = classicalAddress_;
        identityRegistry = identityRegistry_;
        agentId = agentId_;
    }

    // ── Chain construction ───────────────────────────────────────────────────

    /// @notice Admit an anchored binding into the chain.
    /// @dev    Everything here is checked against the substrate rather than taken from the caller.
    ///         The anchoring transaction is the classical proof-of-possession, so a binding whose
    ///         anchoring transaction came from any other address is not this identity's binding,
    ///         no matter who submits it here.
    ///
    ///         The PQ side of proof-of-possession (genesis self-signature, and the predecessor's
    ///         dual-signature on rotation) is not verifiable in the EVM today. It is delegated,
    ///         like the companion check, rather than silently assumed.
    function registerBinding(bytes32 contentAddress, bytes32 predecessor, bytes calldata pqPubkey) external {
        registerBindingWithActivation(contentAddress, predecessor, pqPubkey, false, 0);
    }

    /// @notice Admit a binding into the chain, optionally with a declared activation boundary.
    ///
    /// @param activationDeclared whether the chain states an activation at all. This is a separate
    ///        flag rather than a zero sentinel because zero is a meaningful declared value: the
    ///        published case 17 declares `activated_at: 0` against an anchor of 100, and that is
    ///        precisely the retroactive activation the malformed check exists to catch. A sentinel
    ///        would make the one case that matters look like an absent field.
    /// @param declaredActivation the binding's own activation instant when `activationDeclared`.
    ///        ERC-8373 puts the `in_force` interval at `B <= t < R` with `B` the
    ///        activation anchor, and a deployment may declare an activation later than the anchor
    ///        (a binding published now, governing from a scheduled boundary). Deriving it, which
    ///        this contract used to do unconditionally, makes that state unrepresentable and makes
    ///        the retroactive case below undetectable.
    ///
    /// @dev An un-anchored binding is admitted rather than rejected, and that is deliberate. The
    ///      old code reverted `NotAnchored`, which sounds strict and is actually weaker: a state
    ///      that cannot be entered cannot be reported, so the chain silently looked shorter than
    ///      it was and resolution answered from whatever remained. ERC-8373 wants an unreadable
    ///      anchor surfaced as `unverifiable` with a reason, not made invisible. Resolution skips
    ///      un-anchored bindings and reports `BindingAnchorUnavailable` when nothing anchored is
    ///      left, so this admits the binding without ever letting it govern.
    function registerBindingWithActivation(
        bytes32 contentAddress,
        bytes32 predecessor,
        bytes calldata pqPubkey,
        bool activationDeclared,
        uint64 declaredActivation
    ) public {
        registerBindingWithHolderDate(contentAddress, predecessor, pqPubkey, activationDeclared, declaredActivation, false, 0);
    }

    /// @notice Admit a binding that may declare `holder_cutoff`.
    /// @dev    The holder date is a statement member, so it is supplied with the binding and never
    ///         changed afterwards. This contract stores it and does not read it: under
    ///         `pq_key_binding.v1` it is opaque to enforcement. `PQCutoffEnforcerV2` reads it.
    function registerBindingWithHolderDate(
        bytes32 contentAddress,
        bytes32 predecessor,
        bytes calldata pqPubkey,
        bool activationDeclared,
        uint64 declaredActivation,
        bool holderDeclared,
        uint64 holderCutoff
    ) public {
        if (_indexPlusOne[contentAddress] != 0) revert AlreadyRegistered(contentAddress);

        uint64 anchorTime = anchorRegistry.anchorTimeOf(contentAddress);
        bool anchored = anchorTime != 0;

        // The anchoring transaction is the classical proof-of-possession, so a binding anchored by
        // any other address is not this identity's binding. With no anchor there is no such proof
        // to check, and the binding is admitted only so it can be reported as unverifiable.
        if (anchored) {
            address anchorer = anchorRegistry.anchoredBy(contentAddress);
            if (anchorer != classicalAddress) revert WrongAnchorer(classicalAddress, anchorer);
        } else if (msg.sender != classicalAddress) {
            // With no anchor there is no substrate fact to check, so the caller has to be the
            // identity itself. Leaving this open let anyone register an un-anchored binding for an
            // arbitrary content-address, and since `AlreadyRegistered` keys on the content-address
            // alone, a squatter could permanently block the real binding from ever entering the
            // chain. Content-addresses here are deterministic and observable before the anchoring
            // transaction lands, so that was reachable rather than theoretical.
            revert NotClassicalAddress(classicalAddress, msg.sender);
        }

        // Successor admission step 2: the terminal history must be complete through t_b, and no
        // record in it may have an authority that could not be checked.
        if (anchored && _chain.length != 0) _checkTerminalHistory(anchorTime);

        if (_chain.length != 0) {
            uint256 pi = _indexPlusOne[predecessor];
            if (pi == 0) revert PredecessorNotInChain(predecessor);
            // The chain is linear: a successor names the current tip. Naming an older binding would
            // fork the chain, and it would also let a successor be registered through an ancestor of
            // a terminal binding, since terminality is checked on the predecessor named here.
            if (pi != _chain.length) revert NotChainTip(predecessor);
            Binding storage p = _chain[pi - 1];
            // Rotation is forward-acting, so a successor cannot claim an earlier anchor than the
            // binding it replaces. Without this, a late-registered but early-anchored statement
            // could be inserted behind an existing one and change history. An un-anchored
            // predecessor has no time to be forward of.
            if (anchored && p.anchored && anchorTime <= p.anchorTime) {
                revert RotationNotForward(p.anchorTime, anchorTime);
            }
            // Step 6: the records anchored at or before this successor apply to it, whichever binding
            // they named. A verified terminal_owner admits no successor by any path.
            if (anchored && _terminalApplies(TerminalKind.Owner, anchorTime)) revert ChainIsTerminal();
            if (anchored && _terminalApplies(TerminalKind.Unknown, anchorTime)) revert TerminalSubtypeUnknown();
            // An unlifted incident admits a successor only through a fleet recovery (step 7), which
            // this consumer does not implement, so it never lifts.
            if (anchored && _terminalApplies(TerminalKind.Incident, anchorTime)) revert TerminalIncidentUnlifted();
        }

        // ERC-8373: activation is inclusive and the interval is half-open, so a binding governs
        // from its own anchor rather than from creation. An activation BEFORE that anchor would
        // reopen the past, which anchoring exists to prevent, so it is recorded as malformed
        // rather than clamped. Clamping would silently produce a plausible answer to a question
        // the chain is not entitled to answer.
        uint64 activatedAt = activationDeclared ? declaredActivation : anchorTime;
        bool malformed = anchored && activationDeclared && declaredActivation < anchorTime;

        // Rotation is forward-acting in activation too. A successor that activates before its anchored
        // predecessor would make the governing binding depend on ordering rather than on the chain,
        // so the chain is recorded as malformed, the same way as an activation before its own anchor.
        if (anchored && _chain.length != 0) {
            Binding storage tip = _chain[_chain.length - 1];
            if (tip.anchored && activatedAt < tip.activatedAt) malformed = true;
        }

        _chain.push(
            Binding({
                contentAddress: contentAddress,
                predecessor: predecessor,
                anchored: anchored,
                anchorTime: anchorTime,
                activatedAt: activatedAt,
                revokedAt: 0,
                malformed: malformed,
                holderDeclared: holderDeclared,
                holderCutoff: holderCutoff,
                pqPubkey: pqPubkey
            })
        );
        _indexPlusOne[contentAddress] = _chain.length;
        chainLoaded = true;
    }

    /// @notice Record that the chain was fetched and this identity has no bindings.
    /// @dev    Distinct from never having loaded one. `bindings: []` is a determinate answer and
    ///         refuses; an unloaded chain establishes nothing and is unverifiable.
    function declareChainEmpty() external {
        // Owner-only. It cannot force an admission, but left open it let an outsider flip an
        // identity's evidence from Unverifiable to Refuted before the owner had loaded anything,
        // which is precisely the distinction this contract exists to keep honest.
        if (msg.sender != classicalAddress) revert NotClassicalAddress(classicalAddress, msg.sender);
        chainLoaded = true;
    }

    /// @notice Record an anchored revocation.
    /// @dev    Authority ends at the revocation record's own anchor time, never at a self-declared
    ///         time and never retroactively.
    function revokeBinding(bytes32 contentAddress, bytes32 revocationRecord) external {
        uint256 i = _indexPlusOne[contentAddress];
        if (i == 0) revert UnknownBinding(contentAddress);

        uint64 revokedAt = anchorRegistry.anchorTimeOf(revocationRecord);
        if (revokedAt == 0) revert NotAnchored(revocationRecord);

        address anchorer = anchorRegistry.anchoredBy(revocationRecord);
        if (anchorer != classicalAddress) revert WrongAnchorer(classicalAddress, anchorer);

        // R is the EARLIEST authenticated revocation. A later revocation of the same binding cannot
        // reopen an interval an earlier one already closed.
        Binding storage b = _chain[i - 1];
        if (b.revokedAt == 0 || revokedAt < b.revokedAt) b.revokedAt = revokedAt;
    }

    /// @notice Anchor an `agent_terminal` record for this identity.
    /// @dev    ERC-8373, Signer of a terminal record: a `terminal_owner` MUST carry a valid signature
    ///         by the PQ key of the identity's tip at the record's position, so a classical key alone
    ///         cannot retire the identity. A `terminal_incident` may be classical-only only where an
    ///         independently established fleet recovery route covers the identity; this consumer has
    ///         no fleet recovery, so every record here carries the tip's PQ signature. A subtype this
    ///         ERC does not define is held to the same route.
    ///
    ///         The record is anchored by this transaction: its position is this log and its anchor
    ///         time is this block's timestamp. The sender must be the identity's owner at that
    ///         position, which in this contract is always `classicalAddress`.
    ///
    ///         The enforcer builds the record from its members and recomputes its content-address,
    ///         and the signature is checked over `SHA-256("erc8373.agent_terminal.v1" || 0x00 || C)`
    ///         under the tip's `pq_pubkey`, never over C alone. A signature that fails is refuted and
    ///         the call reverts, so a refuted record holds nothing. A verifier that cannot answer
    ///         leaves the authority unverifiable, and the record is kept with that result.
    /// @param authorityBinding the content-address of the identity's tip, which must be the tip now
    /// @param subtype `terminal_owner`, `terminal_incident`, or another subtype
    /// @param signature the tip's PQ signature over the terminal message
    function recordTerminal(bytes32 authorityBinding, string calldata subtype, bytes calldata signature)
        external
        returns (uint256 index)
    {
        if (identityRegistry == address(0)) revert NoRegistry();
        if (msg.sender != classicalAddress) revert NotClassicalAddress(classicalAddress, msg.sender);

        uint64 now_ = uint64(block.timestamp);
        (bool hasTip, uint256 tipIndex) = _tipAt(now_);
        bytes32 tip = hasTip ? _chain[tipIndex].contentAddress : bytes32(0);
        if (!hasTip || tip != authorityBinding) revert TerminalAuthorityNotTip(tip, authorityBinding);

        bytes32 ca = TerminalRecord.contentAddress(identityRegistry, agentId, subtype, authorityBinding);
        TerminalAuthority authority = _checkTerminalSignature(ca, tipIndex, signature);
        if (authority == TerminalAuthority.Refuted) revert TerminalSignatureRefuted();

        index = _terminal.length;
        _terminal.push(
            Terminal({
                contentAddress: ca,
                authorityBinding: authorityBinding,
                anchorTime: now_,
                kind: _kindOf(subtype),
                authority: authority,
                signature: signature
            })
        );
        emit TerminalRecorded(index, ca, authorityBinding, subtype, now_, authority);
    }

    /// @notice Check an unverifiable record's signature again, once the verifier can answer.
    /// @dev    Its anchor and its signer are unchanged, so only the signature is judged again. A
    ///         record that now verifies counts from its own anchor time; one that fails is refuted
    ///         and leaves the history. Anyone may call this: it reads evidence, it adds none.
    function recheckTerminal(uint256 i) external returns (TerminalAuthority authority) {
        Terminal storage r = _terminal[i];
        if (r.authority != TerminalAuthority.Unverifiable) return r.authority;
        authority = _checkTerminalSignature(r.contentAddress, _indexPlusOne[r.authorityBinding] - 1, r.signature);
        r.authority = authority;
    }

    /// @notice The message a terminal record with these members is signed over.
    function terminalMessage(string calldata subtype, bytes32 authorityBinding) external view returns (bytes32) {
        return TerminalRecord.message(TerminalRecord.contentAddress(identityRegistry, agentId, subtype, authorityBinding));
    }

    function terminalCount() external view returns (uint256) {
        return _terminal.length;
    }

    function terminalAt(uint256 i)
        external
        view
        returns (bytes32 contentAddress, bytes32 authorityBinding, uint64 anchorTime, TerminalKind kind, TerminalAuthority authority)
    {
        Terminal storage r = _terminal[i];
        return (r.contentAddress, r.authorityBinding, r.anchorTime, r.kind, r.authority);
    }

    /// @dev A record that carries a signature is judged by it alone, so an empty signature is not a
    ///      fallback to the classical route: it is a missing signature, and refuted.
    function _checkTerminalSignature(bytes32 recordContentAddress, uint256 tipIndex, bytes memory signature)
        internal
        view
        returns (TerminalAuthority)
    {
        if (signature.length == 0) return TerminalAuthority.Refuted;
        bytes32 m = TerminalRecord.message(recordContentAddress);
        try companionVerifier.verifyCompanion(m, _chain[tipIndex].pqPubkey, signature) returns (bool ok) {
            return ok ? TerminalAuthority.Verified : TerminalAuthority.Refuted;
        } catch {
            return TerminalAuthority.Unverifiable;
        }
    }

    /// @dev The identity's tip at a position: the last anchored binding of the chain anchored at or
    ///      before it. An un-anchored binding has no position to be the tip at.
    function _tipAt(uint64 time) internal view returns (bool found, uint256 index) {
        for (uint256 i = _chain.length; i > 0; i--) {
            Binding storage b = _chain[i - 1];
            if (b.anchored && b.anchorTime <= time) return (true, i - 1);
        }
    }

    function _kindOf(string calldata subtype) internal pure returns (TerminalKind) {
        bytes32 h = keccak256(bytes(subtype));
        if (h == keccak256("terminal_owner")) return TerminalKind.Owner;
        if (h == keccak256("terminal_incident")) return TerminalKind.Incident;
        return TerminalKind.Unknown;
    }

    /// @dev Admission step 2. The history is complete for `t` when `t` is strictly before this
    ///      block's timestamp: every record for this identity is anchored here, and a later
    ///      transaction in this block, which shares its timestamp, could still add one at `t`.
    ///      With no registry the history is empty by construction and this is not called.
    function _checkTerminalHistory(uint64 t) internal view {
        if (identityRegistry == address(0)) return;
        if (t >= block.timestamp) revert TerminalHistoryUnverifiable(t);
        for (uint256 i = 0; i < _terminal.length; i++) {
            if (_terminal[i].authority == TerminalAuthority.Unverifiable) revert TerminalAuthorityUnverifiable();
        }
    }

    /// @dev Whether a verified record of `kind` is anchored at or before `time`. Ties apply.
    function _terminalApplies(TerminalKind kind, uint64 time) internal view returns (bool) {
        for (uint256 i = 0; i < _terminal.length; i++) {
            Terminal storage r = _terminal[i];
            if (r.kind == kind && r.authority == TerminalAuthority.Verified && r.anchorTime <= time) return true;
        }
        return false;
    }

    // ── Resolution ───────────────────────────────────────────────────────────

    /// @inheritdoc IPQKeyBindingConsumer
    /// @dev The in-force binding at an instant is the latest one ACTIVE at or before it that has
    ///      not been revoked by then.
    ///
    ///      Two cases the reason string must not merge, which is the defect the published v0
    ///      vectors carry:
    ///
    ///      - **pre-baseline**, anchored before the first binding was registered. Innocent back
    ///        catalogue. The baseline activates at 0 and governs from creation, so this resolves
    ///        rather than falling through, and the cutoff then admits it classical-only.
    ///      - **post-revocation**, anchored after a binding's authority was deliberately ended.
    ///        A revocation is a trust-ending act and its signal is stronger than the consumer's
    ///        cutoff, so this resolves to nothing and is refused even before the cutoff.
    ///
    ///      Authority never reverts to a predecessor. That would resurrect something the owner
    ///      retired.
    function inForceBindingAt(uint64 anchorTime) public view override returns (bytes32) {
        (bytes32 binding,) = _resolveAt(anchorTime);
        return binding;
    }

    /// @notice Resolution with the identity's terminal records applied (ERC-8373, Terminal records in
    ///         resolution), for an artifact anchored at `t`.
    /// @dev    The ordinary state comes first. A chain that could not be established stays
    ///         unverifiable: there is no state to apply the records to. Otherwise, over the records
    ///         anchored at or before `t` (ties apply), in this order: an unverifiable authority makes
    ///         the artifact unverifiable; a verified `terminal_owner` ends authority for good; a
    ///         verified record of another subtype makes it unverifiable; a verified
    ///         `terminal_incident` ends authority, and this consumer never lifts one. Rule 5 (held
    ///         rotations) never arises here, because ownership is fixed at deployment.
    function _resolveAt(uint64 t) internal view returns (bytes32 binding, PQReason reason) {
        (binding, reason) = _resolve(t);
        if (
            reason == PQReason.ChainUnavailable || reason == PQReason.ChainMalformed
                || reason == PQReason.BindingAnchorUnavailable
        ) return (binding, reason);
        (bool decides, PQReason terminal) = _terminalAt(t);
        if (decides) return (bytes32(0), terminal);
    }

    function _terminalAt(uint64 t) internal view returns (bool decides, PQReason reason) {
        if (identityRegistry == address(0)) return (false, reason);
        // Complete only strictly before this block's timestamp, as at admission.
        if (t >= block.timestamp) return (true, PQReason.TerminalHistoryUnverifiable);
        bool unverifiable;
        bool owner;
        bool unknown;
        bool incident;
        for (uint256 i = 0; i < _terminal.length; i++) {
            Terminal storage r = _terminal[i];
            if (r.anchorTime > t || r.authority == TerminalAuthority.Refuted) continue;
            if (r.authority == TerminalAuthority.Unverifiable) unverifiable = true;
            else if (r.kind == TerminalKind.Owner) owner = true;
            else if (r.kind == TerminalKind.Unknown) unknown = true;
            else incident = true;
        }
        if (unverifiable) return (true, PQReason.TerminalAuthorityUnverifiable);
        if (owner) return (true, PQReason.TerminalAuthorityEnded);
        if (unknown) return (true, PQReason.TerminalSubtypeUnknown);
        if (incident) return (true, PQReason.TerminalAuthorityEnded);
        return (false, reason);
    }

    /// @notice Resolve the chain at an instant, returning both the binding and why.
    /// @dev    The reason is not decoration. ERC-8373 forbids collapsing `pre_baseline` and ended
    ///         authority into one answer, and they differ in outcome, not only in wording: the
    ///         first admits the back catalogue and the second refuses it even before the cutoff.
    ///         Returning bytes32(0) for both, which this contract used to do, is exactly that
    ///         collapse.
    function _resolve(uint64 anchorTime) internal view virtual returns (bytes32 binding, PQReason reason) {
        if (!chainLoaded) return (bytes32(0), PQReason.ChainUnavailable);
        if (_chain.length == 0) return (bytes32(0), PQReason.NoBindingsInChain);

        uint256 anchoredCount;
        uint64 earliestActivation = type(uint64).max;

        for (uint256 i = 0; i < _chain.length; i++) {
            Binding storage b = _chain[i];
            if (b.malformed) return (bytes32(0), PQReason.ChainMalformed);
            // An un-anchored binding has no provable time, so it cannot govern anything. It is
            // skipped rather than treated as absent, because whether ANY anchored binding remains
            // is what separates "unreadable anchor" from "no bindings at all".
            if (!b.anchored) continue;
            // A binding revoked before its own activation boundary (R < B) is malformed too, from the
            // later of R and the binding's own anchor on (a revocation anchored before its target
            // cannot reach back past the target). The in-force states assume R >= B: with R < B an artifact in [R, B) would be
            // pre-baseline and admitted classical-only after the owner revoked the key. An artifact
            // anchored before R resolves as if the revocation did not exist, so revoking a scheduled
            // successor cannot void the predecessor's history. R == B is allowed, an empty in-force
            // interval. Checked here rather than at revocation, so the order in which the binding and
            // its revocations arrive does not matter.
            if (b.revokedAt != 0 && b.revokedAt <= anchorTime && b.anchorTime <= anchorTime && b.revokedAt < b.activatedAt) {
                return (bytes32(0), PQReason.ChainMalformed);
            }
            anchoredCount++;
            if (b.activatedAt < earliestActivation) earliestActivation = b.activatedAt;
        }

        if (anchoredCount == 0) return (bytes32(0), PQReason.BindingAnchorUnavailable);
        if (anchorTime < earliestActivation) return (bytes32(0), PQReason.PreBaseline);

        // Latest binding active at or before the instant, walking back so a rotation wins over the
        // binding it replaces. Authority never reverts to a predecessor.
        for (uint256 i = _chain.length; i > 0; i--) {
            Binding storage b = _chain[i - 1];
            if (!b.anchored) continue;
            if (b.activatedAt > anchorTime) continue;
            // Revocation is inclusive on the revoked side: at t == R authority has already ended.
            if (b.revokedAt != 0 && b.revokedAt <= anchorTime) {
                return (bytes32(0), PQReason.NoInForceBinding);
            }
            return (b.contentAddress, PQReason.ResolvedAtAnchorTime);
        }

        return (bytes32(0), PQReason.NoInForceBinding);
    }

    function pqPubkeyOf(bytes32 contentAddress) public view returns (bytes memory) {
        uint256 i = _indexPlusOne[contentAddress];
        if (i == 0) revert UnknownBinding(contentAddress);
        return _chain[i - 1].pqPubkey;
    }

    function chainLength() external view returns (uint256) {
        return _chain.length;
    }

    // ── The rule ─────────────────────────────────────────────────────────────

    /// @inheritdoc IPQKeyBindingConsumer
    function verifyArtifact(bytes32 artifactContentAddress, bytes calldata companion)
        public
        view
        override
        returns (PQDecision, PQEvidence, PQReason, PQRule)
    {
        // A registry that reverts has not answered, so the artifact is unverifiable rather than the
        // call failing. A revert that escaped here would leave the caller without a verdict at all.
        uint64 anchorTime;
        try anchorRegistry.anchorTimeOf(artifactContentAddress) returns (uint64 t) {
            anchorTime = t;
        } catch {
            return (PQDecision.Refuse, PQEvidence.Unverifiable, PQReason.AnchorUnavailable, PQRule.AnchorUnavailable);
        }

        // An artifact whose anchor cannot be read is refused, but the evidence says we could not
        // tell rather than that it was bad. Merging those would let an indexing gap read as a
        // policy decision.
        if (anchorTime == 0) {
            return (
                PQDecision.Refuse,
                PQEvidence.Unverifiable,
                PQReason.AnchorUnavailable,
                PQRule.AnchorUnavailable
            );
        }

        // Resolution runs BEFORE the cutoff. A revocation ends authority at its anchor time and
        // that signal outranks the consumer's cutoff, so a post-revocation artifact is refused
        // even when it falls on the classical-only side.
        (bytes32 binding, PQReason reason) = _resolveAt(anchorTime);
        uint64 cEff = _effectiveCutoff(anchorTime);

        if (binding == bytes32(0)) {
            // Only the back catalogue is admitted, and only before the cutoff. The other four
            // refuse, two of them determinately and two because nothing could be established.
            if (reason == PQReason.PreBaseline) {
                return anchorTime < cEff
                    ? (PQDecision.Admit, PQEvidence.Verified, reason, PQRule.PreBaselineLegacyAdmit)
                    : (PQDecision.Refuse, PQEvidence.Refuted, reason, PQRule.PostCutoffNoValidCompanion);
            }
            if (reason == PQReason.NoInForceBinding) {
                return (PQDecision.Refuse, PQEvidence.Refuted, reason, PQRule.NoInForceBinding);
            }
            if (reason == PQReason.NoBindingsInChain) {
                return (PQDecision.Refuse, PQEvidence.Refuted, reason, PQRule.NoBindingsInChain);
            }
            if (reason == PQReason.ChainMalformed) {
                return (PQDecision.Refuse, PQEvidence.Unverifiable, reason, PQRule.ChainMalformed);
            }
            if (reason == PQReason.ChainUnavailable) {
                return (PQDecision.Refuse, PQEvidence.Unverifiable, reason, PQRule.ChainUnavailable);
            }
            if (reason == PQReason.BindingAnchorUnavailable) {
                return (PQDecision.Refuse, PQEvidence.Unverifiable, reason, PQRule.BindingAnchorUnavailable);
            }
            // Authority ended by a terminal record: authority_revoked, refused even before the cutoff.
            if (reason == PQReason.TerminalAuthorityEnded) {
                return (PQDecision.Refuse, PQEvidence.Refuted, reason, PQRule.TerminalAuthorityEnded);
            }
            if (reason == PQReason.TerminalHistoryUnverifiable) {
                return (PQDecision.Refuse, PQEvidence.Unverifiable, reason, PQRule.TerminalHistoryUnverifiable);
            }
            if (reason == PQReason.TerminalAuthorityUnverifiable) {
                return (PQDecision.Refuse, PQEvidence.Unverifiable, reason, PQRule.TerminalAuthorityUnverifiable);
            }
            if (reason == PQReason.TerminalSubtypeUnknown) {
                return (PQDecision.Refuse, PQEvidence.Unverifiable, reason, PQRule.TerminalSubtypeUnknown);
            }
            // Every reason reachable here is named above, so this is unreachable today. It reverts
            // rather than returning, because the previous version ended in an implicit else and
            // chain_unavailable fell through it to be reported as binding_anchor_unavailable. A
            // reason added later must break loudly instead of being relabelled.
            revert UnhandledReason(reason);
        }

        // "proven anchored before the consumer's cutoff". Strictly before.
        if (anchorTime < cEff) {
            return (PQDecision.Admit, PQEvidence.Verified, reason, PQRule.AnchoredBeforeCutoff);
        }

        if (companion.length == 0) {
            return (PQDecision.Refuse, PQEvidence.Refuted, reason, PQRule.PostCutoffNoValidCompanion);
        }

        bytes memory pqPubkey = _chain[_indexPlusOne[binding] - 1].pqPubkey;

        // A verifier that cannot answer leaves the artifact unchecked. The gate still closes, but
        // the evidence records that nothing was refuted, only that nothing was established.
        try companionVerifier.verifyCompanion(artifactContentAddress, pqPubkey, companion) returns (bool ok) {
            return ok
                ? (PQDecision.Admit, PQEvidence.Verified, reason, PQRule.ValidPqCompanion)
                : (PQDecision.Refuse, PQEvidence.Refuted, reason, PQRule.PostCutoffNoValidCompanion);
        } catch {
            return (
                PQDecision.Refuse, PQEvidence.Unverifiable, reason, PQRule.PostCutoffCompanionUnchecked
            );
        }
    }

    /// @notice Verify and emit, so a refusal leaves a trace rather than vanishing.
    function settleArtifact(bytes32 artifactContentAddress, bytes calldata companion)
        external
        returns (PQDecision decision, PQEvidence evidence, PQReason reason, PQRule rule)
    {
        (decision, evidence, reason, rule) = verifyArtifact(artifactContentAddress, companion);
        uint64 anchorTime = anchorRegistry.anchorTimeOf(artifactContentAddress);
        emit ArtifactSettled(
            artifactContentAddress, inForceBindingAt(anchorTime), decision, evidence, reason, rule, anchorTime
        );
    }

    // ── Profile ──────────────────────────────────────────────────────────────

    /// @notice The enforcement profile this consumer applies, fixed by its deployment.
    function profile() public pure virtual returns (string memory) {
        return "pq_key_binding.v1";
    }

    /// @notice The cutoff this consumer applies to an artifact anchored at `anchorTime`.
    /// @dev    Under `pq_key_binding.v1` it is `cutoff` for every artifact.
    function effectiveCutoffAt(uint64 anchorTime) external view returns (uint64) {
        return _effectiveCutoff(anchorTime);
    }

    function _effectiveCutoff(uint64) internal view virtual returns (uint64) {
        return cutoff;
    }

    // ── ERC-165 ──────────────────────────────────────────────────────────────

    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == type(IPQKeyBindingConsumer).interfaceId || interfaceId == 0x01ffc9a7;
    }
}
