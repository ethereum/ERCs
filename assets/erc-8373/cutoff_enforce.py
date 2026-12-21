#!/usr/bin/env python3
# SPDX-License-Identifier: CC0-1.0
"""pq_key_binding.v1 — cutoff enforcement (Python reference).

A faithful port of the live gateway enforcer (trustless-ai/vertice-gateway src/lib/pqCutoff.ts),
which is itself the operative side of this profile. v1 over v0 changes exactly two things, both to
STOP the back catalogue being retroactively invalidated:

  1. PRE-BASELINE LEGACY ADMIT (admitted, NOT governed). An artifact anchored before the consumer
     cutoff AND before the baseline's
     EFFECTIVE ACTIVATION BOUNDARY B (its anchor, or a later activated_at — see activation_of) is not
     governed by any binding — no binding was in force at that instant — but it is ADMITTED classical-
     only rather than refused: it claims no PQ companion, so nothing asserts protection it lacks (whether
     the artifact's classical signature holds is an input precondition, not checked here). The result is
     distinct: resolved=null, resolution_reason=pre_baseline, decision=ADMIT. The baseline governs only
     from B — no binding claims retroactive authority. This turns v0's "anchored before any binding
     existed -> REJECT" (which retro-invalidated the oldest back catalogue) into an admit that never
     manufactures governance.
     Fail-closed, four distinct ways: an UNAVAILABLE chain (bindings is None) is unverifiable; a
     RESOLVED-EMPTY chain (zero bindings) is a determinate refuse (no baseline to be "before"); a
     MALFORMED binding (activated_at before its own anchor) is unverifiable; and an UNANCHORED binding
     (binding_anchor_time None — a derived key with no immutable anchor) has no reproducible boundary and
     cannot govern (unverifiable/binding_anchor_unavailable when no binding is anchored — derivability is
     not anchored authority). pre_baseline is emitted ONLY after the chain resolves non-empty, well-formed,
     and against an ANCHORED binding whose B is known — never silently.

  2. TRI-STATE EVIDENCE. The verdict carries evidence in {verified, refuted, unverifiable}; the
     boolean decision (ADMIT/REJECT) is a DERIVED projection of it (project()). "checked and failed"
     (refuted) and "never checked" (unverifiable) are different facts with different next actions and
     no longer collapse into one REJECT. unverifiable carries a required reason.

What v1 deliberately does NOT change: a REVOCATION still ends a binding's authority at its
revocation anchor time. A post-revocation artifact resolves to no-in-force-binding and is REFUTED
even pre-cutoff — a revocation is a deliberate trust-ending signal, distinct from an innocent
pre-baseline artifact. That distinction is the whole point; v0 hid both behind one reason string.

Run:  python3 cutoff_enforce.py [cutoff-vectors.json]   -> exit 0 all cases reproduce, 1 otherwise.
"""
import sys, json, os


def activation_of(bindings, b):
    """A binding's EFFECTIVE ACTIVATION BOUNDARY B: the time its authority begins to GOVERN. That is its
    own anchor time, OR a LATER activated_at — delayed activation / pre-registration ahead of a flag day,
    the migration shape §states describes — clamped to >= binding_anchor_time so authority can never begin
    before the binding was anchored. B is the ONE boundary the whole profile turns on, defined once here:
      • pre_baseline  = artifact anchored before B  (this binding did not yet govern — whether that is
                        before its anchor, or in the dormant gap between a delayed binding's anchor and
                        its activated_at); admitted classical-only, NOT governed.
      • in_force      = B <= t < R; governance begins at B, inclusive.
    No binding reaches back before its own anchor. (Corrected from baseline-governs-from-0, which
    manufactured retroactive authority §states forbids: pre_baseline is "anchored before any binding
    governed it" — governed, i.e. before B, not merely before it existed.)"""
    # Clamp to >= binding_anchor_time HERE so this function can never, in isolation, hand back a
    # sub-anchor activation — the exact bypass a bare `return activated_at` would leave open (an
    # activated_at=0 baseline governing an artifact anchored before it existed). A chain that even
    # CONTAINS an activated_at < binding_anchor_time is additionally rejected as malformed in admit()
    # before resolution runs; this clamp is defense-in-depth at the resolution site.
    if isinstance(b.get("activated_at"), int):
        return max(b["activated_at"], b["binding_anchor_time"])
    return b["binding_anchor_time"]


