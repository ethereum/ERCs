// Pure model of the hegota-devnet-2 frame rules used by the bootstrap first spend.
// No dependencies, runs unchanged in Node and in a browser. Gas values are MODELLED from the
// EIP-8141 formulas with FRAME_TX_INTRINSIC_COST = 9000. Nothing here was measured on a chain.
export const DEVNET = "hegota-devnet-2";
export const RULES = {
  source: "ACDT 109 decision: Frame TX target field: always require explicit address; empty target (maps to sender) disallowed",
  FRAME_TX_INTRINSIC_COST: 9000,
  FRAME_TX_INTRINSIC_COST_PREVIOUS: 12000,
  FRAME_TX_PER_FRAME_COST: 475,
  STANDARD_TOKEN_COST: 4,
  FLOOR_GAS_PER_BYTE: 64,
  TX_VALUE_COST: 6000,
  MAX_FRAMES: 64,
};
export const MODE = { DEFAULT: 0, VERIFY: 1, SENDER: 2, PROOF: 3 };
export const APPROVE_EXECUTION = 0x2;
export const ATOMIC_BATCH = 0x4;
const ZERO20 = "0x" + "00".repeat(20);

export const unhex = (h) => {
  if (typeof h !== "string" || !/^0x([0-9a-fA-F]{2})*$/.test(h)) throw new Error("bad hex");
  const o = new Uint8Array((h.length - 2) / 2);
  for (let i = 0; i < o.length; i++) o[i] = parseInt(h.slice(2 + 2 * i, 4 + 2 * i), 16);
  return o;
};
export const dataBytes = (d) => (typeof d === "string" ? unhex(d) : new Uint8Array(d.len).fill(parseInt(d.fill, 16)));

// ---- minimal RLP (byte strings and lists, integers as big-endian without leading zeros)
const cat = (...a) => { const n = a.reduce((s, x) => s + x.length, 0), o = new Uint8Array(n); let p = 0; for (const x of a) { o.set(x, p); p += x.length; } return o; };
const lenPrefix = (len, off) => {
  if (len < 56) return Uint8Array.of(off + len);
  const b = []; for (let l = len; l > 0; l = Math.floor(l / 256)) b.unshift(l % 256);
  return Uint8Array.of(off + 55 + b.length, ...b);
};
export const rlp = (x) => {
  if (Array.isArray(x)) { const body = cat(...x.map(rlp)); return cat(lenPrefix(body.length, 0xc0), body); }
  if (typeof x === "bigint" || typeof x === "number") {
    let v = BigInt(x); const b = []; while (v > 0n) { b.unshift(Number(v & 255n)); v >>= 8n; } return rlp(Uint8Array.from(b));
  }
  if (x.length === 1 && x[0] < 0x80) return x;
  return cat(lenPrefix(x.length, 0x80), x);
};

// ---- target rules (ACDT 109). There is no sender fallback: an empty target is an error.
// target forms in fixtures: "0x" or null or missing = empty; "0x" + 20 bytes = explicit.
export function checkTarget(target) {
  if (target === undefined || target === null || target === "0x") return "empty_target";
  const b = unhex(target);
  if (b.length !== 20) return "bad_target_length";
  if (target.toLowerCase() === ZERO20) return "zero_target";
  return null;
}
// Returns the resolved target or throws; never returns the sender for an empty target.
export function resolveTarget(frame) {
  const e = checkTarget(frame.target);
  if (e) throw Object.assign(new Error(e), { code: e });
  return frame.target.toLowerCase();
}

export function encodeFrame(f) {
  return rlp([BigInt(f.mode), BigInt(f.flags), unhex(f.target ?? "0x"), [BigInt(f.limits.execution), BigInt(f.limits.state)], BigInt(f.value ?? 0), dataBytes(f.data ?? "0x")]);
}

