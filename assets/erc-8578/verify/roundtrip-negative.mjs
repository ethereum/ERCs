// Three independent verification passes over the shared interop suite, local and deterministic, no network.
// Author: Sirius (@siriusthemaster). Test material only.
//   pass 1  strict schema on the shipped fixtures, and on mutated fixture files (the validator must refuse each mutant)
//   pass 2  JSON round trip (compact, pretty, reversed key order): same data, schema still valid, reference runner still agrees
//   pass 3  generated negatives: ML-KEM-1024 length and tag mutants, mandatory 20-byte explicit targets, SENDER guard and
//           receipt evidence mutants. Each mutant must be refused with EXACTLY the named code (or accepted, for controls).
//   node roundtrip-negative.mjs
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { join } from "node:path";
import { validateSuite, validate, receiptStrict, SIZES } from "./schema.mjs";
import { lib } from "../derivation/lib-node.mjs";
import * as D from "../derivation/core.mjs";
import * as F from "../frames/core.mjs";
import * as R from "../receipts/core.mjs";

const root = join(fileURLToPath(new URL(".", import.meta.url)), "..");
const load = (s) => JSON.parse(readFileSync(join(root, s, "fixtures.json"), "utf8"));
const FX = { derivation: load("derivation"), frames: load("frames"), receipts: load("receipts") };
const clone = (x) => structuredClone(x);
const stats = { pass1: 0, pass2: 0, pass3: 0 };
const fails = [];
const check = (pass, name, cond, detail = "") => { stats[pass]++; if (!cond) fails.push(`${pass} ${name} ${detail}`); };

// ============ pass 1: strict schema, shipped files valid, mutated files refused
for (const [s, fx] of Object.entries(FX)) check("pass1", `${s} shipped valid`, validateSuite(s, fx).length === 0, validateSuite(s, fx)[0]);
const fileMutants = {
  "unknown top-level key": (fx) => { fx.cases[0].extra = 1; },
  "missing case id": (fx) => { delete fx.cases[0].id; },
  "kind not positive or negative": (fx) => { fx.cases[0].kind = "maybe"; },
  "id prefix does not match kind": (fx) => { fx.cases[0].id = "neg-" + fx.cases[0].id.slice(4); },
  "duplicate id": (fx) => { fx.cases[1].id = fx.cases[0].id; },
  "wrong author": (fx) => { fx.author = "someone else"; },
  "no cases": (fx) => { fx.cases = []; },
  "only positives": (fx) => { fx.cases = fx.cases.filter((c) => c.kind === "positive"); },
  "only negatives": (fx) => { fx.cases = fx.cases.filter((c) => c.kind === "negative"); },
  "case is not an object": (fx) => { fx.cases[0] = "x"; },
};
for (const [s, fx] of Object.entries(FX)) for (const [name, mut] of Object.entries(fileMutants)) {
  const m = clone(fx); try { mut(m); } catch { /* mutation may not apply */ }
  check("pass1", `${s} mutant "${name}" refused`, validateSuite(s, m).length > 0);
}
// suite specific strictness
{
  const m = clone(FX.derivation); m.params.ct_len = 1567;
  check("pass1", "derivation params ct_len 1567 refused", validateSuite("derivation", m).length > 0);
  const n = clone(FX.derivation); n.cases.find((c) => c.kind === "negative").expect_error = "made_up_code";
  check("pass1", "derivation unknown error code refused", validateSuite("derivation", n).length > 0);
  const p = clone(FX.derivation); const pos = p.cases.find((c) => c.kind === "positive"); pos.expected.ss = pos.expected.ss.toUpperCase().replace("0X", "0x");
  check("pass1", "derivation upper-case hex refused", validateSuite("derivation", p).length > 0);
  const q = clone(FX.derivation); delete q.cases.find((c) => c.kind === "positive").expected.view_tag;
  check("pass1", "derivation missing expected field refused", validateSuite("derivation", q).length > 0);
  const w = clone(FX.derivation); const wn = w.cases.find((c) => c.id === "neg-truncated-ciphertext-1567"); wn.expect_error = "address_mismatch";
  check("pass1", "derivation code that disagrees with the announcement refused", validateSuite("derivation", w).length > 0);
}
{
  const m = clone(FX.frames); const pos = m.cases.find((c) => c.kind === "positive");
  for (const [name, v] of [["empty", "0x"], ["null", null], ["zero", "0x" + "00".repeat(20)], ["19 bytes", "0x" + "11".repeat(19)], ["21 bytes", "0x" + "11".repeat(21)], ["number", 5]]) {
    const t = clone(m); t.cases.find((c) => c.id === pos.id).tx.frames[1].target = v;
    check("pass1", `frames positive with ${name} target refused`, validateSuite("frames", t).length > 0);
  }
  const t = clone(m); delete t.cases.find((c) => c.id === pos.id).tx.frames[1].target;
  check("pass1", "frames positive with missing target refused", validateSuite("frames", t).length > 0);
  const g = clone(m); g.rules.FRAME_TX_INTRINSIC_COST = 12000;
  check("pass1", "frames intrinsic 12000 pin refused", validateSuite("frames", g).length > 0);
  const h = clone(m); h.cases.find((c) => c.id === "neg-empty-user_op").expected.no_sender_fallback = false;
  check("pass1", "frames empty_target with sender fallback allowed refused", validateSuite("frames", h).length > 0);
}
{
  const m = clone(FX.receipts); const pos = m.cases.find((c) => c.kind === "positive");
  const t = clone(m); t.cases.find((c) => c.id === pos.id).receipt.transfer.recipient_balance_after = t.cases.find((c) => c.id === pos.id).receipt.transfer.recipient_balance_before;
  check("pass1", "receipts positive with zero delta refused", validateSuite("receipts", t).length > 0);
  const u = clone(m); u.cases.find((c) => c.id === pos.id).receipt.frames[0].status = 0;
  check("pass1", "receipts positive with failed frame refused", validateSuite("receipts", u).length > 0);
  const v = clone(m); v.reason_codes.pop();
  check("pass1", "receipts reason code list drift refused", validateSuite("receipts", v).length > 0);
  const w = clone(m); w.cases.find((c) => c.id === pos.id).receipt.sender = w.cases.find((c) => c.id === pos.id).receipt.sender.toUpperCase().replace("0X", "0x");
  check("pass1", "receipts upper-case address refused", validateSuite("receipts", w).length > 0);
}

