#!/usr/bin/env ts-node
// SPDX-License-Identifier: CC0-1.0
/**
 * Swarm Entropy Framework — TypeScript recomputation client (reference v0.1.0).
 *
 * Independent of the Python client: different language, different arithmetic (IEEE doubles with
 * explicit tie handling instead of 40-digit decimals), different ABI/keccak library (ethers v6).
 * Both clients must agree on every vector under assets/erc-8568/vectors/.
 *
 * Commands:
 *   vectors    <math-vectors.json>
 *   recompute  --measure <descriptor.json> --manifest <observation.json>
 *   compare    --measure <descriptor.json> --left <a.json> --right <b.json> --policy <policy.json>
 *   measure-id --measure <descriptor.json>
 */
import * as fs from "fs";
import { AbiCoder, keccak256, sha256, toUtf8Bytes } from "ethers";

const coder = AbiCoder.defaultAbiCoder();
const MICRO = 1e6;

// ---------------------------------------------------------------------------
// Numeric core
// ---------------------------------------------------------------------------

export function entropyBits(counts: number[]): number | null {
  let n = 0;
  for (const c of counts) {
    if (c < 0 || !Number.isInteger(c)) throw new Error("counts must be non-negative integers");
    n += c;
  }
  if (n === 0) return null;
  let h = 0;
  for (const c of counts) if (c > 0) h -= (c / n) * Math.log2(c / n);
  return h;
}

/** x * 1e6 rounded to the nearest integer, ties to even. A tie is detected within 1e-9 of .5 so that
 *  values that are exact in rational arithmetic but carry double rounding noise are treated as ties. */
export function quantizeMicro(x: number | null): number | null {
  if (x === null) return null;
  const scaled = x * MICRO;
  const floor = Math.floor(scaled);
  const frac = scaled - floor;
  if (Math.abs(frac - 0.5) < 1e-9) return floor % 2 === 0 ? floor : floor + 1;
  return Math.round(scaled);
}

export class JointTable {
  counts: number[][];
  n: number;
  rowSums: number[];
  colSums: number[];
  kRows: number;
  kCols: number;
  constructor(counts: number[][], kRows?: number, kCols?: number) {
    if (counts.length === 0 || counts.some((r) => r.length !== counts[0].length)) throw new Error("ragged table");
    this.counts = counts.map((r) => r.map((c) => Number(c)));
    this.rowSums = this.counts.map((r) => r.reduce((a, b) => a + b, 0));
    this.colSums = this.counts[0].map((_, j) => this.counts.reduce((a, r) => a + r[j], 0));
    this.n = this.rowSums.reduce((a, b) => a + b, 0);
    this.kRows = kRows ?? this.counts.length;
    this.kCols = kCols ?? this.counts[0].length;
  }
  hRows() { return entropyBits(this.rowSums); }
  hCols() { return entropyBits(this.colSums); }
  hJoint() { return entropyBits(this.counts.flat()); }
  /** H(cols | rows) computed directly as the row-share-weighted sum of within-row entropies. */
  hColsGivenRows(): number | null {
    if (this.n === 0) return null;
    let h = 0;
    this.counts.forEach((row, i) => { const e = entropyBits(row); if (e !== null) h += (this.rowSums[i] / this.n) * e; });
    return h;
  }
  hRowsGivenCols(): number | null {
    if (this.n === 0) return null;
    let h = 0;
    this.colSums.forEach((s, j) => { if (s > 0) { const col = this.counts.map((r) => r[j]); h += (s / this.n) * (entropyBits(col) as number); } });
    return h;
  }
  mi(): number | null {
    if (this.n === 0) return null;
    // I(X;Z) = H(Z) - H(Z|X)
    return (this.hCols() as number) - (this.hColsGivenRows() as number);
  }
  uRowsFromCols(): number | null {
    const hr = this.hRows();
    if (hr === null || hr === 0) return null;
    return ((this.hRows() as number) - (this.hRowsGivenCols() as number)) / hr;
  }
  uColsFromRows(): number | null {
    const hc = this.hCols();
    if (hc === null || hc === 0) return null;
    return (this.mi() as number) / hc;
  }
  kObservedRows() { return this.rowSums.filter((s) => s > 0).length; }
  kObservedCols() { return this.colSums.filter((s) => s > 0).length; }
  normalizedRows(): number | null { const h = this.hRows(); return h === null || this.kRows <= 1 ? null : h / Math.log2(this.kRows); }
  normalizedCols(): number | null { const h = this.hCols(); return h === null || this.kCols <= 1 ? null : h / Math.log2(this.kCols); }
  mismatch(target?: Map<number, number>): number | null {
    if (this.n === 0) return null;
    let ok = 0;
    this.counts.forEach((row, i) => { const t = target ? target.get(i) : i; if (t !== undefined && t >= 0 && t < row.length) ok += row[t]; });
    return (this.n - ok) / this.n;
  }
}