def resolve_in_force(bindings, at_time):
    """Which binding governs an artifact anchored at at_time. The chain is linear, in list order: the
    governing binding is the LATEST anchored binding in the chain whose activation boundary B <= at_time.
    If that binding is revoked at or before at_time, authority has ended and nothing governs: there is
    NO fallback to a predecessor, because a rotation retires its predecessor permanently. (The previous
    version skipped revoked bindings before choosing, so a revoked successor handed authority back to
    the binding it replaced.) Returns (binding | None, reason)."""
    latest = None
    for b in bindings:
        if b.get("binding_anchor_time") is None:
            continue                                     # anchor UNAVAILABLE — no reproducible B, cannot govern
        if activation_of(bindings, b) <= at_time:
            latest = b                                   # later in the chain supersedes earlier
    if latest is None:
        return None, "no_in_force_binding"
    rev = latest.get("revoked_at")
    if rev is not None and at_time >= rev:
        return None, "no_in_force_binding"               # revocation slot — authority ended, no fallback
    return latest, "resolved_at_anchor_time"


def apply_revocations(bindings, revocations):
    if bindings is None:                                  # unavailable chain stays unavailable
        return None
    if not revocations:
        return bindings
    # R is the EARLIEST authenticated revocation of a binding, whatever its source: a revocation
    # already embedded on the binding (revoked_at) counts alongside the listed ones, so a later
    # revocation can never reopen an interval an earlier one closed.
    earliest = {b["content_address"]: b["revoked_at"] for b in bindings
                if b.get("content_address") is not None and b.get("revoked_at") is not None}
    for r in revocations:
        cc, t = r["revokes_content_address"], r["revocation_anchor_time"]
        if cc not in earliest or t < earliest[cc]:
            earliest[cc] = t
    return [({**b, "revoked_at": earliest[b["content_address"]]}
             if b.get("content_address") in earliest else b) for b in bindings]


def project(evidence):
    """Fail-closed: only 'verified' admits. The projection is deliberately lossy — evidence travels
    beside the decision, it is not reconstructable from it."""
    return "ADMIT" if evidence == "verified" else "REJECT"


