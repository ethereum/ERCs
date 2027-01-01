// Generates fixtures.json deterministically. Disposable placeholder addresses, no keys, no network.
// Accounts come from ../derivation/fixtures.json (C-259) and frame layouts match ../frames (C-260).
import { readFileSync, writeFileSync } from "node:fs";
import { receiptId, sha256Hex, verifyReceipt } from "./core.mjs";

const deriv = JSON.parse(readFileSync(new URL("../derivation/fixtures.json", import.meta.url), "utf8"));
const acct = (id) => deriv.cases.find((c) => c.id === id).expected.account;
const A = acct("pos-bootstrap-pq-idx1");
const A2 = acct("pos-bootstrap-and-passphrase");
const DEST = "0x" + "33".repeat(20);
const OTHER = "0x" + "44".repeat(20);
const PAYMASTER = "0x" + "22".repeat(20);
const CHAIN = 705632405; // chain id used by ../frames fixtures
const OTHER_DEVNET = 705632407; // placeholder id of a different devnet, not a real network claim
const MAINNET_LIKE = 1;
const AMOUNT = "1000000000000000";

// Stand-in runtime: deterministic bytes, NOT the real account runtime. Size is the pinned value.
const RUNTIME_LEN = 183;
const runtime = "0x6080604052" + Array.from({ length: RUNTIME_LEN - 5 }, (_, i) => ((i * 7 + 3) & 0xff).toString(16).padStart(2, "0")).join("");
const runtimeSha = await sha256Hex(Uint8Array.from(runtime.slice(2).match(/../g).map((h) => parseInt(h, 16))));
const otherRuntime = "0x6080604052" + Array.from({ length: RUNTIME_LEN - 5 }, (_, i) => ((i * 11 + 5) & 0xff).toString(16).padStart(2, "0")).join(""); // same size, different bytes
const otherSha = await sha256Hex(Uint8Array.from(otherRuntime.slice(2).match(/../g).map((h) => parseInt(h, 16))));
const longRuntime = runtime + "00".repeat(32); // 215 B

const fr = (n, gas) => Array.from({ length: n }, (_, i) => ({ index: i, status: 1, gas_used: gas[i] }));
const BAL0 = "5000000000000000";
const xfer = (to, amount, delta = amount) => ({ to, amount, recipient_balance_before: BAL0, recipient_balance_after: (BigInt(BAL0) + BigInt(delta)).toString() });
const mk = async (o) => { const r = { version: 1, chain_id: CHAIN, sender: A, nonce: 0, payer: A, layout: "self paid", frames: fr(4, [21000, 41000, 26000, 52000]),
  account_code: { runtime_size: RUNTIME_LEN, runtime_sha256: runtimeSha }, transfer: xfer(DEST, AMOUNT), ...o }; r.id = await receiptId(r); return r; };
const clone = (x) => structuredClone(x);
const reid = async (r) => { r.id = await receiptId(r); return r; };

const selfPaid = await mk({});
const selfAnd = await mk({ sender: A2, payer: A2, layout: "self paid MODE_AND", frames: fr(5, [21000, 9000, 41000, 26000, 52000]) });
const sponsored = await mk({ payer: PAYMASTER, layout: "sponsored", frames: fr(5, [21000, 41000, 3000, 30000, 52000]) });
const deployed = await mk({ nonce: 1, layout: "already deployed", frames: fr(3, [21000, 26000, 52000]) });

const pos = (id, why, receipt, extra = {}) => ({ id, kind: "positive", why, receipt, ...extra, expected: { verdict: "accept", reason: "ok" } });
const neg = (id, why, receipt, reason, extra = {}, frame) => ({ id, kind: "negative", why, receipt, ...extra, expected: { verdict: "reject", reason, ...(frame === undefined ? {} : { frame }) } });

