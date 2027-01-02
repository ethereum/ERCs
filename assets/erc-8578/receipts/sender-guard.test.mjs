// Regression for the negative vector reported by the GHOST wallet author on ERCs pull 2406:
// every frame reports success, the SENDER caller guard stopped the transfer, the balance delta is zero.
// A status-only check wrongly accepts it; the evidence check must reject it. Plain node:assert, no deps.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { verifyReceipt, statusOnlyAccepts, runCase } from "./core.mjs";
const fx = JSON.parse(readFileSync(new URL("./fixtures.json", import.meta.url), "utf8"));
const get = (id) => fx.cases.find((c) => c.id === id);
const exp = (c) => ({ ...fx.expect_defaults, ...(c.expect ?? {}), seen: c.seen ?? [] });
let n = 0;
for (const id of ["neg-sender-guard-all-frames-success-zero-delta", "neg-sender-guard-sponsored-zero-delta"]) {
  const c = get(id);
  assert.ok(c.receipt.frames.every((f) => f.status === 1), `${id}: every frame reports success`);
  assert.equal(c.receipt.transfer.recipient_balance_after, c.receipt.transfer.recipient_balance_before, `${id}: delta is zero`);
  assert.equal(statusOnlyAccepts(c.receipt, exp(c)), true, `${id}: a status-only check WRONGLY accepts this receipt`); n++;
  const v = await verifyReceipt(c.receipt, exp(c), fx.runtime.hex);
  assert.equal(v.ok, false); assert.equal(v.code, "transfer_not_executed"); n++;
  assert.ok((await runCase(c, fx)).ok); n++;
}
// the real positives still pass the evidence check and the status-only check agrees on them
for (const c of fx.cases.filter((k) => k.kind === "positive")) {
  assert.equal(statusOnlyAccepts(c.receipt, exp(c)), true);
  assert.equal((await verifyReceipt(c.receipt, exp(c), c.runtime_hex ?? fx.runtime.hex)).ok, true); n += 2;
}
// exact accounting: a nonzero but wrong delta is rejected too, and an exact runtime pin still applies
for (const id of ["neg-delta-partial", "neg-delta-excess", "neg-delta-negative"]) {
  const c = get(id); assert.equal(statusOnlyAccepts(c.receipt, exp(c)), true);
  assert.equal((await verifyReceipt(c.receipt, exp(c), fx.runtime.hex)).code, "balance_delta_mismatch"); n += 2;
}
console.log(`sender-guard regression ok: ${n} assertions, status-only wrongly accepts the guard case, evidence check rejects it`);