def admit(bindings, consumer_cutoff, artifact):
    at = artifact["anchor_time"]
    # UNPROVEN ARTIFACT ANCHOR. Every rule below is temporal, and anchor_time means nothing unless the
    # anchor is proven. Without that proof no state is resolved and no cutoff applies: unverifiable,
    # never verified. Checked first, as PQCutoffEnforcer.sol does (anchorTime == 0).
    if artifact.get("anchored") is not True:
        return {"resolved": None, "resolved_pq_pubkey": None, "resolution_reason": "anchor_unavailable",
                "evidence": "unverifiable", "unverifiable_reason": "anchor_status_unknown",
                "decision": project("unverifiable"), "rule": "anchor_unavailable"}
    # Fail-closed DEPENDENCY FAILURE: the chain could not be resolved (bindings is None / unavailable).
    # UNVERIFIABLE — never a silent admit. Distinct from a chain that resolved and is legitimately empty.
    if bindings is None:
        return {"resolved": None, "resolved_pq_pubkey": None, "resolution_reason": "chain_unavailable",
                "evidence": "unverifiable", "unverifiable_reason": "chain_dependency_unresolved",
                "decision": project("unverifiable"), "rule": "chain_unavailable"}
    # RESOLVED-EMPTY: the chain read successfully and the agent has zero bindings. Determinate — no binding
    # governs, and with no baseline there is nothing for `at` to be "before", so this is NOT pre_baseline.
    # A successfully-read fact, hence refuted (not unverifiable). Kept separate from the unavailable case.
    if len(bindings) == 0:
        return {"resolved": None, "resolved_pq_pubkey": None, "resolution_reason": "no_bindings_in_chain",
                "evidence": "refuted", "decision": project("refuted"), "rule": "no_bindings_in_chain"}
    # MALFORMED chain: a binding's authority may begin at its anchor or LATER (activated_at), never before.
    # An activated_at BEFORE binding_anchor_time would let an optional field reopen the retroactive-authority
    # path §states forbids (an activated_at=0 baseline governing an artifact anchored before it existed), so
    # it is rejected fail-closed. activated_at may only DELAY the effective boundary, never advance it.
    if any(isinstance(b.get("activated_at"), int) and b.get("binding_anchor_time") is not None
           and b["activated_at"] < b["binding_anchor_time"] for b in bindings):
        return {"resolved": None, "resolved_pq_pubkey": None, "resolution_reason": "chain_malformed",
                "evidence": "unverifiable", "unverifiable_reason": "activation_before_anchor",
                "decision": project("unverifiable"), "rule": "chain_malformed"}
    # MALFORMED chain, second shape: a successor whose activation boundary is EARLIER than its anchored
    # predecessor's. Rotation is forward-acting in activation as well as in anchor time; otherwise which
    # binding governs depends on how the list happens to be ordered, not on the chain.
    # Anchor time must move forward too, strictly, as PQCutoffEnforcer.sol enforces at registration
    # (RotationNotForward): otherwise the same bindings listed in another order would be a different,
    # equally acceptable chain.
    prev_b = prev_anchor = None
    for b in bindings:
        if b.get("binding_anchor_time") is None:
            continue
        cur = activation_of(bindings, b)
        bad = None
        if prev_anchor is not None and b["binding_anchor_time"] <= prev_anchor:
            bad = "anchor_not_forward"
        elif prev_b is not None and cur < prev_b:
            bad = "activation_not_forward"
        if bad:
            return {"resolved": None, "resolved_pq_pubkey": None, "resolution_reason": "chain_malformed",
                    "evidence": "unverifiable", "unverifiable_reason": bad,
                    "decision": project("unverifiable"), "rule": "chain_malformed"}
        prev_b, prev_anchor = cur, b["binding_anchor_time"]
    # MALFORMED chain, third shape: a binding revoked before its own activation boundary (R < B).
    # The in-force states assume R >= B. With R < B an artifact in [R, B) would be both pre_baseline
    # (t < B) and authority_revoked (t >= R), and pre_baseline would admit it classical-only after the
    # owner had revoked the key. The malformation exists only once both the revocation and its target
    # are anchored, so it reaches artifacts anchored at or after max(R, target anchor); an earlier
    # artifact resolves as if the revocation did not exist (a revocation never changes an earlier
    # result, and a revocation anchored before its target cannot reach back past the target). Otherwise a scheduled successor revoked
    # before activation, which its own key may authorize, would void the predecessor's whole history.
    # R == B is allowed: the binding has an empty in-force interval.
    if any(b.get("binding_anchor_time") is not None and b.get("revoked_at") is not None
           and b["revoked_at"] <= at and b["binding_anchor_time"] <= at
           and b["revoked_at"] < activation_of(bindings, b) for b in bindings):
        return {"resolved": None, "resolved_pq_pubkey": None, "resolution_reason": "chain_malformed",
                "evidence": "unverifiable", "unverifiable_reason": "revocation_before_activation",
                "decision": project("unverifiable"), "rule": "chain_malformed"}
    resolved, reason = resolve_in_force(bindings, at)
    if resolved is None:
        # Chain resolved and non-empty; nothing ANCHORED governs at `at`. First the fail-closed cause
        # Pavlo's rule names: a binding whose anchor is UNAVAILABLE (binding_anchor_time is None) has no
        # reproducible activation boundary B — key derivability is NOT anchored authority. If NO binding
        # in the chain carries an immutable anchor, there is no B to resolve against at all → unverifiable,
        # never a from-always admit. (Distinct from chain_unavailable, which is the chain itself missing.)
        anchored = [b for b in bindings if b.get("binding_anchor_time") is not None]
        if not anchored:
            return {"resolved": None, "resolved_pq_pubkey": None, "resolution_reason": "binding_anchor_unavailable",
                    "evidence": "unverifiable", "unverifiable_reason": "binding_anchor_unavailable",
                    "decision": project("unverifiable"), "rule": "binding_anchor_unavailable"}
        # Otherwise split an innocent pre-baseline back catalogue (anchored before the earliest ANCHORED
        # binding's EFFECTIVE ACTIVATION BOUNDARY B — an un-anchored binding is simply ignored here, it
        # never governs) vs post-revocation / genuinely ungoverned (at >= B). Evidence stays the closed
        # set {verified, refuted, unverifiable}; the legacy admission lives in resolution_reason + rule.
        baseline = min(anchored, key=lambda x: x["binding_anchor_time"])
        if at < activation_of(bindings, baseline):
            # pre_baseline is admitted ONLY before the consumer cutoff. At or after the cutoff there is
            # no binding in force to verify a companion under, so the artifact is refused, exactly as
            # PQCutoffEnforcer.sol does. Without this check an attacker holding the classical key could
            # anchor a late "genesis" binding and have every forged artifact anchored between the cutoff
            # and that binding's B admitted classical-only.
            if not at < consumer_cutoff:
                return {"resolved": None, "resolved_pq_pubkey": None, "resolution_reason": "pre_baseline",
                        "evidence": "refuted", "decision": project("refuted"),
                        "rule": "post_cutoff_no_valid_companion"}
            # pre_baseline: NOT governed (resolved stays null) but ADMITTED under the legacy back-catalogue
            # rule. `verified` attests the TEMPORAL classification only — provably anchored before B (the
            # effective activation boundary), admitted classical-only. It does NOT assert a classical-
            # signature check: this evaluator performs none, and classical-signedness is an input
            # precondition of the legacy admit, not a fact proven here.
            return {"resolved": None, "resolved_pq_pubkey": None, "resolution_reason": "pre_baseline",
                    "evidence": "verified", "decision": project("verified"), "rule": "pre_baseline_legacy_admit"}
        return {"resolved": None, "resolved_pq_pubkey": None, "resolution_reason": reason,
                "evidence": "refuted", "decision": project("refuted"), "rule": "no_in_force_binding"}

    base = {"resolved": resolved["name"], "resolved_pq_pubkey": resolved["pq_pubkey"],
            "resolution_reason": reason}
    pre_cutoff = artifact.get("anchored") is True and at < consumer_cutoff
    c = artifact.get("pq_companion") or {}
    present = bool(c.get("present"))
    checked = isinstance(c.get("valid"), bool)
    binds_key = c.get("pq_pubkey") == resolved["pq_pubkey"]

    if pre_cutoff:
        return {**base, "evidence": "verified", "decision": project("verified"),
                "rule": "anchored_before_cutoff"}
    if present and checked and c.get("valid") is True and binds_key:
        return {**base, "evidence": "verified", "decision": project("verified"),
                "rule": "valid_pq_companion"}
    if present and not checked:
        return {**base, "evidence": "unverifiable", "unverifiable_reason": "companion_not_checked",
                "decision": project("unverifiable"), "rule": "post_cutoff_companion_unchecked"}
    if present and checked and c.get("valid") is True and not binds_key:
        return {**base, "evidence": "refuted", "decision": project("refuted"),
                "rule": "post_cutoff_no_valid_companion", "refuted_because": "companion_under_wrong_key"}
    return {**base, "evidence": "refuted", "decision": project("refuted"),
            "rule": "post_cutoff_no_valid_companion"}