export function compositionDecomposition(t0: JointTable, t1: JointTable, weights?: number[]) {
  if (t0.counts.length !== t1.counts.length) throw new Error("stratum count differs");
  const S = t0.counts.length;
  const out: Record<string, number | null | number[]> = { raw0: null, raw1: null, rawDelta: null, within: null, composition: null, standard0: null, standard1: null, standardDelta: null, missingStrata: [] };
  if (t0.n === 0 || t1.n === 0) { out.missingStrata = [...Array(S).keys()]; return out; }
  const p0 = t0.rowSums.map((s) => s / t0.n), p1 = t1.rowSums.map((s) => s / t1.n);
  const h0 = t0.counts.map((r) => entropyBits(r)), h1 = t1.counts.map((r) => entropyBits(r));
  const missing: number[] = [];
  let raw0 = 0, raw1 = 0, within = 0, comp = 0;
  for (let s = 0; s < S; s++) {
    if (h0[s] !== null) raw0 += p0[s] * (h0[s] as number);
    if (h1[s] !== null) raw1 += p1[s] * (h1[s] as number);
    if (h0[s] === null || h1[s] === null) { missing.push(s); continue; }
    within += ((p1[s] + p0[s]) / 2) * ((h1[s] as number) - (h0[s] as number));
    comp += (((h1[s] as number) + (h0[s] as number)) / 2) * (p1[s] - p0[s]);
  }
  out.raw0 = quantizeMicro(raw0); out.raw1 = quantizeMicro(raw1); out.rawDelta = quantizeMicro(raw1 - raw0);
  out.missingStrata = missing;
  if (missing.length === 0) { out.within = quantizeMicro(within); out.composition = quantizeMicro(comp); }
  if (weights) {
    if (weights.length !== S || weights.some((w) => w < 0)) throw new Error("bad weights");
    const tot = weights.reduce((a, b) => a + b, 0);
    if (tot === 0) throw new Error("bad weights");
    if (missing.length === 0) {
      let s0 = 0, s1 = 0;
      for (let s = 0; s < S; s++) { s0 += (weights[s] / tot) * (h0[s] as number); s1 += (weights[s] / tot) * (h1[s] as number); }
      out.standard0 = quantizeMicro(s0); out.standard1 = quantizeMicro(s1); out.standardDelta = quantizeMicro(s1 - s0);
    }
  }
  return out;
}

export function pairedDecomposition(t: JointTable) {
  const f = t.hColsGivenRows(), b = t.hRowsGivenCols();
  if (f === null || b === null) return { forwardMicrobit: null, backwardMicrobit: null, netMicrobit: null };
  return { forwardMicrobit: quantizeMicro(f), backwardMicrobit: quantizeMicro(b), netMicrobit: quantizeMicro(f - b) };
}

// ---------------------------------------------------------------------------
// Canonical encodings and identifiers
// ---------------------------------------------------------------------------

