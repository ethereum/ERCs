// Pure model of a bootstrap receipt verifier. No dependencies, runs unchanged in Node and in a browser
// (needs globalThis.crypto.subtle, available on localhost). The receipt shape is a LOCAL MODEL for these
// vectors, not a protocol-defined object: it records what a client checks after the first spend of the
// PQ Stealth Account Bootstrap draft. Nothing here was read from a chain.
export const RECEIPT_VERSION = 1;
export const ZERO_RUNTIME_SHA = null;

export const REASONS = [
  "ok", "bad_receipt_shape", "wrong_chain", "receipt_id_mismatch", "replayed_receipt", "wrong_account",
  "frame_failed", "runtime_size_mismatch", "runtime_hash_mismatch", "wrong_recipient", "wrong_amount",
  "transfer_not_executed", "balance_delta_mismatch",
];

const enc = new TextEncoder();
const hex = (u8) => "0x" + [...u8].map((b) => b.toString(16).padStart(2, "0")).join("");
const unhex = (h) => {
  if (typeof h !== "string" || !/^0x([0-9a-fA-F]{2})*$/.test(h)) throw new Error("bad hex");
  const o = new Uint8Array((h.length - 2) / 2);
  for (let i = 0; i < o.length; i++) o[i] = parseInt(h.slice(2 + 2 * i, 4 + 2 * i), 16);
  return o;
};
export const sha256Hex = async (u8) => hex(new Uint8Array(await globalThis.crypto.subtle.digest("SHA-256", u8)));

// Canonical JSON: sorted keys, no whitespace. The receipt id commits to every field except `id`.
export const canonical = (x) => {
  if (Array.isArray(x)) return "[" + x.map(canonical).join(",") + "]";
  if (x && typeof x === "object") return "{" + Object.keys(x).sort().map((k) => JSON.stringify(k) + ":" + canonical(x[k])).join(",") + "}";
  return JSON.stringify(x);
};
export const receiptId = async (r) => { const { id, ...body } = r; return sha256Hex(enc.encode("pq-bootstrap-receipt/v1\n" + canonical(body))); };

const isAddr = (a) => typeof a === "string" && /^0x[0-9a-f]{40}$/.test(a);
const isDec = (s) => typeof s === "string" && /^(0|[1-9][0-9]*)$/.test(s);
function shapeOk(r) {
  return r && r.version === RECEIPT_VERSION && Number.isInteger(r.chain_id) && typeof r.id === "string" && /^0x[0-9a-f]{64}$/.test(r.id)
    && isAddr(r.sender) && Number.isInteger(r.nonce) && Array.isArray(r.frames) && r.frames.length > 0
    && r.frames.every((f) => Number.isInteger(f.index) && (f.status === 0 || f.status === 1) && Number.isInteger(f.gas_used))
    && r.account_code && Number.isInteger(r.account_code.runtime_size) && /^0x[0-9a-f]{64}$/.test(r.account_code.runtime_sha256)
    && r.transfer && isAddr(r.transfer.to) && isDec(r.transfer.amount)
    && isDec(r.transfer.recipient_balance_before) && isDec(r.transfer.recipient_balance_after);
}

// expect: { chain_id, account, recipient, amount, runtime_size, runtime_sha256, seen: [receipt ids already accepted] }
// Returns { ok, code, frame?, detail }. Check order is fixed so the reason code is unambiguous.
export async function verifyReceipt(r, expect, runtimeHex) {
  const no = (code, detail, frame) => ({ ok: false, code, detail, ...(frame === undefined ? {} : { frame }) });
  if (!shapeOk(r)) return no("bad_receipt_shape", "missing or malformed field");
  if (r.chain_id !== expect.chain_id) return no("wrong_chain", `receipt chain ${r.chain_id}, expected ${expect.chain_id}`);
  if ((await receiptId(r)) !== r.id) return no("receipt_id_mismatch", "id does not commit to the body");
  if ((expect.seen ?? []).includes(r.id)) return no("replayed_receipt", "receipt id already accepted");
  if (r.sender !== expect.account) return no("wrong_account", "sender is not the expected account");
  const failed = r.frames.find((f) => f.status !== 1);
  if (failed) return no("frame_failed", `frame ${failed.index} status ${failed.status}`, failed.index);
  if (r.account_code.runtime_size !== expect.runtime_size) return no("runtime_size_mismatch", `runtime ${r.account_code.runtime_size} B, pinned ${expect.runtime_size} B`);
  if (r.account_code.runtime_sha256 !== expect.runtime_sha256) return no("runtime_hash_mismatch", "runtime sha256 differs from the pinned value");
  if (runtimeHex !== undefined) { // optional: the full runtime was supplied, recompute size and hash from the bytes
    const b = unhex(runtimeHex);
    if (b.length !== expect.runtime_size) return no("runtime_size_mismatch", `supplied runtime is ${b.length} B, pinned ${expect.runtime_size} B`);
    if ((await sha256Hex(b)) !== r.account_code.runtime_sha256) return no("runtime_hash_mismatch", "supplied runtime does not hash to the receipt value");
  }
  if (r.transfer.to !== expect.recipient) return no("wrong_recipient", "transfer recipient differs");
  if (r.transfer.amount !== expect.amount) return no("wrong_amount", `amount ${r.transfer.amount}, expected ${expect.amount}`);
  // Transfer evidence: frame status alone is not proof. A caller guard (for example the SENDER guard) can stop
  // the value transfer while every frame still reports success, so the recipient balance delta must equal the amount.
  const delta = BigInt(r.transfer.recipient_balance_after) - BigInt(r.transfer.recipient_balance_before);
  if (delta === 0n) return no("transfer_not_executed", `all frames succeeded but recipient balance delta is 0, expected ${expect.amount}`);
  if (delta !== BigInt(expect.amount)) return no("balance_delta_mismatch", `recipient balance delta ${delta}, expected ${expect.amount}`);
  return { ok: true, code: "ok", detail: `${r.frames.length} frames ok, runtime ${r.account_code.runtime_size} B pinned, transfer ${r.transfer.amount} to expected recipient, balance delta matches` };
}

// Stateful acceptance: a receipt is accepted once; its id then joins the seen set.
export async function acceptReceipt(r, expect, seen, runtimeHex) {
  const v = await verifyReceipt(r, { ...expect, seen: [...seen] }, runtimeHex);
  if (v.ok) seen.add(r.id);
  return v;
}

// Case runner. ok means the verdict and reason code match the fixture.
export async function runCase(c, fx) {
  const expect = { ...fx.expect_defaults, ...(c.expect ?? {}), seen: c.seen ?? [] };
  const v = await verifyReceipt(c.receipt, expect, c.runtime_hex ?? fx.runtime.hex);
  const same = v.ok === (c.expected.verdict === "accept") && v.code === c.expected.reason && (c.expected.frame === undefined || v.frame === c.expected.frame);
  return { ok: same, detail: v.ok ? `accepted: ${v.detail}` : `rejected ${v.code}${v.frame === undefined ? "" : " at frame " + v.frame}: ${v.detail}` };
}

// Deliberately WEAK check kept only as a regression oracle: it trusts frame status and the declared transfer.
// It accepts a receipt whose transfer was blocked by a caller guard. Never use it as a verifier.
export function statusOnlyAccepts(r, expect) {
  return !!r && r.chain_id === expect.chain_id && r.sender === expect.account && r.frames.every((f) => f.status === 1)
    && r.transfer.to === expect.recipient && r.transfer.amount === expect.amount;
}