// ============ pass 2: JSON round trip keeps data, schema validity and reference verdicts
const rev = (x) => Array.isArray(x) ? x.map(rev) : x && typeof x === "object" ? Object.fromEntries(Object.keys(x).reverse().map((k) => [k, rev(x[k])])) : x;
const forms = { compact: (x) => JSON.stringify(x), pretty: (x) => JSON.stringify(x, null, 2), reversed: (x) => JSON.stringify(rev(x), null, 1) };
const ref = {
  derivation: (c, fx) => D.runCase(lib, fx.params, c),
  frames: (c) => F.runCase(c),
  receipts: (c, fx) => R.runCase(c, fx),
};
for (const [s, fx] of Object.entries(FX)) for (const [fname, f] of Object.entries(forms)) {
  const back = JSON.parse(f(fx));
  check("pass2", `${s} ${fname} deep equal`, (() => { try { assert.deepEqual(back, fx); return true; } catch { return false; } })());
  check("pass2", `${s} ${fname} schema valid`, validateSuite(s, back).length === 0);
  check("pass2", `${s} ${fname} second round trip stable`, R.canonical(JSON.parse(f(back))) === R.canonical(fx));
  for (const c of back.cases) { const r = await ref[s](c, back); check("pass2", `${s} ${fname} ${c.id}`, r.ok, r.detail); }
}