export const tag = (s: string) => keccak256(toUtf8Bytes(s));
export const TYPE_MEASURE = tag("sef.type.measure.v1");
export const COMMIT_COUNTS = tag("sef.commit.counts.v1");
export const COMMIT_EVIDENCE = tag("sef.commit.evidence.v1");
export const COMMIT_RESULTS = tag("sef.commit.results.v1");
export const UNIT_KINDS: Record<string, number> = { MICROBIT: 0, PPM: 1, COUNT: 2, BYTES: 3, SECONDS: 4 };
export const VALIDITY: Record<string, number> = { NOT_REPORTED: 0, VALID: 1, UNDEFINED: 2, INSUFFICIENT_PRECISION: 3, UNSUPPORTED: 4 };

/** RFC 8785 canonical JSON for the value types SEF documents use. */
export function jcs(v: any): string {
  if (v === null || typeof v === "boolean") return JSON.stringify(v);
  if (typeof v === "number") {
    if (!Number.isInteger(v) || Math.abs(v) >= 2 ** 53) throw new Error("only safe integers are allowed in SEF documents");
    return String(v);
  }
  if (typeof v === "string") return JSON.stringify(v);
  if (Array.isArray(v)) return "[" + v.map(jcs).join(",") + "]";
  if (typeof v === "object") {
    const keys = Object.keys(v).sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
    return "{" + keys.map((k) => JSON.stringify(k) + ":" + jcs(v[k])).join(",") + "}";
  }
  throw new Error("unsupported value");
}

export function measureId(descriptor: any): { descriptorHash: string; measureId: string } {
  const descriptorHash = sha256(toUtf8Bytes(jcs(descriptor)));
  const ids = descriptor.metrics.map((m: any) => tag(m.id));
  const algos = descriptor.metrics.map((m: any) => tag(m.algorithm));
  const units = descriptor.metrics.map((m: any) => UNIT_KINDS[m.unit]);
  const id = keccak256(coder.encode(["bytes32", "bytes32", "bytes32[]", "bytes32[]", "uint8[]"], [TYPE_MEASURE, descriptorHash, ids, algos, units]));
  return { descriptorHash, measureId: id };
}

export function tableHash(name: string, axes: [string, string[]][], shape: number[], flat: number[], eligible: number, unknown: number): string {
  const axisHashes = axes.map(([id, labels]) => keccak256(coder.encode(["bytes32", "bytes32"], [tag(id), keccak256(coder.encode(["string[]"], [labels]))])));
  return keccak256(coder.encode(["bytes32", "bytes32[]", "uint32[]", "uint64[]", "uint64", "uint64"], [tag(name), axisHashes, shape, flat, eligible, unknown]));
}
export const countsCommitment = (hashes: string[]) => keccak256(coder.encode(["bytes32", "bytes32[]"], [COMMIT_COUNTS, hashes]));
export function evidenceCommitment(items: { kind: string; digest: string }[]): string {
  const set = new Set(items.map((it) => keccak256(coder.encode(["bytes32", "bytes32"], [tag(it.kind), it.digest]))));
  const sorted = [...set].sort((a, b) => (BigInt(a) < BigInt(b) ? -1 : BigInt(a) > BigInt(b) ? 1 : 0));
  return keccak256(coder.encode(["bytes32", "bytes32[]"], [COMMIT_EVIDENCE, sorted]));
}
export const resultsCommitment = (mid: string, values: number[], validity: number[]) =>
  keccak256(coder.encode(["bytes32", "bytes32", "uint64[]", "uint8[]"], [COMMIT_RESULTS, mid, values, validity]));

// ---------------------------------------------------------------------------
// Manifest
// ---------------------------------------------------------------------------

interface TableRec { axes: string[]; shape: number[]; flat: number[]; eligible: number; unknown: number; target?: any }

