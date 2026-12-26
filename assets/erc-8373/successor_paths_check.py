#!/usr/bin/env python3
"""Reproduces pq-key-binding-v1.successor-paths-vectors.json: succession of ownership (option (a)), F5 (a fleet recovery
commits to a PQ key different from the incident binding's) and finality of decision-bearing anchors. Standard library only.

Successor admission, the steps these cases exercise:
  1  b's anchor is final, else unverifiable (anchor_not_final): t_b is not established;
  2c a held rotation (refused at (8)(c) because its ownership is not established, kept in the identity state) anchored
     at or before t_b, other than b itself, -> unverifiable with the reason its ownership check gave (A6);
  3  b names the current tip and is anchored after it, else refuted;
  5  b's own PQ possession, else its evidence;
  6  a terminal_owner applying at t_b -> refuted;
  7  an unlifted terminal_incident -> a valid fleet recovery committing to b's keys (else refuted), whose pq_pubkey
     differs from the predecessor's (7)(i), and, for a succession statement, the succession conditions (7)(j); any
     other recovery is bound by ownership at its position (7)(k), as a rotation is at (8)(c);
  8  otherwise no recovery presented (else refuted), and (b): a succession statement meets the succession conditions,
     any other statement carries the predecessor-key continuity signature.
Succession conditions: the transfer at `succession_transfer` exists on the registry's chain and its evidence is verified
(else that evidence: refuted, or unverifiable while not final); it is to b's classical key; it is after the tip's anchor
and before b's position; the transfers read between the two are complete (else unverifiable, transfer_history_unverifiable);
no later transfer away from b's key precedes b. Nothing is required from the predecessor's PQ key.

usage: python3 successor_paths_check.py [vectors.json] [--mutants]
"""
import json, os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
REG = 1  # the registry's chain (chainId) in these vectors
_POS = ("chainId", "blockNumber", "transactionIndex", "logIndex")


def valid_pos(p):
    """Member formats: exactly the four members, each a non-negative integer (booleans excluded)."""
    return isinstance(p, dict) and set(p) == set(_POS) and all(
        isinstance(p[k], int) and not isinstance(p[k], bool) and p[k] >= 0 for k in _POS)


def key(p):
    return (p["blockNumber"], p["transactionIndex"], p["logIndex"])


def before(a, b, chain_ignored=False):
    """a strictly before b; None when the positions are on different chains (incomparable, never tie-broken)."""
    if a["chainId"] != b["chainId"] and not chain_ignored:
        return None
    return key(a) < key(b)


def succession(c, m):
    b, tip = c["binding"], c["tip"]
    if m.get("seller_signature_required") and b.get("continuity_signature") != "predecessor_pq":
        return ("refuse", "refuted")
    st = b["succession_transfer"]
    # Member formats: succession_transfer is the position object {chainId, blockNumber, transactionIndex, logIndex}.
    # Anything else is a malformed member: refuted, never coerced, never an exception (Pavlo, WG 7796/7798).
    if not valid_pos(st):
        if m.get("malformed_coerced") and isinstance(st, int) and not isinstance(st, bool):
            st = {"chainId": REG, "blockNumber": st, "transactionIndex": 0, "logIndex": 0}
        elif m.get("missing_chainid_defaulted") and isinstance(st, dict) and "chainId" not in st:
            st = dict(st, chainId=REG)
        if not valid_pos(st):
            return ("refuse", "refuted")
    # (i) the registry's chain shows a transfer at exactly that position, chainId included (Pavlo, WG 7806).
    ci = m.get("chainid_ignored")
    t = next((x for x in c["transfers"] if (key(x["pos"]) == key(st) if ci else x["pos"] == st)), None)
    if t is None:
        return ("refuse", "refuted")
    if t["evidence"] != "verified" and not m.get("transfer_evidence_trusted"):
        return ("refuse", t["evidence"])
    if t["to"].lower() != b["secp256k1_pubkey"].lower() and not m.get("recipient_ignored"):
        return ("refuse", "refuted")
    # (iii) after the tip's anchor and before b's, on the registry's chain: incomparable positions are refuted.
    if not (before(tip["pos"], t["pos"], ci) is True and before(t["pos"], b["pos"], ci) is True) \
            and not m.get("transfer_order_ignored"):
        return ("refuse", "refuted")
    # (iv) is only decidable on a complete read: a partial history is unverifiable, never admitted
    # (Pavlo, WG 7788, review of e958a75f: this guard was missing and the succession admitted).
    if not c.get("transfers_complete", True) and not m.get("succession_completeness_ignored"):
        return ("refuse", "unverifiable")
    if not m.get("later_transfer_ignored") and any(
            key(t["pos"]) < key(x["pos"]) < key(b["pos"]) and x["from"].lower() == b["secp256k1_pubkey"].lower() for x in c["transfers"]):
        return ("refuse", "refuted")
    return None