const cases = [
  pos("pos-self-paid", "bootstrap receipt, self paid, four frames succeeded", selfPaid),
  pos("pos-self-paid-and", "MODE_AND account, five frames succeeded", selfAnd, { expect: { account: A2 } }),
  pos("pos-sponsored", "sponsored by a paymaster stand-in, five frames succeeded", sponsored),
  pos("pos-already-deployed", "deploy frame omitted, account code already present, same pinned runtime", deployed),
  pos("pos-full-runtime-supplied", "runtime bytes supplied, size and sha256 recomputed from them", selfPaid, { runtime_hex: runtime }),
  pos("pos-new-nonce-same-body", "same layout with a different nonce is a different receipt and is accepted after the first", await mk({ nonce: 7 }), { seen: [selfPaid.id] }),

  neg("neg-failed-user_op", "user_op frame (index 3) reverted", await mk({ frames: fr(4, [21000, 41000, 26000, 52000]).map((f) => f.index === 3 ? { ...f, status: 0 } : f) }), "frame_failed", {}, 3),
  neg("neg-failed-deploy", "deploy frame (index 1) failed", await mk({ frames: fr(4, [21000, 41000, 26000, 52000]).map((f) => f.index === 1 ? { ...f, status: 0 } : f) }), "frame_failed", {}, 1),
  neg("neg-failed-self_verify", "self_verify frame (index 2) failed", await mk({ frames: fr(4, [21000, 41000, 26000, 52000]).map((f) => f.index === 2 ? { ...f, status: 0 } : f) }), "frame_failed", {}, 2),
  neg("neg-failed-first-of-many", "proof frame failed; first failure is reported even when later frames also failed", await mk({ frames: fr(4, [21000, 41000, 26000, 52000]).map((f) => f.index !== 1 ? { ...f, status: 0 } : f) }), "frame_failed", {}, 0),
  neg("neg-wrong-recipient", "transfer went to a different address, receipt otherwise valid", await mk({ transfer: xfer(OTHER, AMOUNT) }), "wrong_recipient"),
  neg("neg-wrong-recipient-case", "recipient in mixed case is not normalised, fixtures use lowercase", await mk({ transfer: xfer(DEST.replace("33", "3A"), AMOUNT) }), "bad_receipt_shape"),
  neg("neg-wrong-amount-less", "amount is one unit below the expectation", await mk({ transfer: xfer(DEST, "999999999999999") }), "wrong_amount"),
  neg("neg-wrong-amount-more", "amount is one unit above the expectation", await mk({ transfer: xfer(DEST, "1000000000000001") }), "wrong_amount"),
  neg("neg-wrong-amount-leading-zero", "amount with a leading zero is not a canonical decimal", await mk({ transfer: xfer(DEST, "01000000000000000") }), "bad_receipt_shape"),
  neg("neg-replayed", "the accepted receipt is presented a second time", selfPaid, "replayed_receipt", { seen: [selfPaid.id] }),
  neg("neg-wrong-chain-other-devnet", "receipt from a different devnet chain id", await mk({ chain_id: OTHER_DEVNET }), "wrong_chain"),
  neg("neg-wrong-chain-mainnet-like", "receipt carrying chain id 1", await mk({ chain_id: MAINNET_LIKE }), "wrong_chain"),
  neg("neg-wrong-account", "receipt for a different account than the one expected", await mk({ sender: A2 }), "wrong_account"),
  neg("neg-runtime-size-short", "deployed runtime is 1 byte shorter than the pinned size", await mk({ account_code: { runtime_size: RUNTIME_LEN - 1, runtime_sha256: runtimeSha } }), "runtime_size_mismatch"),
  neg("neg-runtime-size-long", "deployed runtime is larger than the pinned size", await mk({ account_code: { runtime_size: longRuntime.length / 2 - 1, runtime_sha256: runtimeSha } }), "runtime_size_mismatch"),
  neg("neg-runtime-same-size-other-code", "same size, different code: sha256 differs from the pinned value", await mk({ account_code: { runtime_size: RUNTIME_LEN, runtime_sha256: otherSha } }), "runtime_hash_mismatch"),
  neg("neg-runtime-bytes-wrong-size", "supplied runtime bytes are longer than the pinned size", selfPaid, "runtime_size_mismatch", { runtime_hex: longRuntime }),
  neg("neg-runtime-bytes-other-code", "supplied runtime bytes have the pinned size but hash differently", selfPaid, "runtime_hash_mismatch", { runtime_hex: otherRuntime }),
];