export class Manifest {
  doc: any;
  axes: Record<string, string[]> = {};
  tables: Record<string, TableRec> = {};
  constructor(doc: any) {
    if (doc.format !== "sef:observation-manifest/v1") throw new Error("not an observation manifest");
    this.doc = doc;
    for (const [k, v] of Object.entries(doc.axes ?? {})) this.axes[k] = [...(v as string[])];
    for (const t of doc.tables ?? []) {
      const nested = Array.isArray(t.counts[0]);
      const shape = nested ? [t.counts.length, t.counts[0].length] : [t.counts.length];
      if (nested && t.counts.some((r: number[]) => r.length !== shape[1])) throw new Error("ragged table");
      const flat: number[] = nested ? t.counts.flat() : [...t.counts];
      if (t.axes.length !== shape.length) throw new Error(`table ${t.name}: axes/shape mismatch`);
      t.axes.forEach((a: string, i: number) => {
        if (!this.axes[a]) throw new Error(`table ${t.name}: unknown axis ${a}`);
        if (this.axes[a].length !== shape[i]) throw new Error(`table ${t.name}: axis ${a} label count mismatch`);
      });
      const observed = flat.reduce((a, b) => a + b, 0);
      const unknown = Number(t.unknown ?? 0);
      const eligible = Number(t.eligible ?? observed + unknown);
      if (eligible !== observed + unknown) throw new Error(`table ${t.name}: eligible != observed + unknown`);
      this.tables[t.name] = { axes: t.axes, shape, flat, eligible, unknown, target: t.target };
    }
  }
  joint(name: string): JointTable {
    const t = this.tables[name];
    if (t.shape.length !== 2) throw new Error("not 2-d");
    const rows: number[][] = [];
    for (let i = 0; i < t.shape[0]; i++) rows.push(t.flat.slice(i * t.shape[1], (i + 1) * t.shape[1]));
    return new JointTable(rows, this.axes[t.axes[0]].length, this.axes[t.axes[1]].length);
  }
  histogram(name: string): { counts: number[]; k: number; labels: string[] } {
    const t = this.tables[name];
    if (t.shape.length !== 1) throw new Error("not 1-d");
    const labels = this.axes[t.axes[0]];
    return { counts: t.flat, k: labels.length, labels };
  }
  targetMap(name: string): Map<number, number> | undefined {
    const t = this.tables[name];
    if (t.target === undefined || t.target === "diagonal") return undefined;
    const rows = this.axes[t.axes[0]], cols = this.axes[t.axes[1]];
    const m = new Map<number, number>();
    for (const [r, c] of Object.entries(t.target)) m.set(rows.indexOf(r), cols.indexOf(c as string));
    return m;
  }
  countsCommitment(): string {
    return countsCommitment(Object.entries(this.tables).map(([name, t]) => tableHash(name, t.axes.map((a) => [a, this.axes[a]] as [string, string[]]), t.shape, t.flat, t.eligible, t.unknown)));
  }
  evidenceCommitment(): string { return evidenceCommitment(this.doc.evidence ?? []); }
}

function rawMetric(metric: any, man: Manifest): number | null | undefined {
  const inp = metric.input ?? {};
  const table = inp.table;
  if (!table || !man.tables[table]) return undefined; // not reported
  const q = inp.quantity;
  if (metric.algorithm === "sef:joint-counts/v1") {
    if (man.tables[table].shape.length === 2) {
      const jt = man.joint(table);
      switch (q) {
        case "h-rows": return jt.hRows();
        case "h-cols": return jt.hCols();
        case "h-joint": return jt.hJoint();
        case "h-cols-given-rows": return jt.hColsGivenRows();
        case "h-rows-given-cols": return jt.hRowsGivenCols();
        case "mi": return jt.mi();
        case "u-rows-from-cols": return jt.uRowsFromCols();
        case "u-cols-from-rows": return jt.uColsFromRows();
        case "h-rows-normalized": return jt.normalizedRows();
        case "h-cols-normalized": return jt.normalizedCols();
        case "mismatch": return jt.mismatch(man.targetMap(table));
        case "k-observed-rows": return jt.kObservedRows();
        case "k-observed-cols": return jt.kObservedCols();
        case "n": return jt.n;
        default: throw new Error("unsupported");
      }
    }
    if (man.tables[table].shape.length === 1) {
      const { counts, k } = man.histogram(table);
      const n = counts.reduce((a, b) => a + b, 0);
      switch (q) {
        case "h": return entropyBits(counts);
        case "h-normalized": { const h = entropyBits(counts); return h === null || k <= 1 ? null : h / Math.log2(k); }
        case "k-observed": return counts.filter((c) => c > 0).length;
        case "n": return n;
        default: throw new Error("unsupported");
      }
    }
    throw new Error("unsupported");
  }
  if (metric.algorithm === "sef:share/v1") {
    const { counts, labels } = man.histogram(table);
    const t = man.tables[table];
    let num = (inp.numerator ?? []).reduce((a: number, l: string) => a + counts[labels.indexOf(l)], 0);
    if (inp.includeUnknown) num += t.unknown;
    const den = (inp.denominator ?? "n") === "eligible" ? t.eligible : counts.reduce((a, b) => a + b, 0);
    return den === 0 ? null : num / den;
  }
  throw new Error("unsupported");
}

