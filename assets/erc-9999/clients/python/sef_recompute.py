#!/usr/bin/env python3
# SPDX-License-Identifier: CC0-1.0
"""
Swarm Entropy Framework — Python recomputation client (reference v0.1.0).

Implements the base algorithm family `sef:joint-counts/v1` (frequencies, H(X), H(X|Z), I(X;Z),
uncertainty coefficient, mismatch), `sef:share/v1` (ratios with eligible / unknown handling),
the comparison-level decompositions `sef:composition-decomposition/v1` (Kitagawa) and
`sef:paired-decomposition/v1`, the canonical commitments of ERC Section 6 and the per-metric
comparison verdicts of ERC Section 8.

All entropies are computed in base 2 from integer counts with the convention 0 log2 0 = 0, in
40-digit decimal arithmetic, and quantized once at the end: multiply by 1e6 and round to the
nearest integer, ties to even. Differences are quantized after the unrounded subtraction.

This client is independent of the TypeScript client: it shares no code with it. Both must agree
on every vector in assets/erc-9999/vectors/.

Usage:
  sef_recompute.py vectors   <math-vectors.json>
  sef_recompute.py recompute --measure <descriptor.json> --manifest <observation.json> [--json]
  sef_recompute.py compare   --measure <descriptor.json> --left <a.json> --right <b.json> --policy <policy.json> [--json]
  sef_recompute.py measure-id --measure <descriptor.json>
"""
from __future__ import annotations

import argparse
import json
import sys
from decimal import Decimal, getcontext, ROUND_HALF_EVEN
from fractions import Fraction
from typing import Any, Dict, List, Optional, Sequence, Tuple

getcontext().prec = 40

try:
    from eth_abi import encode as abi_encode
    from Crypto.Hash import keccak as _keccak
    from Crypto.Hash import SHA256 as _sha256
except ImportError:  # pragma: no cover
    abi_encode = None

MICRO = Decimal(10) ** 6
LN2 = Decimal(2).ln()

# ----------------------------------------------------------------------------
# Numeric core
# ----------------------------------------------------------------------------

def _log2(x: Decimal) -> Decimal:
    return x.ln() / LN2


def entropy_bits(counts: Sequence[int]) -> Optional[Decimal]:
    """Shannon entropy in bits of an integer histogram. None when the total is zero."""
    n = sum(counts)
    if n == 0:
        return None
    if any(c < 0 for c in counts):
        raise ValueError("negative count")
    h = Decimal(0)
    dn = Decimal(n)
    for c in counts:
        if c > 0:
            p = Decimal(c) / dn
            h -= p * _log2(p)
    return h


def quantize_micro(x: Optional[Decimal]) -> Optional[int]:
    """Round x * 1e6 to the nearest integer, ties to even. None stays None."""
    if x is None:
        return None
    return int((x * MICRO).quantize(Decimal(1), rounding=ROUND_HALF_EVEN))


def ppm(num: int, den: int) -> Optional[Decimal]:
    if den == 0:
        return None
    return Decimal(num) / Decimal(den)