def holder_date(bindings, at_time):
    """H, the holder date for an artifact anchored at at_time (ERC-8373, The cutoff rule; candidate after the WG thread of 2026-12-05,
    Jimmy Shi's max(S, A) with Pavlo's conditions): a statement in the chain with a declared holder_cutoff S and verified anchor time A
    applies to the artifact only if it is ANCHORED STRICTLY BEFORE it (A < T), and then takes effect at D = max(S, A): a date declared
    before the statement could be anchored counts from the anchor, never earlier, so no artifact anchored before the statement is
    affected. H is the EARLIEST such D in the chain, so a later statement can move H earlier, never later."""
    vals = [max(b["holder_cutoff"], b["binding_anchor_time"]) for b in (bindings or [])
            if strict_int(b.get("holder_cutoff")) and b.get("binding_anchor_time") is not None
            and b["binding_anchor_time"] < at_time]
    return min(vals) if vals else None


def strict_int(x):
    """An integer and nothing else: Python's bool is a subclass of int (True == 1), so isinstance(x, int) would read a JSON true as the
    date 1. Under v2 a holder_cutoff is a date or absent; true/false, floats and strings are malformed, never coerced."""
    return type(x) is int


KNOWN_PROFILES = ("pq_key_binding.v1", "pq_key_binding.v2")