// ============ pass 3: generated negatives
// -- 3a frames: mandatory 20-byte explicit targets, every frame of every positive
{
  const forms20 = {
    empty: ["0x", "empty_target"], null: [null, "empty_target"], missing: [undefined, "empty_target"],
    zero: ["0x" + "00".repeat(20), "zero_target"], short19: ["0x" + "11".repeat(19), "bad_target_length"], long21: ["0x" + "11".repeat(21), "bad_target_length"],
    short1: ["0x11", "bad_target_length"], long32: ["0x" + "11".repeat(32), "bad_target_length"],
  };
  let nf = 0;
  for (const pos of FX.frames.cases.filter((c) => c.kind === "positive")) {
    for (let i = 0; i < pos.tx.frames.length; i++) for (const [fname, [val, code]] of Object.entries(forms20)) {
      const m = clone(pos); if (val === undefined) delete m.tx.frames[i].target; else m.tx.frames[i].target = val;
      // earlier frames are valid, so the refusal must name exactly frame i
      const v = F.validateTx(m.tx); nf++;
      check("pass3", `frames ${pos.id} f${i} ${fname}`, !v.ok && v.code === code && v.frame === i, JSON.stringify(v));
      // no sender fallback: resolveTarget must throw the same code, never hand back tx.sender
      let threw = null; try { F.resolveTarget(m.tx.frames[i]); } catch (e) { threw = e.code; }
      check("pass3", `frames ${pos.id} f${i} ${fname} no fallback`, threw === code, String(threw));
      // as a negative case the reference runner agrees, and as a positive case the strict schema refuses it
      const asNeg = { ...m, id: "neg-gen", kind: "negative", expected: { code, frame: i, no_sender_fallback: code === "empty_target" } };
      check("pass3", `frames ${pos.id} f${i} ${fname} runCase`, F.runCase(asNeg).ok);
      const asPos = { ...clone(m), id: pos.id, kind: "positive" };
      const t = clone(FX.frames); t.cases.splice(t.cases.findIndex((c) => c.id === pos.id), 1, asPos);
      check("pass3", `frames ${pos.id} f${i} ${fname} schema refuses`, validateSuite("frames", t).length > 0);
    }
    // approve-execution flag with a target that is explicit but not the sender stays refused
    const idx = pos.tx.frames.findIndex((f) => f.mode === F.MODE.SENDER);
    if (idx >= 0) {
      const m = clone(pos); m.tx.frames[idx].flags |= F.APPROVE_EXECUTION; m.tx.frames[idx].target = "0x" + "77".repeat(20);
      const v = F.validateTx(m.tx); nf++;
      check("pass3", `frames ${pos.id} approve-execution other target`, !v.ok && v.code === "approve_execution_target_not_sender" && v.frame === idx, JSON.stringify(v));
    }
    // control: the explicit sender target written out is accepted
    check("pass3", `frames ${pos.id} control accepted`, F.validateTx(pos.tx).ok);
  }
  check("pass3", "frames generated count", nf >= 100, String(nf));
}