def admit(c, **m):
    b, tip, term, rec = c["binding"], c["tip"], c["terminal"], c["recovery"]
    # step 1: b's anchor establishes t_b only once final; nothing later uses t_b before this (Pavlo, WG 7806).
    unfinal = not b.get("anchor_final", True) and not m.get("successor_anchor_final_ignored")
    if unfinal and not m.get("successor_anchor_after_linear"):
        return ("refuse", "unverifiable", "anchor_not_final")
    # step (2)(c): held rotations hold every later successor, a succession included; a held rotation presented again is
    # re-evaluated, never held by itself (CryptoGeekPT A6 at faf01463: the state did not carry the hold).
    held = sorted((h for h in c.get("held_rotations", [])
                   if (m.get("hold_blocks_self") or h["id"] != b["id"])
                   and (m.get("hold_after_counts") or (key(h["pos"]) <= key(b["pos"]) if m.get("anchor_times_by_position")
                        else h["pos"]["blockNumber"] <= b["pos"]["blockNumber"] if m.get("hold_time_by_height")
                        else h["anchor_time"] <= b["anchor_time"]))),
                  key=lambda h: key(h["pos"]))
    if held and not m.get("hold_admission_ignored"):
        return ("refuse", "unverifiable", "rotation_ownership_unverifiable" if m.get("hold_reason_collapsed") else held[0]["reason"])
    # step 3 compares ANCHOR TIMES (the anchoring blocks' timestamps): strictly later, so never the tip's own block. Positions
    # order only transfers against anchors (pipavlo82, replay of 5a11271c: a position order admitted a same-block successor).
    T = (lambda o: key(o["pos"])) if m.get("anchor_times_by_position") else \
        (lambda o: o["pos"]["blockNumber"]) if m.get("successor_time_by_height") else (lambda o: o["anchor_time"])
    if not m.get("standalone_genesis") or b["predecessor"] is not None:
        if b["predecessor"] != tip["id"] and not m.get("non_tip_predecessor_accepted") or not T(b) > T(tip):
            return ("refuse", "refuted")
    if unfinal:
        return ("refuse", "unverifiable", "anchor_not_final")
    if b["possession"] != "verified":
        return ("refuse", b["possession"])
    if term["terminal_owner"] and not m.get("succession_bypasses_terminal") or \
       term["terminal_owner"] and m.get("succession_bypasses_terminal") and not b.get("succession_transfer"):
        return ("refuse", "refuted")
    if term["unlifted_incident"] and not (m.get("succession_bypasses_terminal") and b.get("succession_transfer")):
        if not rec or not rec["valid"] or rec["pq_pubkey"] != b["pq_pubkey"]:
            return ("refuse", "refuted")
        if rec["pq_pubkey"] == tip["pq_pubkey"] and not m.get("key_reuse_allowed"):
            return ("refuse", "refuted")
        if b.get("succession_transfer") and not m.get("recovery_skips_succession"):
            return succession(c, m) or ("admit", "verified")
        # (7)(k): a recovery without succession_transfer is still bound by ownership at its position
        # (chuggieotis, review of 007aa896): a seller cannot recover an identity it has sold.
        if not m.get("recovery_skips_ownership"):
            return rotation_owner(c, m) or ("admit", "verified")
        return ("admit", "verified")
    if rec:
        return ("refuse", "refuted")
    if b.get("succession_transfer"):
        return succession(c, m) or ("admit", "verified")
    if b.get("continuity_signature") != "predecessor_pq":
        return ("refuse", "refuted")
    return rotation_owner(c, m) or ("admit", "verified")


def owner_at(c, pos):
    owner = c["tip"]["secp256k1_pubkey"]
    for x in sorted(c["transfers"], key=lambda x: key(x["pos"])):
        if key(c["tip"]["pos"]) < key(x["pos"]) < key(pos) and x["evidence"] == "verified":
            owner = x["to"]
    return owner


