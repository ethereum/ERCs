// Strict JSON schema validator for the shared interop fixtures. Local only, no dependencies, Node 22.
// Author: Sirius (@siriusthemaster). Test material only.
//
// A tiny schema language (every object is closed: an unknown key is an error, a missing required key is an error):
//   { t: "obj", props: {k: schema}, opt: ["k"] }   { t: "arr", of: schema, min, max }   { t: "str", re }
//   { t: "int", min, max }   { t: "lit", v }   { t: "enum", v: [...] }   { t: "any" }
// validate(value, schema) returns an array of "path: problem" strings. Empty array means valid.
export function validate(v, s, path = "$") {
  const e = [];
  const bad = (m) => e.push(`${path}: ${m}`);
  switch (s.t) {
    case "any": break;
    case "lit": if (v !== s.v) bad(`expected ${JSON.stringify(s.v)}`); break;
    case "enum": if (!s.v.includes(v)) bad(`not one of ${s.v.join("|")}`); break;
    case "int":
      if (!Number.isSafeInteger(v)) bad("not a safe integer");
      else { if (s.min !== undefined && v < s.min) bad(`below ${s.min}`); if (s.max !== undefined && v > s.max) bad(`above ${s.max}`); }
      break;
    case "str":
      if (typeof v !== "string") bad("not a string");
      else if (s.re && !s.re.test(v)) bad(`does not match ${s.re}`);
      break;
    case "arr":
      if (!Array.isArray(v)) { bad("not an array"); break; }
      if (s.min !== undefined && v.length < s.min) bad(`fewer than ${s.min} items`);
      if (s.max !== undefined && v.length > s.max) bad(`more than ${s.max} items`);
      v.forEach((x, i) => e.push(...validate(x, s.of, `${path}[${i}]`)));
      break;
    case "obj": {
      if (v === null || typeof v !== "object" || Array.isArray(v)) { bad("not an object"); break; }
      const opt = new Set(s.opt ?? []);
      for (const k of Object.keys(v)) if (!(k in s.props)) bad(`unknown key "${k}"`);
      for (const [k, sub] of Object.entries(s.props)) {
        if (!(k in v)) { if (!opt.has(k)) bad(`missing key "${k}"`); continue; }
        e.push(...validate(v[k], sub, `${path}.${k}`));
      }
      break;
    }
    default: throw new Error(`bad schema node ${s.t}`);
  }
  return e;
}

// ---- building blocks
const hexN = (n) => ({ t: "str", re: new RegExp(`^0x[0-9a-f]{${2 * n}}$`) });          // lower-case, exactly n bytes
const hexAny = { t: "str", re: /^0x([0-9a-fA-F]{2})*$/ };
const hexAnyLower = { t: "str", re: /^0x([0-9a-f]{2})*$/ };
const addr = hexN(20);                                                                  // MANDATORY 20-byte explicit address
const addrMixed = { t: "str", re: /^0x[0-9a-fA-F]{40}$/ };                              // EIP-55 form allowed for placeholders
const nonZeroAddrMixed = { t: "str", re: /^0x(?!0{40}$)[0-9a-fA-F]{40}$/ };            // explicit and not the zero address
const dec = { t: "str", re: /^(0|[1-9][0-9]*)$/ };
const id = { t: "str", re: /^(pos|neg)-[a-z0-9_-]+$/ };
const O = (props, opt = []) => ({ t: "obj", props, opt });
const A = (of, min, max) => ({ t: "arr", of, min, max });
const INT = (min, max) => ({ t: "int", min, max });
const S = (re) => ({ t: "str", re });
const E = (...v) => ({ t: "enum", v });
const lit = (v) => ({ t: "lit", v });
const text = S(/^.+$/s);

// Sizes pinned by the ML-KEM-1024 vectors: ek 1568 B, ct 1568 B, 8441 meta 33+33+1568 = 1634 B, bootstrap meta 1634+20+32+1 = 1687 B.
export const SIZES = { ek: 1568, ct: 1568, meta8441: 1634, metaBootstrap: 1687 };