// -- 3b receipts: SENDER guard failure and evidence mutants, receipt id recomputed so only the named defect remains
{
  const fx = FX.receipts;
  const exp = (c) => ({ ...fx.expect_defaults, ...(c.expect ?? {}), seen: c.seen ?? [] });
  const reid = async (r) => { r.id = await R.receiptId(r); return r; };
  const verdict = async (r, c, extra = {}) => R.verifyReceipt(r, { ...exp(c), ...extra }, c.runtime_hex ?? fx.runtime.hex);
  for (const pos of fx.cases.filter((c) => c.kind === "positive")) {
    const base = pos.receipt, n = base.frames.length;
    const T = (name, mut, code, opts = {}) => ({ name, mut, code, ...opts });
    const mutants = [
      T("sender guard zero delta", (r) => { r.transfer.recipient_balance_after = r.transfer.recipient_balance_before; }, "transfer_not_executed", { weak: true }),
      T("delta half", (r) => { r.transfer.recipient_balance_after = (BigInt(r.transfer.recipient_balance_before) + BigInt(r.transfer.amount) / 2n).toString(); }, "balance_delta_mismatch", { weak: true }),
      T("delta one wei over", (r) => { r.transfer.recipient_balance_after = (BigInt(r.transfer.recipient_balance_after) + 1n).toString(); }, "balance_delta_mismatch", { weak: true }),
      T("delta negative", (r) => { r.transfer.recipient_balance_after = (BigInt(r.transfer.recipient_balance_before) - 1n).toString(); }, "balance_delta_mismatch", { weak: true }),
      T("amount edited", (r) => { r.transfer.amount = (BigInt(r.transfer.amount) + 1n).toString(); }, "wrong_amount"),
      T("recipient edited", (r) => { r.transfer.to = "0x" + "55".repeat(20); }, "wrong_recipient"),
      T("chain edited", (r) => { r.chain_id += 1; }, "wrong_chain"),
      T("sender edited", (r) => { r.sender = "0x" + "66".repeat(20); }, "wrong_account"),
      T("runtime size short", (r) => { r.account_code.runtime_size -= 1; }, "runtime_size_mismatch"),
      T("runtime hash flipped", (r) => { r.account_code.runtime_sha256 = r.account_code.runtime_sha256.slice(0, -1) + (r.account_code.runtime_sha256.endsWith("0") ? "1" : "0"); }, "runtime_hash_mismatch"),
      ...Array.from({ length: n }, (_, k) => T(`frame ${k} failed`, (r) => { r.frames[k].status = 0; }, "frame_failed", { frame: k })),
    ];
    for (const m of mutants) {
      const r = clone(base); m.mut(r); await reid(r);
      const v = await verdict(r, pos);
      check("pass3", `receipts ${pos.id} ${m.name}`, !v.ok && v.code === m.code && (m.frame === undefined || v.frame === m.frame), JSON.stringify(v));
      if (m.weak) check("pass3", `receipts ${pos.id} ${m.name} status-only wrongly accepts`, R.statusOnlyAccepts(r, exp(pos)) === true);
    }
    // tamper without recomputing the id
    for (const [name, mut] of [["amount", (r) => { r.transfer.amount = "1"; }], ["status", (r) => { r.frames[0].status = 0; }], ["balance", (r) => { r.transfer.recipient_balance_after = "0"; }]]) {
      const r = clone(base); mut(r);
      const v = await verdict(r, pos);
      check("pass3", `receipts ${pos.id} id not recomputed (${name})`, !v.ok && v.code === "receipt_id_mismatch", JSON.stringify(v));
    }
    // replay of the exact positive
    check("pass3", `receipts ${pos.id} replay`, (await verdict(clone(base), pos, { seen: [base.id] })).code === "replayed_receipt");
    // stateful acceptance: first accept, second refuse
    const seen = new Set();
    const a = await R.acceptReceipt(clone(base), exp(pos), seen, pos.runtime_hex ?? fx.runtime.hex), b = await R.acceptReceipt(clone(base), exp(pos), seen, pos.runtime_hex ?? fx.runtime.hex);
    check("pass3", `receipts ${pos.id} accept then replay`, a.ok && !b.ok && b.code === "replayed_receipt");
    // shape: dropping any required key is refused by the reference verifier AND by the strict schema
    const drops = ["version", "chain_id", "sender", "nonce", "payer", "layout", "frames", "account_code", "transfer", "id"];
    for (const k of drops) {
      const r = clone(base); delete r[k];
      const v = await verdict(r, pos);
      const schemaErrs = validate(r, receiptStrict);
      check("pass3", `receipts ${pos.id} drop ${k}`, (k === "payer" || k === "layout" ? v.ok || v.code !== "bad_receipt_shape" : v.code === "bad_receipt_shape") && schemaErrs.length > 0, JSON.stringify(v));
    }
    for (const k of ["to", "amount", "recipient_balance_before", "recipient_balance_after"]) {
      const r = clone(base); delete r.transfer[k];
      check("pass3", `receipts ${pos.id} drop transfer.${k}`, (await verdict(r, pos)).code === "bad_receipt_shape" && validate(r, receiptStrict).length > 0);
    }
    { const r = clone(base); r.transfer.to = "0x" + "AB".repeat(20);
      check("pass3", `receipts ${pos.id} upper-case recipient`, (await verdict(r, pos)).code === "bad_receipt_shape" && validate(r, receiptStrict).length > 0); }
    { const r = clone(base); r.transfer.amount = "0" + r.transfer.amount;
      check("pass3", `receipts ${pos.id} leading zero amount`, (await verdict(r, pos)).code === "bad_receipt_shape" && validate(r, receiptStrict).length > 0); }
    { const r = clone(base); r.frames = [];
      check("pass3", `receipts ${pos.id} no frames`, (await verdict(r, pos)).code === "bad_receipt_shape" && validate(r, receiptStrict).length > 0); }
    check("pass3", `receipts ${pos.id} control accepted`, (await verdict(clone(base), pos)).ok);
  }
}