export function computeMetric(metric: any, man: Manifest): { value: number | null; validity: string } {
  let raw: number | null | undefined;
  try { raw = rawMetric(metric, man); } catch { return { value: null, validity: "UNSUPPORTED" }; }
  if (raw === undefined) return { value: null, validity: "NOT_REPORTED" };
  if (raw === null) return { value: null, validity: "UNDEFINED" };
  const v = metric.unit === "MICROBIT" || metric.unit === "PPM" ? quantizeMicro(raw) : Math.trunc(raw);
  return { value: v, validity: "VALID" };
}

export function recompute(descriptor: any, manifestDoc: any) {
  const man = new Manifest(manifestDoc);
  const { descriptorHash, measureId: mid } = measureId(descriptor);
  const results = descriptor.metrics.map((m: any) => ({ metricId: m.id, ...computeMetric(m, man) }));
  const values = results.map((r: any) => (r.value === null ? 0 : r.value));
  const validity = results.map((r: any) => VALIDITY[r.validity]);
  return {
    descriptorHash, measureId: mid,
    measureIdMatchesManifest: manifestDoc.measureId === undefined || String(manifestDoc.measureId).toLowerCase() === mid,
    countsCommitment: man.countsCommitment(), evidenceCommitment: man.evidenceCommitment(),
    resultsCommitment: resultsCommitment(mid, values, validity), values, validity, results,
  };
}

// ---------------------------------------------------------------------------
// Comparison
// ---------------------------------------------------------------------------

export const REASON: Record<string, number> = {
  SEMANTIC_CONFLICT: 0x0101, UNIT_CONFLICT: 0x0102, TARGET_CONFLICT: 0x0103, SCOPE_RULE_DIFFERS: 0x0104, QUESTION_NOT_ANSWERABLE: 0x0105,
  EVIDENCE_MISSING: 0x0201, NO_COMMON_STRATUM: 0x0202, ALGORITHM_UNSUPPORTED: 0x0203, CLOCK_NOT_ALIGNED: 0x0204, MATERIAL_UNAVAILABLE: 0x0205,
  PRECISION_INSUFFICIENT: 0x0206, VALUE_UNDEFINED: 0x0207,
  STANDARDIZED_WEIGHTS: 0x0301, COMMON_SCOPE_REPLAY: 0x0302, VERSIONED_MAPPING: 0x0303,
};