// Receipts whose body was edited after the id was computed: the id no longer commits.
const edited = (id, why, edit) => { const r = clone(selfPaid); edit(r); return neg(id, why, r, "receipt_id_mismatch"); };
cases.push(
  edited("neg-edited-amount-after-id", "amount edited without recomputing the id", (r) => { r.transfer.amount = "5"; }),
  edited("neg-edited-recipient-after-id", "recipient edited without recomputing the id", (r) => { r.transfer.to = OTHER; }),
  edited("neg-edited-frame-status-after-id", "a failed frame flipped to success without recomputing the id", (r) => { r.frames[3].status = 1; r.frames[3].gas_used += 1; }),
  neg("neg-sender-guard-all-frames-success-zero-delta", "GHOST report on ERCs pull 2406: every frame reports success but the SENDER caller guard blocked the transfer, recipient balance unchanged; status-only checks accept it", await mk({ transfer: xfer(DEST, AMOUNT, "0") }), "transfer_not_executed"),
  neg("neg-sender-guard-sponsored-zero-delta", "same guard failure on a sponsored layout, five frames succeed, delta zero", await mk({ payer: PAYMASTER, layout: "sponsored", frames: fr(5, [21000, 41000, 3000, 30000, 52000]), transfer: xfer(DEST, AMOUNT, "0") }), "transfer_not_executed"),
  neg("neg-delta-partial", "recipient balance rose by less than the amount", await mk({ transfer: xfer(DEST, AMOUNT, "999999999999999") }), "balance_delta_mismatch"),
  neg("neg-delta-excess", "recipient balance rose by more than the amount", await mk({ transfer: xfer(DEST, AMOUNT, "1000000000000001") }), "balance_delta_mismatch"),
  neg("neg-delta-negative", "recipient balance after is below before", await mk({ transfer: { ...xfer(DEST, AMOUNT), recipient_balance_after: "4999999999999999" } }), "balance_delta_mismatch"),
  neg("neg-balance-evidence-missing", "receipt without balance evidence is not accepted on status alone", await (async () => { const r = clone(selfPaid); delete r.transfer.recipient_balance_before; delete r.transfer.recipient_balance_after; return reid(r); })(), "bad_receipt_shape"),
  neg("neg-missing-transfer", "receipt without a transfer object", (() => { const r = clone(selfPaid); delete r.transfer; return r; })(), "bad_receipt_shape"),
  neg("neg-no-frames", "receipt with an empty frame list", await mk({ frames: [] }), "bad_receipt_shape"),
  neg("neg-bad-version", "unknown receipt version", await mk({ version: 2 }), "bad_receipt_shape"),
);

const fixtures = {
  author: "Sirius (@siriusthemaster)",
  note: "Test material only. Disposable placeholder addresses, no keys, no network. The receipt object is a local model for these vectors, not a protocol-defined structure. Gas values in receipts are illustrative and MODELLED, none was measured on a chain.",
  reason_codes: ["ok", "bad_receipt_shape", "wrong_chain", "receipt_id_mismatch", "replayed_receipt", "wrong_account", "frame_failed", "runtime_size_mismatch", "runtime_hash_mismatch", "wrong_recipient", "wrong_amount", "transfer_not_executed", "balance_delta_mismatch"],
  check_order: "shape, chain, id integrity, replay, account, frame status, runtime size, runtime hash, recipient, amount, balance delta",
  runtime: { note: "stand-in bytes, not the real account runtime; the real size gets pinned here once the account contract is final", size: RUNTIME_LEN, sha256: runtimeSha, hex: runtime },
  expect_defaults: { chain_id: CHAIN, account: A, recipient: DEST, amount: AMOUNT, runtime_size: RUNTIME_LEN, runtime_sha256: runtimeSha },
  placeholders: { paymaster: PAYMASTER, destination: DEST, other_recipient: OTHER, other_devnet_chain_id: OTHER_DEVNET },
  cases,
};
// sanity: the generator itself refuses to write a fixture set its own verifier disagrees with
for (const c of cases) {
  const v = await verifyReceipt(c.receipt, { ...fixtures.expect_defaults, ...(c.expect ?? {}), seen: c.seen ?? [] }, c.runtime_hex ?? runtime);
  if (v.ok !== (c.expected.verdict === "accept") || v.code !== c.expected.reason) throw new Error(`${c.id}: got ${v.code}, wanted ${c.expected.reason}`);
}
writeFileSync(new URL("./fixtures.json", import.meta.url), JSON.stringify(fixtures, null, 1) + "\n");
console.log(`wrote fixtures.json: ${cases.filter((c) => c.kind === "positive").length} positive, ${cases.filter((c) => c.kind === "negative").length} negative`);