class JointTable:
    """A 2-axis integer count table: rows are axis 0 (X), columns are axis 1 (Z)."""

    def __init__(self, counts: Sequence[Sequence[int]], k_rows: Optional[int] = None, k_cols: Optional[int] = None):
        if not counts or any(len(r) != len(counts[0]) for r in counts):
            raise ValueError("ragged table")
        self.counts = [[int(c) for c in row] for row in counts]
        self.k_rows = k_rows if k_rows is not None else len(self.counts)
        self.k_cols = k_cols if k_cols is not None else len(self.counts[0])
        self.n = sum(sum(r) for r in self.counts)
        self.row_sums = [sum(r) for r in self.counts]
        self.col_sums = [sum(self.counts[i][j] for i in range(len(self.counts))) for j in range(len(self.counts[0]))]

    def h_rows(self) -> Optional[Decimal]:
        return entropy_bits(self.row_sums)

    def h_cols(self) -> Optional[Decimal]:
        return entropy_bits(self.col_sums)

    def h_joint(self) -> Optional[Decimal]:
        return entropy_bits([c for r in self.counts for c in r])

    def h_cols_given_rows(self) -> Optional[Decimal]:
        """H(Z|X) = H(X,Z) - H(X)."""
        hj, hr = self.h_joint(), self.h_rows()
        return None if hj is None else hj - hr

    def h_rows_given_cols(self) -> Optional[Decimal]:
        hj, hc = self.h_joint(), self.h_cols()
        return None if hj is None else hj - hc

    def mi(self) -> Optional[Decimal]:
        hj = self.h_joint()
        if hj is None:
            return None
        return self.h_rows() + self.h_cols() - hj

    def u_rows_from_cols(self) -> Optional[Decimal]:
        """I(X;Z)/H(X): share of row uncertainty explained by the column. None when H(X) = 0."""
        hr = self.h_rows()
        if hr is None or hr == 0:
            return None
        return self.mi() / hr

    def u_cols_from_rows(self) -> Optional[Decimal]:
        hc = self.h_cols()
        if hc is None or hc == 0:
            return None
        return self.mi() / hc

    def k_observed_rows(self) -> int:
        return sum(1 for s in self.row_sums if s > 0)

    def k_observed_cols(self) -> int:
        return sum(1 for s in self.col_sums if s > 0)

    def normalized_rows(self) -> Optional[Decimal]:
        hr = self.h_rows()
        if hr is None or self.k_rows <= 1:
            return None
        return hr / _log2(Decimal(self.k_rows))

    def normalized_cols(self) -> Optional[Decimal]:
        hc = self.h_cols()
        if hc is None or self.k_cols <= 1:
            return None
        return hc / _log2(Decimal(self.k_cols))

    def mismatch(self, target: Optional[Dict[int, int]] = None) -> Optional[Decimal]:
        """Share of counted units whose column is not the row's target column. Default target: diagonal."""
        if self.n == 0:
            return None
        ok = 0
        for i, row in enumerate(self.counts):
            t = target.get(i) if target is not None else i
            if t is not None and 0 <= t < len(row):
                ok += row[t]
        return Decimal(self.n - ok) / Decimal(self.n)

    def within_row_entropies(self) -> List[Optional[Decimal]]:
        return [entropy_bits(r) for r in self.counts]

    def row_shares(self) -> List[Optional[Fraction]]:
        if self.n == 0:
            return [None] * len(self.counts)
        return [Fraction(s, self.n) for s in self.row_sums]


def composition_decomposition(t0: JointTable, t1: JointTable, standard_weights: Optional[Sequence[int]] = None) -> Dict[str, Optional[int]]:
    """Kitagawa symmetric decomposition of H1(Z|X) - H0(Z|X) into within-stratum and composition parts.

    Only strata with a positive weight on BOTH sides contribute a within-stratum term; a stratum
    absent on one side is reported through `missingStrata` and makes the decomposition INSUFFICIENT.
    """
    if len(t0.counts) != len(t1.counts):
        raise ValueError("stratum count differs")
    p0, p1 = t0.row_shares(), t1.row_shares()
    h0, h1 = t0.within_row_entropies(), t1.within_row_entropies()
    if t0.n == 0 or t1.n == 0:
        return {"raw0": None, "raw1": None, "rawDelta": None, "within": None, "composition": None,
                "standard0": None, "standard1": None, "standardDelta": None, "missingStrata": list(range(len(t0.counts)))}
    raw0 = sum((Decimal(p0[s].numerator) / Decimal(p0[s].denominator)) * h0[s] for s in range(len(h0)) if h0[s] is not None)
    raw1 = sum((Decimal(p1[s].numerator) / Decimal(p1[s].denominator)) * h1[s] for s in range(len(h1)) if h1[s] is not None)
    missing = [s for s in range(len(h0)) if (h0[s] is None) != (h1[s] is None) or (h0[s] is None and h1[s] is None)]
    within = Decimal(0)
    comp = Decimal(0)
    for s in range(len(h0)):
        d0 = Decimal(p0[s].numerator) / Decimal(p0[s].denominator)
        d1 = Decimal(p1[s].numerator) / Decimal(p1[s].denominator)
        if h0[s] is not None and h1[s] is not None:
            within += (d1 + d0) / 2 * (h1[s] - h0[s])
            comp += (h1[s] + h0[s]) / 2 * (d1 - d0)
        elif h0[s] is None and h1[s] is not None:
            comp += h1[s] / 2 * (d1 - d0)  # no common support; reported as missing
        elif h1[s] is None and h0[s] is not None:
            comp += h0[s] / 2 * (d1 - d0)
    out: Dict[str, Any] = {
        "raw0": quantize_micro(raw0), "raw1": quantize_micro(raw1), "rawDelta": quantize_micro(raw1 - raw0),
        "within": quantize_micro(within) if not missing else None,
        "composition": quantize_micro(comp) if not missing else None,
        "missingStrata": missing,
    }
    if standard_weights is not None:
        if len(standard_weights) != len(h0) or any(w < 0 for w in standard_weights) or sum(standard_weights) == 0:
            raise ValueError("bad standard weights")
        tot = Decimal(sum(standard_weights))
        if missing:
            out.update({"standard0": None, "standard1": None, "standardDelta": None})
        else:
            s0 = sum(Decimal(standard_weights[s]) / tot * h0[s] for s in range(len(h0)))
            s1 = sum(Decimal(standard_weights[s]) / tot * h1[s] for s in range(len(h1)))
            out.update({"standard0": quantize_micro(s0), "standard1": quantize_micro(s1), "standardDelta": quantize_micro(s1 - s0)})
    return out