// Validation of the frame list. Returns { ok: true, resolved: [...] } or { ok: false, code, frame }.
export function validateTx(tx) {
  const sender = tx.sender.toLowerCase();
  if (tx.frames.length === 0 || tx.frames.length > RULES.MAX_FRAMES) return { ok: false, code: "bad_frame_count", frame: -1 };
  const resolved = [];
  for (let i = 0; i < tx.frames.length; i++) {
    const f = tx.frames[i];
    const e = checkTarget(f.target);
    if (e) return { ok: false, code: e, frame: i };
    const t = f.target.toLowerCase();
    if (f.mode !== MODE.SENDER && BigInt(f.value ?? 0) !== 0n) return { ok: false, code: "value_in_non_sender_frame", frame: i };
    if (f.mode === MODE.PROOF) {
      if (i > 0 && tx.frames[i - 1].mode !== MODE.PROOF) return { ok: false, code: "proof_not_leading", frame: i };
      if (f.flags !== 0 || f.limits.state !== 0) return { ok: false, code: "bad_proof_frame", frame: i };
      const d = dataBytes(f.data);
      if (d.length < 64 || d.slice(0, 32).every((x) => x === 0)) return { ok: false, code: "bad_proof_frame", frame: i };
    }
    // Approval of execution needs the target to be tx.sender, written out explicitly.
    if ((f.flags & APPROVE_EXECUTION) && f.mode !== MODE.PROOF && t !== sender) return { ok: false, code: "approve_execution_target_not_sender", frame: i };
    resolved.push(t);
  }
  return { ok: true, resolved };
}

// ---- modelled gas (EIP-8141 formulas, intrinsic constant as a parameter)
const tokensIn = (d) => { let z = 0; for (const x of d) if (x === 0) z++; return z + (d.length - z) * 4; };
export function modelGas(tx, intrinsic = RULES.FRAME_TX_INTRINSIC_COST) {
  const sender = tx.sender.toLowerCase();
  let dataCost = 0, valueCost = 0, contentBytes = 0, execLimits = 0, stateLimits = 0;
  for (const f of tx.frames) {
    const d = dataBytes(f.data ?? "0x");
    const tokens = f.mode === MODE.PROOF ? tokensIn(d.slice(0, 64)) + (d.length - 64) * 4 : tokensIn(d);
    dataCost += RULES.STANDARD_TOKEN_COST * tokens;
    if (BigInt(f.value ?? 0) > 0n && f.target.toLowerCase() !== sender) valueCost += RULES.TX_VALUE_COST;
    contentBytes += encodeFrame(f).length;
    execLimits += f.limits.execution; stateLimits += f.limits.state;
  }
  const frameIntrinsic = intrinsic + tx.frames.length * RULES.FRAME_TX_PER_FRAME_COST + dataCost + valueCost;
  const floor = intrinsic + RULES.FLOOR_GAS_PER_BYTE * contentBytes;
  return {
    frame_tx_intrinsic_gas: frameIntrinsic,
    calldata_floor_gas: floor,
    standard_gas_limit: frameIntrinsic + execLimits + stateLimits,
    max_gas: Math.max(frameIntrinsic + execLimits + stateLimits, floor + stateLimits),
    content_bytes: contentBytes,
  };
}

// ---- case runner. Returns { ok, detail }. For negatives ok means rejected with the expected code.
export function runCase(c) {
  const tx = c.tx;
  if (c.kind === "negative") {
    const v = validateTx(tx);
    const same = !v.ok && v.code === c.expected.code && v.frame === c.expected.frame;
    let noFallback = true;
    if (c.expected.no_sender_fallback) {
      try { resolveTarget(tx.frames[c.expected.frame]); noFallback = false; } catch (e) { noFallback = e.code === c.expected.code; }
    }
    return { ok: same && noFallback, detail: v.ok ? "ACCEPTED (bad)" : `rejected ${v.code} at frame ${v.frame}${c.expected.no_sender_fallback ? ", no sender fallback" : ""}` };
  }
  const v = validateTx(tx);
  if (!v.ok) return { ok: false, detail: `rejected ${v.code} at frame ${v.frame}` };
  const bad = [];
  if (JSON.stringify(v.resolved) !== JSON.stringify(c.expected.resolved_targets)) bad.push("resolved_targets");
  const g = modelGas(tx);
  for (const k of Object.keys(g)) if (g[k] !== c.expected.gas_modelled_9000[k]) bad.push(`gas ${k}`);
  const old = modelGas(tx, RULES.FRAME_TX_INTRINSIC_COST_PREVIOUS);
  for (const k of ["frame_tx_intrinsic_gas", "calldata_floor_gas"]) if (old[k] !== c.expected.gas_modelled_12000[k]) bad.push(`old ${k}`);
  if (g.frame_tx_intrinsic_gas + 3000 !== old.frame_tx_intrinsic_gas) bad.push("delta");
  return { ok: bad.length === 0, detail: bad.length ? "mismatch: " + bad.join(", ") : `targets ok, intrinsic ${g.frame_tx_intrinsic_gas} modelled (was ${old.frame_tx_intrinsic_gas}), floor ${g.calldata_floor_gas}` };
}