def profile_name(profile):
    """The profile NAME: the token before any '/' or description ("pq_key_binding.v2/cutoff-enforcement (...)" -> "pq_key_binding.v2")."""
    parts = str(profile).split("/")[0].split() if profile else []
    return parts[0] if parts else ""     # 12-05 (Pavlo): whitespace-only or slash-only strings name no profile -> "" -> refused, never IndexError


def as_of(bindings, t):
    """v2 resolution AS OF the artifact's anchor time t (ERC-8373 v2, WG 2026-12-05/06; option 2 in the trustless-ai thread): the
    artifact is decided against the chain as it stood at t -- the bindings anchored at or before t, and only the revocations anchored
    at or before t. A malformation therefore begins when the chain first contains it, at the anchor of the LATER statement that creates
    it, and reaches only artifacts anchored at or after that time (fail-closed from there, no new in-force state, no predecessor
    fallback). One exception keeps the published semantics: an artifact anchored before ANY binding is pre_baseline (the baseline is
    read for that classification only, unrevoked, with its own anchor as B). pre_baseline is not PQ authority (resolved stays null),
    and this is scoped non-retroactivity over the statements supplied, not proof that the supplied history is complete."""
    if bindings is None:
        return None
    out = []
    for b in bindings:
        if b.get("binding_anchor_time") is not None and b["binding_anchor_time"] > t:
            continue                                                  # not yet on record at t
        b = dict(b)
        if b.get("revoked_at") is not None and b["revoked_at"] > t:
            b.pop("revoked_at")                                       # revocation not yet anchored at t
        out.append(b)
    # Before any ANCHORED binding is on record at t: pre_baseline as published -- the earliest-anchored binding only, unrevoked,
    # B = its anchor. Un-anchored bindings take no part in resolution, so they neither block this exception nor stand in for the
    # baseline (12-06, Echo: [un-anchored, genesis@20] at t=10 must be pre_baseline under v2 as under v1). With no anchored binding
    # in the chain at all, the chain is passed through and admit() reports binding_anchor_unavailable, as under v1.
    if bindings and not any(b.get("binding_anchor_time") is not None for b in out):
        anchored = [b for b in bindings if b.get("binding_anchor_time") is not None]
        if anchored:
            g = min(anchored, key=lambda b: b["binding_anchor_time"])
            out = [{k: v for k, v in g.items() if k not in ("revoked_at", "activated_at")}]
    return out


