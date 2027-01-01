// Meta-test: tampering with fixtures or receipts must be detected, replay must be stateful,
// every reason code must be exercised, and the generator must be deterministic.
import { readFileSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { runCase, verifyReceipt, acceptReceipt, receiptId, REASONS } from "./core.mjs";
const path = new URL("./fixtures.json", import.meta.url);
const raw = readFileSync(path, "utf8");
const fx = JSON.parse(raw);
let bad = 0, n = 0;
const miss = (m) => { bad++; console.log("NOT DETECTED " + m); };
const base = (c) => ({ ...fx.expect_defaults, ...(c.expect ?? {}), seen: c.seen ?? [] });

// 1. expectation tampering: a wrong verdict, reason or frame in the fixture must make the case fail
for (const c of fx.cases) {
  const t = structuredClone(c); t.expected.reason = c.expected.reason === "ok" ? "wrong_amount" : "ok"; n++;
  if ((await runCase(t, fx)).ok) miss(`${c.id} reason`);
  const v = structuredClone(c); v.expected.verdict = c.expected.verdict === "accept" ? "reject" : "accept"; n++;
  if ((await runCase(v, fx)).ok) miss(`${c.id} verdict`);
  if (c.expected.frame !== undefined) { const f = structuredClone(c); f.expected.frame += 1; n++; if ((await runCase(f, fx)).ok) miss(`${c.id} frame`); }
}
// 2. every positive: any single edit of a committed field without re-hashing is rejected as receipt_id_mismatch
const pos = fx.cases.filter((c) => c.kind === "positive" && !c.seen);
for (const c of pos) {
  const edits = {
    nonce: (r) => { r.nonce += 1; }, payer: (r) => { r.payer = "0x" + "99".repeat(20); }, layout: (r) => { r.layout += "x"; },
    amount: (r) => { r.transfer.amount = "1"; }, to: (r) => { r.transfer.to = "0x" + "99".repeat(20); },
    bal: (r) => { r.transfer.recipient_balance_after = "1"; }, size: (r) => { r.account_code.runtime_size += 1; }, sha: (r) => { r.account_code.runtime_sha256 = "0x" + "00".repeat(32); },
    gas: (r) => { r.frames[0].gas_used += 1; }, frames: (r) => { r.frames.pop(); },
  };
  for (const [k, f] of Object.entries(edits)) {
    const r = structuredClone(c.receipt); f(r); n++;
    const v = await verifyReceipt(r, base(c), c.runtime_hex ?? fx.runtime.hex);
    if (v.ok || v.code !== "receipt_id_mismatch") miss(`${c.id} edit ${k} -> ${v.code}`);
  }
  // re-hashed edits must still fail on the semantic check
  for (const [k, f, code] of [
    ["amount", (r) => { r.transfer.amount = "1"; }, "wrong_amount"], ["to", (r) => { r.transfer.to = "0x" + "99".repeat(20); }, "wrong_recipient"],
    ["size", (r) => { r.account_code.runtime_size += 1; }, "runtime_size_mismatch"], ["sha", (r) => { r.account_code.runtime_sha256 = "0x" + "00".repeat(32); }, "runtime_hash_mismatch"],
    ["chain", (r) => { r.chain_id += 1; }, "wrong_chain"], ["balance", (r) => { r.transfer.recipient_balance_after = r.transfer.recipient_balance_before; }, "transfer_not_executed"], ["frame", (r) => { r.frames[r.frames.length - 1].status = 0; }, "frame_failed"],
  ]) {
    const r = structuredClone(c.receipt); f(r); r.id = await receiptId(r); n++;
    const v = await verifyReceipt(r, base(c), c.runtime_hex ?? fx.runtime.hex);
    if (v.ok || v.code !== code) miss(`${c.id} rehashed ${k} -> ${v.code}`);
  }
}
// 3. replay is stateful: accepted once, then rejected, including after a restart of the seen set only when the id is kept
{
  const c = fx.cases.find((k) => k.id === "pos-self-paid"); const seen = new Set(); n += 3;
  const a = await acceptReceipt(c.receipt, fx.expect_defaults, seen, fx.runtime.hex);
  const b = await acceptReceipt(c.receipt, fx.expect_defaults, seen, fx.runtime.hex);
  const d = await acceptReceipt({ ...c.receipt, nonce: 9, id: await receiptId({ ...c.receipt, nonce: 9 }) }, fx.expect_defaults, seen, fx.runtime.hex);
  if (!a.ok) miss("first accept"); if (b.ok || b.code !== "replayed_receipt") miss("replay"); if (!d.ok) miss("new nonce accepted");
}
// 4. every non-ok reason code is exercised by at least one negative
for (const r of REASONS) { n++; if (!fx.cases.some((c) => c.expected.reason === r)) miss(`reason ${r} has no fixture`); }
// 5. the pinned size in the fixture matches the stand-in bytes
n++; if (fx.runtime.hex.length !== 2 + 2 * fx.runtime.size || fx.expect_defaults.runtime_size !== fx.runtime.size) miss("pinned size vs bytes");
// 6. no dashes in the fixture text, deterministic generator
n++; if (/[\u2013\u2014]/.test(raw)) miss("em or en dash in fixtures.json");
execFileSync("node", ["generate.mjs"], { cwd: new URL(".", import.meta.url).pathname });
n++; if (readFileSync(path, "utf8") !== raw) { bad++; console.log("generator is not deterministic"); }
console.log(bad ? `selftest FAILED (${bad})` : `selftest ok: ${n} checks, all tamperings detected, replay stateful, every reason code covered, generator deterministic`);
process.exit(bad ? 1 : 0);