export function compare(descriptor: any, leftDoc: any, rightDoc: any, policy: any) {
  if (policy.format !== "sef:comparison-policy/v1") throw new Error("not a comparison policy");
  const left = recompute(descriptor, leftDoc), right = recompute(descriptor, rightDoc);
  const lman = new Manifest(leftDoc), rman = new Manifest(rightDoc);
  const sameScope = String(leftDoc.scopeRuleHash ?? "").toLowerCase() === String(rightDoc.scopeRuleHash ?? "").toLowerCase();
  const perMetric = policy.perMetric ?? {};
  const metrics = descriptor.metrics.map((m: any, idx: number) => {
    const rule = perMetric[m.id] ?? { mode: policy.defaultMode ?? "DIRECT" };
    const mode = rule.mode ?? policy.defaultMode ?? "DIRECT";
    const lv = left.results[idx], rv = right.results[idx];
    const e: any = { metricId: m.id, verdict: null, reasonCode: 0, delta: 0, deltaValidity: "NONE", adjustment: null };
    const delta = () => {
      if (m.unit !== "MICROBIT" && m.unit !== "PPM") return (rv.value as number) - (lv.value as number);
      return quantizeMicro((rawMetric(m, rman) as number) - (rawMetric(m, lman) as number));
    };
    if (mode === "EXCLUDE") Object.assign(e, { verdict: "INCOMPARABLE", reasonCode: REASON.QUESTION_NOT_ANSWERABLE });
    else if (lv.validity === "UNSUPPORTED" || rv.validity === "UNSUPPORTED") Object.assign(e, { verdict: "INSUFFICIENT", reasonCode: REASON.ALGORITHM_UNSUPPORTED });
    else if (lv.validity !== "VALID" || rv.validity !== "VALID") Object.assign(e, { verdict: "INSUFFICIENT", reasonCode: lv.validity === "UNDEFINED" || rv.validity === "UNDEFINED" ? REASON.VALUE_UNDEFINED : REASON.EVIDENCE_MISSING });
    else if (mode === "DIRECT") {
      if (!sameScope) Object.assign(e, { verdict: "INCOMPARABLE", reasonCode: REASON.SCOPE_RULE_DIFFERS });
      else Object.assign(e, { verdict: "DIRECT", delta: delta(), deltaValidity: "VALID" });
    } else if (mode === "ADJUSTED") {
      const adj = rule.adjustment ?? {};
      if (adj.kind === "standardized-weights") {
        const dec = compositionDecomposition(lman.joint(m.input.table), rman.joint(m.input.table), adj.weights);
        if ((dec.missingStrata as number[]).length) Object.assign(e, { verdict: "INSUFFICIENT", reasonCode: REASON.NO_COMMON_STRATUM, adjustment: { missingStrata: dec.missingStrata } });
        else Object.assign(e, { verdict: "ADJUSTED", reasonCode: REASON.STANDARDIZED_WEIGHTS, delta: dec.standardDelta, deltaValidity: "VALID", adjustment: { kind: adj.kind, weights: adj.weights, decomposition: dec } });
      } else if (adj.kind === "common-scope-replay") {
        Object.assign(e, { verdict: "ADJUSTED", reasonCode: REASON.COMMON_SCOPE_REPLAY, delta: delta(), deltaValidity: "VALID", adjustment: { kind: adj.kind, replayRef: adj.replayRef } });
      } else Object.assign(e, { verdict: "INSUFFICIENT", reasonCode: REASON.ALGORITHM_UNSUPPORTED });
    } else Object.assign(e, { verdict: "INSUFFICIENT", reasonCode: REASON.ALGORITHM_UNSUPPORTED });
    return e;
  });
  return { left, right, sameScopeRule: sameScope, metrics, policyHash: sha256(toUtf8Bytes(jcs(policy))) };
}

// ---------------------------------------------------------------------------
// Vectors
// ---------------------------------------------------------------------------