def rotation_owner(c, m):
    """(8)(c) Rotation after a transfer: owner -> pass; established non-owner -> refuted (ignored, tip unchanged);
    ownership not established -> unverifiable (holds the identity). No registry -> the step does not apply."""
    if m.get("ownership_ignored") or not c.get("registry", True):
        return None
    if not c.get("transfers_complete", True):
        return ("refuse", "refuted") if m.get("unestablished_ignored") else ("refuse", "unverifiable")
    if owner_at(c, c["binding"]["pos"]).lower() != c["binding"]["secp256k1_pubkey"].lower():
        return ("refuse", "unverifiable") if m.get("nonowner_holds") else ("refuse", "refuted")
    return None


def resolve_rotation(c, m):
    chain, t, own = c["chain"], c["artifact_anchor_time"], c["rotation"]["ownership"]
    rot = next(x for x in chain if x["id"] == c["rotation"]["binding"])
    if own == "unestablished" and m.get("unestablished_ignored"):
        own = "non_owner"
    if own == "non_owner" and m.get("nonowner_holds"):
        own = "unestablished"
    if m.get("ownership_ignored"):
        own = "owner"
    if own == "unestablished" and t >= rot["B"]:
        return {"state": "unverifiable", "reason": "rotation_ownership_unverifiable"}
    live = [x for x in chain if x["B"] <= t and (own == "owner" or x["id"] != rot["id"])]
    return {"state": "in_force", "binding": live[-1]["id"]} if live else {"state": "pre_baseline"}


def artifact(c, got, **m):
    in_force = c["binding"]["id"] if got[0] == "admit" else c["tip"]["id"]
    key = c["binding"]["pq_pubkey"] if got[0] == "admit" else c["tip"]["pq_pubkey"]
    if m.get("seller_key_carries"):
        ok = c["artifact"]["pq_companion_key"] in (key, c["tip"]["pq_pubkey"])
    else:
        ok = c["artifact"]["pq_companion_key"] == key
    return {"in_force": in_force, "companion": "valid" if ok else "refuted"}


def finality(c, final_ignored=False, after_counts=False, admission_records_ignored=False):
    a = c["anchors"]
    used = [a["artifact"]] + a["bindings_at_or_before"] + a["revocations_at_or_before"] + ([] if admission_records_ignored else a.get("admission_records", [])) \
        + (a["after_artifact"] if after_counts else [])
    if not final_ignored and not all(used):
        return {"evidence": "unverifiable", "reason": "anchor_not_final"}
    return {"evidence": "base"}


def run(path, quiet=False, **m):
    fx = json.load(open(path))
    fin_m = {k: m[k] for k in ("final_ignored", "after_counts", "admission_records_ignored") if k in m}
    rot_m = {k: m[k] for k in ("ownership_ignored", "unestablished_ignored", "nonowner_holds") if k in m}
    adm_m = {k: v for k, v in m.items() if k not in fin_m and k != "seller_key_carries"}
    fails = n = 0
    # every section of cases must be one this runner checks: an unknown one fails the run instead of being skipped silently
    # (pipavlo82, replay of 5a11271c: the runner at faf01463 skipped held_rotation_admission_cases and still reported 51/51)
    KNOWN = {"succession_cases", "recovery_distinct_key_cases", "held_rotation_admission_cases", "anchor_finality_cases", "rotation_resolution_cases"}
    unknown = [k for k, v in fx.items() if isinstance(v, list) and k not in KNOWN]
    if unknown:
        print("BAD unknown case sections (not checked):", ", ".join(unknown)); fails += 1; n += 1
    for sec in ("succession_cases", "recovery_distinct_key_cases", "held_rotation_admission_cases"):
        for c in fx.get(sec, []):
            got = admit(c, **adm_m)
            ok = got == tuple(c["expected"][k] for k in ("decision", "evidence", "reason") if k in c["expected"])
            if "artifact" in c:
                a = artifact(c, got, **({"seller_key_carries": True} if m.get("seller_key_carries") else {}))
                ok = ok and a == c["expected_artifact"]
                got = got + (a["companion"],)
            n += 1; fails += not ok
            if not quiet:
                print(f"{'OK ' if ok else 'BAD'} {c['name']:<108} {' '.join(got)}")
    for c in fx["anchor_finality_cases"]:
        got = finality(c, **fin_m)
        ok = got == c["expected"]
        n += 1; fails += not ok
        if not quiet:
            print(f"{'OK ' if ok else 'BAD'} {c['name']:<108} {json.dumps(got)}")
    for c in fx.get("rotation_resolution_cases", []):
        got = resolve_rotation(c, rot_m)
        ok = got == c["expected"]
        n += 1; fails += not ok
        if not quiet:
            print(f"{'OK ' if ok else 'BAD'} {c['name']:<108} {json.dumps(got)}")
    if not quiet:
        print(f"{n - fails}/{n} cases reproduced")
    return fails