def decide(bindings, consumer_cutoff, artifact, profile):
    """The verification procedure with a fixed consumer cutoff C (from configuration, the same for every artifact) and the effective
    cutoff C_eff = min(C, H), or C when H is absent. admit() is unchanged; it receives C_eff wherever it compared against C. The decision
    states the C it applied, and H when one was applicable. The holder date belongs to the v2 profile only, matched EXACTLY on the profile
    name (so "pq_key_binding.v20" is not v2). The profile is required: under pq_key_binding.v1 (frozen as published) holder_cutoff stays
    opaque to enforcement, H is never applied and C_eff = C, and a caller cannot reach v2 by omitting the argument.
    Fail closed (Pavlo Tvardovskyi, WG 2026-12-05): a profile name this enforcer does not implement is never decided as v1; the
    evidence is unverifiable (unverifiable_reason unknown_enforcement_profile), so the projection refuses. Evidence stays in the normative
    tri-state (verified / refuted / unverifiable). Under v2 a holder_cutoff that is PRESENT in a statement of the applicable scope and is
    not a strict integer -- true/false, 1.5, "500", and also null: the members table says "integer Unix seconds, when present" -- makes
    the evidence unverifiable (malformed_holder_cutoff). The scope is the holder-date applicability scope of The cutoff rule (1): only
    statements anchored strictly BEFORE the artifact are read, so a malformed value in a later statement cannot change the decision for
    an earlier artifact (non-retroactivity). Under v1 holder_cutoff stays opaque. Every decision states the profile it applied."""
    name = profile_name(profile)
    if name not in KNOWN_PROFILES:
        return {"decision": project("unverifiable"), "rule": "unknown_enforcement_profile", "resolved": None, "resolution_reason": None,
                "evidence": "unverifiable", "unverifiable_reason": "unknown_enforcement_profile", "profile": name or None,
                "C": consumer_cutoff, "H": None, "C_eff": None}
    v2 = name == "pq_key_binding.v2"
    if v2 and artifact.get("anchored") is True:
        scope = [b for b in (bindings or []) if b.get("binding_anchor_time") is not None and b["binding_anchor_time"] < artifact["anchor_time"]]
        if any("holder_cutoff" in b and not strict_int(b["holder_cutoff"]) for b in scope):
            return {"decision": project("unverifiable"), "rule": "malformed_holder_cutoff", "resolved": None, "resolution_reason": None,
                    "evidence": "unverifiable", "unverifiable_reason": "malformed_holder_cutoff", "profile": name,
                    "C": consumer_cutoff, "H": None, "C_eff": None}
    H = holder_date(bindings, artifact["anchor_time"]) if v2 and artifact.get("anchored") is True else None
    c_eff = consumer_cutoff if H is None else min(consumer_cutoff, H)
    # v2 resolves the chain AS OF the artifact's anchor time (as_of above); v1 stays frozen as published (whole chain).
    chain = as_of(bindings, artifact["anchor_time"]) if v2 and artifact.get("anchored") is True else bindings
    return {**admit(chain, c_eff, artifact), "profile": name, "C": consumer_cutoff, "H": H, "C_eff": c_eff}


def run(path):
    fx = json.load(open(path))
    if not fx.get("profile"):
        raise SystemExit(f"{path}: no 'profile' -- decide() needs the profile explicitly (v1 is frozen; v2 is never a default)")
    baseB, baseR, baseC = fx.get("bindings", []), fx.get("revocations", []), fx["consumer_cutoff"]
    fails = 0
    for c in fx["cases"]:
        bindings = apply_revocations(c.get("bindings", baseB), c.get("revocations", baseR))
        got, exp = decide(bindings, c.get("consumer_cutoff", baseC), c["artifact"], c.get("profile", fx["profile"])), c["expected"]
        keys = ("decision", "rule", "resolved", "resolution_reason", "evidence", "unverifiable_reason", "profile", "C", "H", "C_eff")
        ok = all(got.get(k) == exp.get(k) for k in keys if k in exp)
        fails += not ok
        print(f"{'OK ' if ok else 'BAD'} {c['name']:<52} {got['evidence']:<12} {got['rule']:<34} -> {got['decision']}")
        if not ok:
            for k in keys:
                if k in exp and got.get(k) != exp.get(k):
                    print(f"      {k}: got {got.get(k)!r} != exp {exp.get(k)!r}")
    print(f"{len(fx['cases']) - fails}/{len(fx['cases'])} cases reproduced")
    return fails


if __name__ == "__main__":
    here = os.path.dirname(os.path.abspath(__file__))
    arg = next((a for a in sys.argv[1:] if not a.startswith("--")), None)
    sys.exit(1 if run(arg or os.path.join(here, "pq-key-binding-v1.cutoff-vectors.json")) else 0)