export function runVectors(doc: any): { passed: number; failed: number; log: string[] } {
  let passed = 0, failed = 0; const log: string[] = [];
  const check = (name: string, got: any, exp: any) => { if (got === exp) passed++; else { failed++; log.push(`FAIL ${name}: got ${got}, expected ${exp}`); } };
  (doc.histograms ?? []).forEach((h: any, i: number) => {
    const n = h.counts.reduce((a: number, b: number) => a + b, 0);
    const hv = entropyBits(h.counts);
    check(`hist[${i}].n`, n, h.expected.n);
    check(`hist[${i}].kObserved`, h.counts.filter((c: number) => c > 0).length, h.expected.kObserved);
    check(`hist[${i}].hMicrobit`, quantizeMicro(hv), h.expected.hMicrobit);
    check(`hist[${i}].normalizedPpm`, quantizeMicro(hv === null || h.expected.kDeclared <= 1 ? null : hv / Math.log2(h.expected.kDeclared)), h.expected.normalizedPpm);
  });
  (doc.allocation ?? []).forEach((a: any, i: number) => {
    const jt = new JointTable(a.table), e = a.expected;
    check(`alloc[${i}].hTask`, quantizeMicro(jt.hRows()), e.hTaskMicrobit);
    check(`alloc[${i}].hRole`, quantizeMicro(jt.hCols()), e.hRoleMicrobit);
    check(`alloc[${i}].hRoleGivenTask`, quantizeMicro(jt.hColsGivenRows()), e.hRoleGivenTaskMicrobit);
    check(`alloc[${i}].hTaskGivenRole`, quantizeMicro(jt.hRowsGivenCols()), e.hTaskGivenRoleMicrobit);
    check(`alloc[${i}].mi`, quantizeMicro(jt.mi()), e.miMicrobit);
    check(`alloc[${i}].uTaskFromRole`, quantizeMicro(jt.uRowsFromCols()), e.uTaskFromRolePpm);
    check(`alloc[${i}].mismatch`, quantizeMicro(jt.mismatch()), e.mismatchPpm);
  });
  (doc.paired ?? []).forEach((p: any, i: number) => {
    const got: any = pairedDecomposition(new JointTable(p.table));
    for (const k of ["forwardMicrobit", "backwardMicrobit", "netMicrobit"]) check(`paired[${i}].${k}`, got[k], p.expected[k]);
  });
  if (doc.composition) {
    const got: any = compositionDecomposition(new JointTable(doc.composition.table0), new JointTable(doc.composition.table1), doc.composition.standardWeights);
    for (const [k, v] of Object.entries(doc.composition.expectedMicrobits)) check(`composition.${k}`, got[k], v);
  }
  (doc.propagation ?? []).forEach((p: any, i: number) => {
    if (p.versions) {
      const labels = [...new Set<number>([...p.versions, p.target])].sort((a, b) => a - b);
      const counts = labels.map((l) => p.versions.filter((v: number) => v === l).length);
      check(`prop[${i}].hVersion`, quantizeMicro(entropyBits(counts)), p.expected.hVersionMicrobit);
      check(`prop[${i}].targetCoverage`, quantizeMicro(counts[labels.indexOf(p.target)] / counts.reduce((a, b) => a + b, 0)), p.expected.targetCoveragePpm);
    } else {
      check(`prop[${i}].lower`, quantizeMicro(p.onTime / p.due), p.expected.lowerPpm);
      check(`prop[${i}].upper`, quantizeMicro((p.onTime + p.unknown) / p.due), p.expected.upperPpm);
    }
  });
  return { passed, failed, log };
}

// ---------------------------------------------------------------------------
// CLI
// ---------------------------------------------------------------------------

function arg(args: string[], name: string): string | undefined { const i = args.indexOf(name); return i >= 0 ? args[i + 1] : undefined; }
const load = (p: string) => JSON.parse(fs.readFileSync(p, "utf8"));

if (require.main === module) {
  const [cmd, ...rest] = process.argv.slice(2);
  if (cmd === "vectors") {
    const r = runVectors(load(rest[0]));
    r.log.forEach((l) => console.log(l));
    console.log(`vectors: ${r.passed} passed, ${r.failed} failed`);
    process.exit(r.failed ? 1 : 0);
  } else if (cmd === "recompute") {
    console.log(JSON.stringify(recompute(load(arg(rest, "--measure")!), load(arg(rest, "--manifest")!)), null, rest.includes("--json") ? 0 : 2));
  } else if (cmd === "compare") {
    console.log(JSON.stringify(compare(load(arg(rest, "--measure")!), load(arg(rest, "--left")!), load(arg(rest, "--right")!), load(arg(rest, "--policy")!)), null, rest.includes("--json") ? 0 : 2));
  } else if (cmd === "measure-id") {
    console.log(JSON.stringify(measureId(load(arg(rest, "--measure")!))));
  } else {
    console.error("usage: sef-recompute.ts vectors|recompute|compare|measure-id ...");
    process.exit(2);
  }
}