// ---- derivation suite
export const DERIVATION_ERRORS = ["wrong_scheme", "suite_mismatch", "truncated_key", "invalid_ek", "bad_ciphertext_length", "view_tag_mismatch", "address_mismatch", "bad_mode"];
const bootstrapIn = O({ verifier: addr, claim_key: hexN(32), mode: E(1, 2) });
const derivationInput = O({ mnemonic: text, passphrase: { t: "str" }, schemeId: lit(3), index: INT(0, 2 ** 31 - 1), eph_sk: hexN(32), kem_msg: hexN(32), bootstrap: bootstrapIn }, ["bootstrap"]);
const derivationPositive = O({
  id, kind: lit("positive"),
  input: O({ mnemonic: text, passphrase: { t: "str" }, schemeId: lit(3), index: INT(0, 2 ** 31 - 1), eph_sk: hexN(32), kem_msg: hexN(32), bootstrap: bootstrapIn }, ["bootstrap"]),
  expected: O({
    bip39_seed: hexN(64), master_key: hexN(32), spend_node_key: hexN(32), view_node_key: hexN(32), spending_pk: hexN(33), viewing_pk_ec: hexN(33),
    kem_seed_d_z: hexN(64), ek_keccak256: hexN(32), meta_8441_keccak256: hexN(32), meta_bootstrap_keccak256: hexN(32), key_id: hexN(32),
    epk: hexN(33), ct_keccak256: hexN(32), ss_ec: hexN(32), ss_pq: hexN(32), ss: hexN(32), view_tag: hexN(1), stealth_pk: hexN(33), ec_addr: addr,
    salt: hexN(32), initcode_keccak256: hexN(32), account: addr,
  }, ["meta_bootstrap_keccak256", "key_id", "salt", "initcode_keccak256", "account"]),
});
// A negative announcement is malformed on purpose in exactly one place, so only the types are strict here, not the lengths.
const derivationNegative = O({
  id, kind: lit("negative"), base: id, base_input: derivationInput, expect_error: E(...DERIVATION_ERRORS), why: text,
  announcement: O({ schemeId: INT(0, 255), suite: { t: "str" }, meta: hexAnyLower, ct: hexAnyLower, epk: hexN(33), view_tag: INT(0, 255), stealth_address: addr }),
});

// ---- frames suite
const limits = O({ execution: INT(0, 2 ** 32), state: INT(0, 2 ** 32) });
const frameBase = { mode: INT(0, 3), flags: INT(0, 7), limits, value: INT(0, 2 ** 53 - 1), data: { t: "any" } };
const frameDataOk = { t: "any" };
// positive frames: target is REQUIRED and is exactly 20 bytes and not the zero address
const posFrame = O({ ...frameBase, target: nonZeroAddrMixed, data: frameDataOk });
// negative frames: target is the one thing allowed to be malformed (absent, null, empty, short, long, zero)
const negFrame = O({ ...frameBase, target: { t: "any" }, data: frameDataOk }, ["target"]);
const txOf = (frame) => O({ chain_id: INT(1), sender: addr, nonce: INT(0), frames: A(frame, 1, 64) });
export const FRAME_ERRORS = ["empty_target", "zero_target", "bad_target_length", "approve_execution_target_not_sender", "bad_frame_count", "value_in_non_sender_frame", "proof_not_leading", "bad_proof_frame"];
const gas9 = O({ frame_tx_intrinsic_gas: INT(0), calldata_floor_gas: INT(0), standard_gas_limit: INT(0), max_gas: INT(0), content_bytes: INT(0) });
const gas12 = O({ frame_tx_intrinsic_gas: INT(0), calldata_floor_gas: INT(0) });
const framesPositive = O({
  id, kind: lit("positive"), layout: text, tx: txOf(posFrame),
  expected: O({ resolved_targets: A(addr, 1, 64), gas_modelled_9000: gas9, gas_modelled_12000: gas12 }),
});
const framesNegative = O({
  id, kind: lit("negative"), why: text, tx: txOf(negFrame),
  expected: O({ code: E(...FRAME_ERRORS), frame: INT(-1, 63), no_sender_fallback: { t: "enum", v: [true, false] } }),
});