MUTANTS = (
    ("succession requires the seller's PQ continuity signature", {"seller_signature_required": True}),
    ("a standalone buyer genesis is accepted (option (b))", {"standalone_genesis": True}),
    ("a predecessor that is not the current tip is accepted (step 3)", {"non_tip_predecessor_accepted": True}),
    ("the transfer's recipient is not compared with b's classical key", {"recipient_ignored": True}),
    ("the transfer's order against the tip and b is not checked", {"transfer_order_ignored": True}),
    ("a later transfer away before b is ignored", {"later_transfer_ignored": True}),
    ("a transfer that is not final, or forged, is taken as verified", {"transfer_evidence_trusted": True}),
    ("succession bypasses terminal records", {"succession_bypasses_terminal": True}),
    ("a recovery skips the succession conditions", {"recovery_skips_succession": True}),
    ("a fleet recovery may reuse the incident binding's PQ key (F5)", {"key_reuse_allowed": True}),
    ("the seller's PQ key still validates companions after the sale", {"seller_key_carries": True}),
    ("anchor finality not required", {"final_ignored": True}),
    ("anchors after the artifact are treated as decision-bearing", {"after_counts": True}),
    ("fleet-epoch and recovery-route designation anchors are not required to be final", {"admission_records_ignored": True}),
    ("an incomplete transfer history is accepted for a succession", {"succession_completeness_ignored": True}),
    ("a malformed succession_transfer (a bare time) is coerced instead of refuted", {"malformed_coerced": True}),
    ("succession positions are matched and ordered without their chainId (another chain's transfer or anchor counts)", {"chainid_ignored": True}),
    ("a succession_transfer without chainId is read as the registry's chain", {"missing_chainid_defaulted": True}),
    ("a successor anchor that is not final is treated as final (step 1)", {"successor_anchor_final_ignored": True}),
    ("successor anchor finality is checked after linear succession (step 3 decides first)", {"successor_anchor_after_linear": True}),
    ("a recovery without succession_transfer skips the ownership check (seller recovers after the sale)", {"recovery_skips_ownership": True}),
    ("a rotation's ownership is not checked (the seller can rotate after the sale)", {"ownership_ignored": True}),
    ("unestablished ownership is ignored instead of unverifiable (the compromised key stays in force)", {"unestablished_ignored": True}),
    ("an established non-owner's rotation holds the identity instead of being ignored", {"nonowner_holds": True}),
    ("a held rotation is not checked at admission (A6: a later successor is admitted)", {"hold_admission_ignored": True}),
    ("a held rotation's reason is collapsed (position_not_final lost)", {"hold_reason_collapsed": True}),
    ("a held rotation blocks its own re-evaluation", {"hold_blocks_self": True}),
    ("a held rotation also holds successors anchored before it", {"hold_after_counts": True}),
    ("steps (2)(c) and (3) order by position instead of anchor time (same-block hold missed, same-block successor admitted)", {"anchor_times_by_position": True}),
    ("step (2)(c) compares block numbers instead of anchor times (a hold in a later block with the same timestamp is missed)", {"hold_time_by_height": True}),
    ("step (3) compares block numbers instead of anchor times (a successor in a later block with the same timestamp is admitted)", {"successor_time_by_height": True}),
)

if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    path = args[0] if args else os.path.join(HERE, "pq-key-binding-v1.successor-paths-vectors.json")
    rc = 1 if run(path) else 0
    if "--mutants" in sys.argv:
        for name, mm in MUTANTS:
            killed = run(path, quiet=True, **mm) > 0
            print(f"mutant {'killed' if killed else 'SURVIVED'}: {name}")
            rc |= 0 if killed else 1
    sys.exit(rc)