// -- 3c derivation: ML-KEM-1024 mutants built from valid announcements of every positive
{
  const P = FX.derivation.params;
  const hex = D.hex, unhex = D.unhex;
  for (const pos of FX.derivation.cases.filter((c) => c.kind === "positive")) {
    const i = pos.input, seed = await D.bip39Seed(i.mnemonic, i.passphrase);
    const r = D.deriveRecipient(lib, P, seed, i.schemeId, i.index);
    const bs = i.bootstrap ? { ...i.bootstrap } : null, bm = bs ? D.bootstrapMeta(lib, P, r, bs) : null;
    const meta = bm ? bm.meta : D.meta8441(r);
    const s = D.send(lib, P, meta, unhex(i.eph_sk), unhex(i.kem_msg), bm ? { mode: bs.mode, key_id: bm.key_id } : null);
    const ok = { schemeId: P.scheme_id, suite: P.suite, meta: hex(meta), ct: hex(s.ct), epk: hex(s.epk), view_tag: s.view_tag, stealth_address: hex(bm ? s.account : s.ec_addr) };
    const refuse = (a) => { try { D.scan(lib, P, r, a); return { ok: true }; } catch (e) { if (!(e instanceof D.Reject)) throw e; return { ok: false, code: e.code }; } };
    const flipLast = (h) => h.slice(0, -1) + (h.endsWith("0") ? "1" : "0");
    const drop1 = (h) => h.slice(0, -2), add1 = (h) => h + "00";
    check("pass3", `derivation ${pos.id} control accepted`, refuse(ok).ok);
    check("pass3", `derivation ${pos.id} sizes pinned`, unhex(ok.ct).length === SIZES.ct && unhex(ok.meta).length === (bm ? SIZES.metaBootstrap : SIZES.meta8441));
    const ekOff = 66, badEk = unhex(ok.meta).slice(); badEk.fill(0xff, ekOff, ekOff + 384);
    const mutants = [
      ["ct one byte short", { ct: drop1(ok.ct) }, "bad_ciphertext_length"],
      ["ct one byte long", { ct: add1(ok.ct) }, "bad_ciphertext_length"],
      ["ct empty", { ct: "0x" }, "bad_ciphertext_length"],
      ["ct is ML-KEM-768 sized", { ct: "0x" + "ab".repeat(1088) }, "bad_ciphertext_length"],
      ["meta one byte short", { meta: drop1(ok.meta) }, "truncated_key"],
      ["meta one byte long", { meta: add1(ok.meta) }, "truncated_key"],
      ["meta ek truncated to 768 size", { meta: hex(unhex(ok.meta).slice(0, 66 + 1184)) }, "truncated_key"],
      ["meta non-canonical ek", { meta: hex(badEk) }, "invalid_ek"],
      ["scheme id 4", { schemeId: 4 }, "wrong_scheme"],
      ["scheme id 0", { schemeId: 0 }, "wrong_scheme"],
      ["suite ML-KEM-768", { suite: "ML-KEM-768" }, "suite_mismatch"],
      ["suite lower case", { suite: "ml-kem-1024" }, "suite_mismatch"],
      ["view tag flipped", { view_tag: ok.view_tag ^ 1 }, "view_tag_mismatch"],
      ["address last nibble flipped", { stealth_address: flipLast(ok.stealth_address) }, "address_mismatch"],
      ["address of other length is a mismatch", { stealth_address: "0x" + "12".repeat(20) }, "address_mismatch"],
    ];
    if (bm) for (const mode of [0, 3, 255]) { const mm = unhex(ok.meta).slice(); mm[mm.length - 1] = mode; mutants.push([`bootstrap mode ${mode}`, { meta: hex(mm) }, "bad_mode"]); }
    for (const [name, patch, code] of mutants) {
      const a = { ...ok, ...patch }, v = refuse(a);
      check("pass3", `derivation ${pos.id} ${name}`, !v.ok && v.code === code, JSON.stringify(v));
      // as a fixture negative: reference runCase agrees, strict schema accepts the structure and its length rules agree with the code
      const neg = { id: "neg-gen", kind: "negative", base: pos.id, base_input: (({ bootstrap, ...rest }) => rest)(i), expect_error: code, why: name, announcement: a };
      check("pass3", `derivation ${pos.id} ${name} runCase`, (await D.runCase(lib, P, neg)).ok);
      const t = clone(FX.derivation); t.cases = [pos, neg];
      const errs = validateSuite("derivation", t);
      check("pass3", `derivation ${pos.id} ${name} schema`, errs.length === 0 || code === "bad_mode" || code === "view_tag_mismatch" || code === "address_mismatch", errs[0]);
    }
  }
}

console.log(`pass 1 schema      ${stats.pass1} checks`);
console.log(`pass 2 round trip  ${stats.pass2} checks`);
console.log(`pass 3 negatives   ${stats.pass3} checks`);
if (fails.length) { console.log(fails.slice(0, 25).map((f) => `FAIL ${f}`).join("\n")); console.log(`roundtrip-negative: FAIL (${fails.length} of ${stats.pass1 + stats.pass2 + stats.pass3})`); process.exit(1); }
console.log(`roundtrip-negative: ok (${stats.pass1 + stats.pass2 + stats.pass3} checks, 3 passes)`);