// ---- receipts suite
export const RECEIPT_REASONS = ["ok", "bad_receipt_shape", "wrong_chain", "receipt_id_mismatch", "replayed_receipt", "wrong_account", "frame_failed", "runtime_size_mismatch", "runtime_hash_mismatch", "wrong_recipient", "wrong_amount", "transfer_not_executed", "balance_delta_mismatch"];
// A positive receipt must be fully well formed. A negative receipt may be malformed in the one place its reason names, so it is checked as a loose object.
export const receiptStrict = O({
  version: lit(1), chain_id: INT(1), sender: addr, nonce: INT(0), payer: addr, layout: text,
  frames: A(O({ index: INT(0, 63), status: E(0, 1), gas_used: INT(0) }), 1, 64),
  account_code: O({ runtime_size: INT(1), runtime_sha256: hexN(32) }),
  transfer: O({ to: addr, amount: dec, recipient_balance_before: dec, recipient_balance_after: dec }),
  id: hexN(32),
});
const receiptsPositive = O({
  id, kind: lit("positive"), why: text, receipt: receiptStrict,
  expected: O({ verdict: lit("accept"), reason: lit("ok") }),
}, []);
const receiptsNegative = {
  t: "obj", props: { id, kind: lit("negative"), why: text, receipt: { t: "any" }, expected: O({ verdict: lit("reject"), reason: E(...RECEIPT_REASONS.slice(1)), frame: INT(0, 63) }, ["frame"]) },
  opt: ["expect", "seen", "runtime_hex"],
};
// positive receipts may carry per case overrides
receiptsPositive.props.expect = { t: "any" }; receiptsPositive.props.seen = A(hexN(32)); receiptsPositive.props.runtime_hex = hexAnyLower;
receiptsPositive.opt = ["expect", "seen", "runtime_hex"];
receiptsNegative.props.expect = { t: "any" }; receiptsNegative.props.seen = A({ t: "str" }); receiptsNegative.props.runtime_hex = hexAny;

const caseList = (pos, neg) => ({ t: "arr", of: { t: "any" }, min: 1, pos, neg });
export const SUITE_SCHEMAS = {
  derivation: { pos: derivationPositive, neg: derivationNegative },
  frames: { pos: framesPositive, neg: framesNegative },
  receipts: { pos: receiptsPositive, neg: receiptsNegative },
};

// Validates a whole fixtures.json for one suite: closed top level, cases dispatched by kind, unique ids, both kinds present.
export function validateSuite(name, fx) {
  const sch = SUITE_SCHEMAS[name];
  if (!sch) throw new Error(`unknown suite ${name}`);
  const e = [];
  if (fx === null || typeof fx !== "object" || Array.isArray(fx)) return ["$: not an object"];
  if (fx.author !== "Sirius (@siriusthemaster)") e.push('$.author: must be exactly "Sirius (@siriusthemaster)"');
  if (!Array.isArray(fx.cases) || fx.cases.length === 0) return [...e, "$.cases: missing or empty"];
  const seen = new Set();
  fx.cases.forEach((c, i) => {
    const p = `$.cases[${i}]`;
    if (c === null || typeof c !== "object") { e.push(`${p}: not an object`); return; }
    if (seen.has(c.id)) e.push(`${p}.id: duplicate ${c.id}`);
    seen.add(c.id);
    if (c.kind !== "positive" && c.kind !== "negative") { e.push(`${p}.kind: must be positive or negative`); return; }
    if (typeof c.id === "string" && !c.id.startsWith(c.kind === "positive" ? "pos-" : "neg-")) e.push(`${p}.id: prefix does not match kind`);
    e.push(...validate(c, c.kind === "positive" ? sch.pos : sch.neg, p));
  });
  if (!fx.cases.some((c) => c.kind === "positive")) e.push("$.cases: no positive case");
  if (!fx.cases.some((c) => c.kind === "negative")) e.push("$.cases: no negative case");
  if (e.length) return e; // cross-field rules assume a structurally valid file
  if (name === "derivation") e.push(...derivationLengths(fx));
  if (name === "frames") e.push(...framesRules(fx));
  if (name === "receipts") e.push(...receiptRules(fx));
  return e;
}