def paired_decomposition(table: JointTable) -> Dict[str, Optional[int]]:
    """Paired-state decomposition: rows X0 (before), columns X1 (after).
    forward = H(X1|X0), backward = H(X0|X1), net = forward - backward = H(X1) - H(X0)."""
    f, b = table.h_cols_given_rows(), table.h_rows_given_cols()
    if f is None:
        return {"forwardMicrobit": None, "backwardMicrobit": None, "netMicrobit": None}
    return {"forwardMicrobit": quantize_micro(f), "backwardMicrobit": quantize_micro(b), "netMicrobit": quantize_micro(f - b)}


# ----------------------------------------------------------------------------
# Canonical encodings and identifiers (ERC Sections 5 and 6)
# ----------------------------------------------------------------------------

def keccak(data: bytes) -> bytes:
    h = _keccak.new(digest_bits=256)
    h.update(data)
    return h.digest()


def sha256(data: bytes) -> bytes:
    return _sha256.new(data).digest()


def tag(s: str) -> bytes:
    return keccak(s.encode("utf-8"))


TYPE_MEASURE = tag("sef.type.measure.v1")
COMMIT_COUNTS = tag("sef.commit.counts.v1")
COMMIT_EVIDENCE = tag("sef.commit.evidence.v1")
COMMIT_RESULTS = tag("sef.commit.results.v1")

UNIT_KINDS = {"MICROBIT": 0, "PPM": 1, "COUNT": 2, "BYTES": 3, "SECONDS": 4}
VALIDITY = {"NOT_REPORTED": 0, "VALID": 1, "UNDEFINED": 2, "INSUFFICIENT_PRECISION": 3, "UNSUPPORTED": 4}