// ML-KEM-1024 sizes: positives are pinned through the params block, announcements in negatives must differ from the pin in at most the field they test.
function derivationLengths(fx) {
  const e = [], P = fx.params ?? {};
  const want = { suite: "ML-KEM-1024", scheme_id: 3, ek_len: SIZES.ek, ct_len: SIZES.ct, meta_8441_len: SIZES.meta8441, meta_bootstrap_len: SIZES.metaBootstrap };
  for (const [k, v] of Object.entries(want)) if (P[k] !== v) e.push(`$.params.${k}: expected ${v}, got ${P[k]}`);
  for (const [i, c] of fx.cases.entries()) {
    if (c.kind !== "negative" || !c.announcement) continue;
    const a = c.announcement, bytes = (h) => (typeof h === "string" ? (h.length - 2) / 2 : -1);
    const dev = [];
    if (a.schemeId !== 3) dev.push("wrong_scheme");
    if (a.suite !== "ML-KEM-1024") dev.push("suite_mismatch");
    if (![SIZES.meta8441, SIZES.metaBootstrap].includes(bytes(a.meta))) dev.push("truncated_key");
    if (bytes(a.ct) !== SIZES.ct) dev.push("bad_ciphertext_length");
    // The scan checks in a fixed order (scheme, suite, meta length, ek, ciphertext length), so the first structural defect must be the named code.
    if (dev.length && dev[0] !== c.expect_error) e.push(`$.cases[${i}]: first structural defect ${dev[0]} but expect_error ${c.expect_error}`);
    if (!dev.length && ["wrong_scheme", "suite_mismatch", "truncated_key", "bad_ciphertext_length"].includes(c.expect_error)) e.push(`$.cases[${i}]: expect_error ${c.expect_error} but the announcement is structurally fine`);
  }
  return e;
}

function framesRules(fx) {
  const e = [];
  if (fx.rules?.FRAME_TX_INTRINSIC_COST !== 9000) e.push("$.rules.FRAME_TX_INTRINSIC_COST: expected 9000");
  for (const [i, c] of fx.cases.entries()) {
    if (c.kind !== "positive") continue;
    const sender = c.tx.sender.toLowerCase();
    c.tx.frames.forEach((f, j) => {
      if (typeof f.target === "string" && f.target.toLowerCase() === sender) { /* explicit sender target is allowed, written out */ }
      if (c.expected.resolved_targets[j] !== f.target.toLowerCase()) e.push(`$.cases[${i}].expected.resolved_targets[${j}]: differs from the explicit target`);
    });
    if (c.expected.resolved_targets.length !== c.tx.frames.length) e.push(`$.cases[${i}].expected.resolved_targets: length differs from frames`);
  }
  for (const [i, c] of fx.cases.entries()) {
    if (c.kind !== "negative") continue;
    if (!(c.expected.frame >= 0 && c.expected.frame < c.tx.frames.length)) e.push(`$.cases[${i}].expected.frame: outside the frame list`);
    if (c.expected.no_sender_fallback !== (c.expected.code === "empty_target")) e.push(`$.cases[${i}].expected.no_sender_fallback: must be true exactly for empty_target`);
  }
  return e;
}

function receiptRules(fx) {
  const e = [];
  if (!RECEIPT_REASONS.every((r) => fx.reason_codes?.includes(r)) || fx.reason_codes?.length !== RECEIPT_REASONS.length) e.push("$.reason_codes: differs from the pinned list");
  for (const [i, c] of fx.cases.entries()) {
    const r = c.receipt;
    if (c.kind === "positive" && r?.transfer) {
      if (BigInt(r.transfer.recipient_balance_after) - BigInt(r.transfer.recipient_balance_before) !== BigInt(r.transfer.amount)) e.push(`$.cases[${i}].receipt.transfer: positive without a matching balance delta`);
      if (!r.frames.every((f) => f.status === 1)) e.push(`$.cases[${i}].receipt.frames: positive with a failed frame`);
    }
    if (c.expected.reason === "transfer_not_executed" && r?.transfer && r.transfer.recipient_balance_after !== r.transfer.recipient_balance_before) e.push(`$.cases[${i}]: transfer_not_executed needs a zero delta`);
  }
  return e;
}