def jcs(obj: Any) -> bytes:
    """RFC 8785 canonical JSON, restricted to the value types SEF documents use
    (objects, arrays, strings, integers, booleans, null)."""
    def check(o: Any) -> None:
        if isinstance(o, bool) or o is None or isinstance(o, str):
            return
        if isinstance(o, int):
            if abs(o) >= 2 ** 53:
                raise ValueError("integer outside the JSON safe range")
            return
        if isinstance(o, float):
            raise ValueError("floating point numbers are not allowed in SEF documents")
        if isinstance(o, list):
            for x in o:
                check(x)
            return
        if isinstance(o, dict):
            for k, v in o.items():
                if not isinstance(k, str):
                    raise ValueError("non-string key")
                check(v)
            return
        raise ValueError(f"unsupported type {type(o)}")
    check(obj)
    return json.dumps(obj, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")


def hex32(b: bytes) -> str:
    return "0x" + b.hex()


def measure_id(descriptor: Dict[str, Any]) -> Tuple[bytes, bytes]:
    """Returns (descriptorHash, measureId). descriptorHash = SHA-256 over the JCS form of the descriptor."""
    d_hash = sha256(jcs(descriptor))
    ids = [tag(m["id"]) for m in descriptor["metrics"]]
    algos = [tag(m["algorithm"]) for m in descriptor["metrics"]]
    units = [UNIT_KINDS[m["unit"]] for m in descriptor["metrics"]]
    mid = keccak(abi_encode(["bytes32", "bytes32", "bytes32[]", "bytes32[]", "uint8[]"], [TYPE_MEASURE, d_hash, ids, algos, units]))
    return d_hash, mid


def flatten(counts: Any) -> Tuple[List[int], List[int]]:
    """Row-major flattening of a nested list; returns (flat, shape)."""
    if isinstance(counts, list) and counts and isinstance(counts[0], list):
        shape = [len(counts), len(counts[0])]
        if any(len(r) != shape[1] for r in counts):
            raise ValueError("ragged table")
        return [int(c) for r in counts for c in r], shape
    return [int(c) for c in counts], [len(counts)]


def table_hash(name: str, axes: List[Tuple[str, List[str]]], shape: List[int], flat: List[int], eligible: int, unknown: int) -> bytes:
    axis_hashes = [keccak(abi_encode(["bytes32", "bytes32"], [tag(aid), keccak(abi_encode(["string[]"], [labels]))])) for aid, labels in axes]
    return keccak(abi_encode(["bytes32", "bytes32[]", "uint32[]", "uint64[]", "uint64", "uint64"],
                             [tag(name), axis_hashes, shape, flat, eligible, unknown]))


def counts_commitment(table_hashes: List[bytes]) -> bytes:
    return keccak(abi_encode(["bytes32", "bytes32[]"], [COMMIT_COUNTS, table_hashes]))


def evidence_commitment(items: List[Dict[str, str]]) -> bytes:
    hashes = sorted({keccak(abi_encode(["bytes32", "bytes32"], [tag(it["kind"]), bytes.fromhex(it["digest"][2:])])) for it in items})
    return keccak(abi_encode(["bytes32", "bytes32[]"], [COMMIT_EVIDENCE, hashes]))


def results_commitment(mid: bytes, values: List[int], validity: List[int]) -> bytes:
    return keccak(abi_encode(["bytes32", "bytes32", "uint64[]", "uint8[]"], [COMMIT_RESULTS, mid, values, validity]))


# ----------------------------------------------------------------------------
# Manifest processing
# ----------------------------------------------------------------------------

class Manifest:
    def __init__(self, doc: Dict[str, Any]):
        if doc.get("format") != "sef:observation-manifest/v1":
            raise ValueError("not an observation manifest")
        self.doc = doc
        self.axes: Dict[str, List[str]] = {k: list(v) for k, v in doc.get("axes", {}).items()}
        self.tables: Dict[str, Dict[str, Any]] = {}
        for t in doc.get("tables", []):
            flat, shape = flatten(t["counts"])
            axes = t["axes"]
            if len(axes) != len(shape):
                raise ValueError(f"table {t['name']}: axes/shape mismatch")
            for a, k in zip(axes, shape):
                if a not in self.axes:
                    raise ValueError(f"table {t['name']}: unknown axis {a}")
                if len(self.axes[a]) != k:
                    raise ValueError(f"table {t['name']}: axis {a} has {len(self.axes[a])} labels but the table has {k}")
            observed = sum(flat)
            unknown = int(t.get("unknown", 0))
            eligible = int(t.get("eligible", observed + unknown))
            if eligible != observed + unknown:
                raise ValueError(f"table {t['name']}: eligible ({eligible}) != observed ({observed}) + unknown ({unknown})")
            self.tables[t["name"]] = {"axes": axes, "shape": shape, "flat": flat, "eligible": eligible, "unknown": unknown,
                                      "target": t.get("target"), "nested": t["counts"]}

    def joint(self, name: str) -> JointTable:
        t = self.tables[name]
        if len(t["shape"]) != 2:
            raise ValueError(f"table {name} is not two-dimensional")
        rows, cols = t["shape"]
        nested = [t["flat"][i * cols:(i + 1) * cols] for i in range(rows)]
        return JointTable(nested, k_rows=len(self.axes[t["axes"][0]]), k_cols=len(self.axes[t["axes"][1]]))

    def histogram(self, name: str) -> Tuple[List[int], int, List[str]]:
        t = self.tables[name]
        if len(t["shape"]) != 1:
            raise ValueError(f"table {name} is not one-dimensional")
        labels = self.axes[t["axes"][0]]
        return t["flat"], len(labels), labels

    def target_map(self, name: str) -> Optional[Dict[int, int]]:
        t = self.tables[name]
        tgt = t.get("target")
        if tgt is None or tgt == "diagonal":
            return None
        rows, cols = self.axes[t["axes"][0]], self.axes[t["axes"][1]]
        return {rows.index(r): cols.index(c) for r, c in tgt.items()}

    def counts_commitment(self) -> bytes:
        hashes = []
        for name, t in self.tables.items():
            hashes.append(table_hash(name, [(a, self.axes[a]) for a in t["axes"]], t["shape"], t["flat"], t["eligible"], t["unknown"]))
        return counts_commitment(hashes)

    def evidence_commitment(self) -> bytes:
        return evidence_commitment(self.doc.get("evidence", []))


UNSUPPORTED = object()


def compute_metric(metric: Dict[str, Any], man: Manifest) -> Tuple[Optional[int], str]:
    """Returns (value, validity). Unknown algorithms or quantities are UNSUPPORTED, never 0."""
    algo = metric["algorithm"]
    inp = metric.get("input", {})
    table = inp.get("table")
    if table not in man.tables:
        return None, "NOT_REPORTED"
    q = inp.get("quantity")
    unit = metric["unit"]
    try:
        if algo == "sef:joint-counts/v1":
            dims = len(man.tables[table]["shape"])
            if dims == 2:
                jt = man.joint(table)
                fn = {
                    "h-rows": jt.h_rows, "h-cols": jt.h_cols, "h-joint": jt.h_joint,
                    "h-cols-given-rows": jt.h_cols_given_rows, "h-rows-given-cols": jt.h_rows_given_cols,
                    "mi": jt.mi, "u-rows-from-cols": jt.u_rows_from_cols, "u-cols-from-rows": jt.u_cols_from_rows,
                    "h-rows-normalized": jt.normalized_rows, "h-cols-normalized": jt.normalized_cols,
                    "mismatch": lambda: jt.mismatch(man.target_map(table)),
                }
                if q in fn:
                    v = fn[q]()
                    return _finish(v, unit, jt.n)
                if q == "k-observed-rows":
                    return jt.k_observed_rows(), "VALID"
                if q == "k-observed-cols":
                    return jt.k_observed_cols(), "VALID"
                if q == "n":
                    return jt.n, "VALID"
                return None, "UNSUPPORTED"
            if dims == 1:
                counts, k, labels = man.histogram(table)
                n = sum(counts)
                if q == "h":
                    return _finish(entropy_bits(counts), unit, n)
                if q == "h-normalized":
                    h = entropy_bits(counts)
                    return _finish(None if (h is None or k <= 1) else h / _log2(Decimal(k)), unit, n)
                if q == "k-observed":
                    return sum(1 for c in counts if c > 0), "VALID"
                if q == "n":
                    return n, "VALID"
                return None, "UNSUPPORTED"
            return None, "UNSUPPORTED"
        if algo == "sef:share/v1":
            counts, k, labels = man.histogram(table)
            t = man.tables[table]
            num_labels = inp.get("numerator", [])
            include_unknown = bool(inp.get("includeUnknown", False))
            den_kind = inp.get("denominator", "n")
            num = sum(counts[labels.index(l)] for l in num_labels)
            if include_unknown:
                num += t["unknown"]
            den = t["eligible"] if den_kind == "eligible" else sum(counts)
            return _finish(ppm(num, den), unit, den)
        return None, "UNSUPPORTED"
    except (ValueError, IndexError):
        return None, "UNSUPPORTED"


def _finish(v: Optional[Decimal], unit: str, n: int) -> Tuple[Optional[int], str]:
    if v is None:
        return None, "UNDEFINED"
    if unit in ("MICROBIT", "PPM"):
        return quantize_micro(v), "VALID"
    return int(v), "VALID"


def recompute(descriptor: Dict[str, Any], manifest_doc: Dict[str, Any]) -> Dict[str, Any]:
    man = Manifest(manifest_doc)
    d_hash, mid = measure_id(descriptor)
    declared = manifest_doc.get("measureId")
    results = []
    values, validity = [], []
    for m in descriptor["metrics"]:
        v, val = compute_metric(m, man)
        results.append({"metricId": m["id"], "value": v, "validity": val})
        values.append(0 if v is None else int(v))
        validity.append(VALIDITY[val])
    return {
        "descriptorHash": hex32(d_hash),
        "measureId": hex32(mid),
        "measureIdMatchesManifest": (declared is None) or (declared.lower() == hex32(mid)),
        "countsCommitment": hex32(man.counts_commitment()),
        "evidenceCommitment": hex32(man.evidence_commitment()),
        "resultsCommitment": hex32(results_commitment(mid, values, validity)),
        "values": values,
        "validity": validity,
        "results": results,
    }


# ----------------------------------------------------------------------------
# Comparison (ERC Section 8)
# ----------------------------------------------------------------------------

REASON = {
    "SEMANTIC_CONFLICT": 0x0101, "UNIT_CONFLICT": 0x0102, "TARGET_CONFLICT": 0x0103,
    "SCOPE_RULE_DIFFERS": 0x0104, "QUESTION_NOT_ANSWERABLE": 0x0105,
    "EVIDENCE_MISSING": 0x0201, "NO_COMMON_STRATUM": 0x0202, "ALGORITHM_UNSUPPORTED": 0x0203,
    "CLOCK_NOT_ALIGNED": 0x0204, "MATERIAL_UNAVAILABLE": 0x0205, "PRECISION_INSUFFICIENT": 0x0206,
    "VALUE_UNDEFINED": 0x0207,
    "STANDARDIZED_WEIGHTS": 0x0301, "COMMON_SCOPE_REPLAY": 0x0302, "VERSIONED_MAPPING": 0x0303,
}


def compare(descriptor: Dict[str, Any], left_doc: Dict[str, Any], right_doc: Dict[str, Any], policy: Dict[str, Any]) -> Dict[str, Any]:
    """Per-metric verdicts. Direction is right minus left. The policy says which factors may differ,
    which are controls, and which adjustment (if any) each metric uses."""
    if policy.get("format") != "sef:comparison-policy/v1":
        raise ValueError("not a comparison policy")
    left, right = recompute(descriptor, left_doc), recompute(descriptor, right_doc)
    lman, rman = Manifest(left_doc), Manifest(right_doc)
    same_scope = left_doc.get("scopeRuleHash", "").lower() == right_doc.get("scopeRuleHash", "").lower()
    per_metric = policy.get("perMetric", {})
    default_mode = policy.get("defaultMode", "DIRECT")
    out = []
    for idx, m in enumerate(descriptor["metrics"]):
        rule = per_metric.get(m["id"], {"mode": default_mode})
        mode = rule.get("mode", default_mode)
        lv, rv = left["results"][idx], right["results"][idx]
        entry: Dict[str, Any] = {"metricId": m["id"], "verdict": None, "reasonCode": 0, "delta": 0, "deltaValidity": "NONE", "adjustment": None}
        if mode == "EXCLUDE":
            entry.update(verdict="INCOMPARABLE", reasonCode=REASON["QUESTION_NOT_ANSWERABLE"])
        elif lv["validity"] == "UNSUPPORTED" or rv["validity"] == "UNSUPPORTED":
            entry.update(verdict="INSUFFICIENT", reasonCode=REASON["ALGORITHM_UNSUPPORTED"])
        elif lv["validity"] != "VALID" or rv["validity"] != "VALID":
            code = REASON["VALUE_UNDEFINED"] if "UNDEFINED" in (lv["validity"], rv["validity"]) else REASON["EVIDENCE_MISSING"]
            entry.update(verdict="INSUFFICIENT", reasonCode=code)
        elif mode == "DIRECT":
            if not same_scope:
                entry.update(verdict="INCOMPARABLE", reasonCode=REASON["SCOPE_RULE_DIFFERS"])
            else:
                entry.update(verdict="DIRECT", delta=_delta(m, lman, rman, lv, rv), deltaValidity="VALID")
        elif mode == "ADJUSTED":
            adj = rule.get("adjustment", {})
            kind = adj.get("kind")
            if kind == "standardized-weights":
                table = m.get("input", {}).get("table")
                dec = composition_decomposition(lman.joint(table), rman.joint(table), adj.get("weights"))
                if dec["missingStrata"]:
                    entry.update(verdict="INSUFFICIENT", reasonCode=REASON["NO_COMMON_STRATUM"], adjustment={"missingStrata": dec["missingStrata"]})
                else:
                    entry.update(verdict="ADJUSTED", reasonCode=REASON["STANDARDIZED_WEIGHTS"], delta=dec["standardDelta"], deltaValidity="VALID",
                                 adjustment={"kind": kind, "weights": list(adj.get("weights")), "decomposition": dec})
            elif kind == "common-scope-replay":
                entry.update(verdict="ADJUSTED", reasonCode=REASON["COMMON_SCOPE_REPLAY"], delta=_delta(m, lman, rman, lv, rv), deltaValidity="VALID",
                             adjustment={"kind": kind, "replayRef": adj.get("replayRef")})
            else:
                entry.update(verdict="INSUFFICIENT", reasonCode=REASON["ALGORITHM_UNSUPPORTED"])
        else:
            entry.update(verdict="INSUFFICIENT", reasonCode=REASON["ALGORITHM_UNSUPPORTED"])
        out.append(entry)
    return {"left": left, "right": right, "sameScopeRule": same_scope, "metrics": out,
            "policyHash": hex32(sha256(jcs(policy)))}


def _delta(metric: Dict[str, Any], lman: Manifest, rman: Manifest, lv: Dict[str, Any], rv: Dict[str, Any]) -> int:
    """Unrounded right minus left, quantized once. Falls back to the difference of quantized values only
    for plain integer units, where no rounding happened."""
    unit = metric["unit"]
    if unit not in ("MICROBIT", "PPM"):
        return int(rv["value"]) - int(lv["value"])
    lraw = _raw(metric, lman)
    rraw = _raw(metric, rman)
    return quantize_micro(rraw - lraw)


def _raw(metric: Dict[str, Any], man: Manifest) -> Decimal:
    inp = metric.get("input", {})
    table, q, algo = inp.get("table"), inp.get("quantity"), metric["algorithm"]
    if algo == "sef:joint-counts/v1":
        if len(man.tables[table]["shape"]) == 2:
            jt = man.joint(table)
            fn = {"h-rows": jt.h_rows, "h-cols": jt.h_cols, "h-joint": jt.h_joint, "h-cols-given-rows": jt.h_cols_given_rows,
                  "h-rows-given-cols": jt.h_rows_given_cols, "mi": jt.mi, "u-rows-from-cols": jt.u_rows_from_cols,
                  "u-cols-from-rows": jt.u_cols_from_rows, "h-rows-normalized": jt.normalized_rows,
                  "h-cols-normalized": jt.normalized_cols, "mismatch": lambda: jt.mismatch(man.target_map(table))}
            return fn[q]()
        counts, k, _ = man.histogram(table)
        if q == "h":
            return entropy_bits(counts)
        if q == "h-normalized":
            return entropy_bits(counts) / _log2(Decimal(k))
    if algo == "sef:share/v1":
        counts, k, labels = man.histogram(table)
        t = man.tables[table]
        num = sum(counts[labels.index(l)] for l in inp.get("numerator", []))
        if inp.get("includeUnknown"):
            num += t["unknown"]
        den = t["eligible"] if inp.get("denominator", "n") == "eligible" else sum(counts)
        return ppm(num, den)
    raise ValueError("unsupported")


# ----------------------------------------------------------------------------
# Vector runner (the advisor's design fixtures)
# ----------------------------------------------------------------------------

def run_vectors(doc: Dict[str, Any]) -> Tuple[int, int, List[str]]:
    passed = failed = 0
    log: List[str] = []

    def check(name: str, got: Any, exp: Any) -> None:
        nonlocal passed, failed
        if got == exp:
            passed += 1
        else:
            failed += 1
            log.append(f"FAIL {name}: got {got}, expected {exp}")

    for i, h in enumerate(doc.get("histograms", [])):
        counts, e = h["counts"], h["expected"]
        n = sum(counts)
        hv = entropy_bits(counts)
        k = e["kDeclared"]
        check(f"hist[{i}].n", n, e["n"])
        check(f"hist[{i}].kObserved", sum(1 for c in counts if c > 0), e["kObserved"])
        check(f"hist[{i}].hMicrobit", quantize_micro(hv), e["hMicrobit"])
        norm = None if (hv is None or k <= 1) else hv / _log2(Decimal(k))
        check(f"hist[{i}].normalizedPpm", quantize_micro(norm), e["normalizedPpm"])
    for i, a in enumerate(doc.get("allocation", [])):
        jt, e = JointTable(a["table"]), a["expected"]
        check(f"alloc[{i}].hTask", quantize_micro(jt.h_rows()), e["hTaskMicrobit"])
        check(f"alloc[{i}].hRole", quantize_micro(jt.h_cols()), e["hRoleMicrobit"])
        check(f"alloc[{i}].hRoleGivenTask", quantize_micro(jt.h_cols_given_rows()), e["hRoleGivenTaskMicrobit"])
        check(f"alloc[{i}].hTaskGivenRole", quantize_micro(jt.h_rows_given_cols()), e["hTaskGivenRoleMicrobit"])
        check(f"alloc[{i}].mi", quantize_micro(jt.mi()), e["miMicrobit"])
        check(f"alloc[{i}].uTaskFromRole", quantize_micro(jt.u_rows_from_cols()), e["uTaskFromRolePpm"])
        check(f"alloc[{i}].mismatch", quantize_micro(jt.mismatch()), e["mismatchPpm"])
    for i, p in enumerate(doc.get("paired", [])):
        got, e = paired_decomposition(JointTable(p["table"])), p["expected"]
        for k2 in ("forwardMicrobit", "backwardMicrobit", "netMicrobit"):
            check(f"paired[{i}].{k2}", got[k2], e[k2])
    c = doc.get("composition")
    if c:
        got = composition_decomposition(JointTable(c["table0"]), JointTable(c["table1"]), c.get("standardWeights"))
        for k2, v in c["expectedMicrobits"].items():
            check(f"composition.{k2}", got[k2], v)
    for i, p in enumerate(doc.get("propagation", [])):
        e = p["expected"]
        if "versions" in p:
            labels = sorted(set(p["versions"]) | {p["target"]})
            counts = [sum(1 for v in p["versions"] if v == l) for l in labels]
            check(f"prop[{i}].hVersion", quantize_micro(entropy_bits(counts)), e["hVersionMicrobit"])
            check(f"prop[{i}].targetCoverage", quantize_micro(ppm(counts[labels.index(p["target"])], sum(counts))), e["targetCoveragePpm"])
        else:
            due = p["due"]
            check(f"prop[{i}].lower", quantize_micro(ppm(p["onTime"], due)), e["lowerPpm"])
            check(f"prop[{i}].upper", quantize_micro(ppm(p["onTime"] + p["unknown"], due)), e["upperPpm"])
    return passed, failed, log


# ----------------------------------------------------------------------------
# CLI
# ----------------------------------------------------------------------------

def _load(path: str) -> Dict[str, Any]:
    with open(path, "r", encoding="utf-8") as f:
        return json.load(f)


def main(argv: Optional[Sequence[str]] = None) -> int:
    ap = argparse.ArgumentParser(description="SEF recomputation client (Python)")
    sub = ap.add_subparsers(dest="cmd", required=True)
    v = sub.add_parser("vectors"); v.add_argument("path")
    r = sub.add_parser("recompute"); r.add_argument("--measure", required=True); r.add_argument("--manifest", required=True); r.add_argument("--json", action="store_true")
    c = sub.add_parser("compare"); c.add_argument("--measure", required=True); c.add_argument("--left", required=True); c.add_argument("--right", required=True); c.add_argument("--policy", required=True); c.add_argument("--json", action="store_true")
    m = sub.add_parser("measure-id"); m.add_argument("--measure", required=True)
    args = ap.parse_args(argv)

    if args.cmd == "vectors":
        passed, failed, log = run_vectors(_load(args.path))
        for line in log:
            print(line)
        print(f"vectors: {passed} passed, {failed} failed")
        return 0 if failed == 0 else 1
    if args.cmd == "recompute":
        out = recompute(_load(args.measure), _load(args.manifest))
        print(json.dumps(out, indent=None if args.json else 2))
        return 0
    if args.cmd == "compare":
        out = compare(_load(args.measure), _load(args.left), _load(args.right), _load(args.policy))
        print(json.dumps(out, indent=None if args.json else 2))
        return 0
    if args.cmd == "measure-id":
        d_hash, mid = measure_id(_load(args.measure))
        print(json.dumps({"descriptorHash": hex32(d_hash), "measureId": hex32(mid)}))
        return 0
    return 2


if __name__ == "__main__":
    sys.exit(main())
