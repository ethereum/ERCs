// Generates fixtures.json deterministically. Disposable addresses only, no keys.
// Account addresses come from ../derivation/fixtures.json (C-259), so the two fixture sets line up.
import { readFileSync, writeFileSync } from "node:fs";
import { DEVNET, RULES, MODE, APPROVE_EXECUTION, validateTx, modelGas } from "./core.mjs";

const deriv = JSON.parse(readFileSync(new URL("../derivation/fixtures.json", import.meta.url), "utf8"));
const acct = (id) => deriv.cases.find((c) => c.id === id).expected.account;
const A = acct("pos-bootstrap-pq-idx1");
const A2 = acct("pos-bootstrap-and-passphrase");
const FACTORY = deriv.params.factory;
const LEANSPHINCS_VERIFIER = "0x" + "00".repeat(18) + "81a3"; // draft constant, final address TBD in EIP-8141
const SECP_VERIFIER = "0x" + "00".repeat(18) + "81a1";
const PAYMASTER = "0x" + "22".repeat(20); // placeholder, not the canonical paymaster
const DEST = "0x" + "33".repeat(20);
const claimKey = "0x" + "c4".repeat(32);
const sigHash = "0x" + "5a".repeat(32);
const lim = (e, s = 0) => ({ execution: e, state: s });

const P = (verifier) => ({ mode: MODE.PROOF, flags: 0, target: verifier, limits: lim(30000), value: 0,
  data: "0x" + claimKey.slice(2) + sigHash.slice(2) + "ab".repeat(5746) });
const deploy = { mode: MODE.DEFAULT, flags: 0, target: FACTORY, limits: lim(30000, 600000), value: 0, data: "0x" + "99".repeat(32) + "ee".repeat(300) };
const selfVerify = (a, target = a) => ({ mode: MODE.VERIFY, flags: 0x3, target, limits: lim(20000), value: 0, data: LEANSPHINCS_VERIFIER + claimKey.slice(2) });
const onlyVerify = (a) => ({ mode: MODE.VERIFY, flags: APPROVE_EXECUTION, target: a, limits: lim(20000), value: 0, data: LEANSPHINCS_VERIFIER + claimKey.slice(2) });
const pay = { mode: MODE.DEFAULT, flags: 0x1, target: PAYMASTER, limits: lim(30000), value: 0, data: "0x01" };
const userOp = (a, target = a) => ({ mode: MODE.SENDER, flags: 0, target, limits: lim(50000, 200000), value: 0, data: "0x" + "00".repeat(8) + DEST.slice(2) + "00".repeat(11) + "01" });
const tx = (sender, frames) => ({ chain_id: 705632405, sender, nonce: 0, frames });

const positives = [
  { id: "pos-self-paid-pq", layout: "self paid: proof, deploy, self_verify, user_op", tx: tx(A, [P(LEANSPHINCS_VERIFIER), deploy, selfVerify(A), userOp(A)]) },
  { id: "pos-self-paid-and", layout: "self paid MODE_AND: two proofs, deploy, self_verify, user_op", tx: tx(A2, [P(LEANSPHINCS_VERIFIER), { ...P(SECP_VERIFIER), data: "0x" + "00".repeat(12) + "44".repeat(20) + sigHash.slice(2) + "cd".repeat(65) }, deploy, selfVerify(A2), userOp(A2)]) },
  { id: "pos-sponsored", layout: "sponsored: proof, deploy, only_verify, pay, user_op", tx: tx(A, [P(LEANSPHINCS_VERIFIER), deploy, onlyVerify(A), pay, userOp(A)]) },
  { id: "pos-already-deployed", layout: "deploy omitted: proof, self_verify, user_op", tx: tx(A, [P(LEANSPHINCS_VERIFIER), selfVerify(A), userOp(A)]) },
].map((c) => {
  const v = validateTx(c.tx);
  if (!v.ok) throw new Error(`${c.id} invalid: ${v.code}`);
  return { id: c.id, kind: "positive", layout: c.layout, tx: c.tx, expected: {
    resolved_targets: v.resolved,
    gas_modelled_9000: modelGas(c.tx, 9000),
    gas_modelled_12000: (({ frame_tx_intrinsic_gas, calldata_floor_gas }) => ({ frame_tx_intrinsic_gas, calldata_floor_gas }))(modelGas(c.tx, 12000)),
  } };
});

const base = () => structuredClone(positives[0].tx);
const withTarget = (i, target) => { const t = base(); if (target === undefined) delete t.frames[i].target; else t.frames[i].target = target; return t; };
const neg = (id, why, t, code, frame, fallback = true) => ({ id, kind: "negative", why, tx: t, expected: { code, frame, no_sender_fallback: fallback } });
const negatives = [
  neg("neg-empty-user_op", "SENDER frame with empty target; the previous rule resolved it to tx.sender", withTarget(3, "0x"), "empty_target", 3),
  neg("neg-empty-self_verify", "VERIFY frame with empty target and APPROVE flags; the previous rule allowed it as shorthand for tx.sender", withTarget(2, "0x"), "empty_target", 2),
  neg("neg-empty-deploy", "deploy frame with empty target", withTarget(1, "0x"), "empty_target", 1),
  neg("neg-empty-proof", "proof frame with empty target", withTarget(0, "0x"), "empty_target", 0),
  neg("neg-missing-target-field", "target field absent from the frame object", withTarget(3, undefined), "empty_target", 3),
  neg("neg-null-target", "target is null (the None of the earlier draft)", withTarget(2, null), "empty_target", 2),
  neg("neg-zero-user_op", "SENDER frame with the 20-byte zero target", withTarget(3, "0x" + "00".repeat(20)), "zero_target", 3, false),
  neg("neg-zero-self_verify", "VERIFY frame with the zero target", withTarget(2, "0x" + "00".repeat(20)), "zero_target", 2, false),
  neg("neg-zero-deploy", "deploy frame with the zero target", withTarget(1, "0x" + "00".repeat(20)), "zero_target", 1, false),
  neg("neg-zero-proof", "proof frame with the zero target", withTarget(0, "0x" + "00".repeat(20)), "zero_target", 0, false),
  neg("neg-short-target-19", "19-byte target", withTarget(3, "0x" + "11".repeat(19)), "bad_target_length", 3, false),
  neg("neg-long-target-21", "21-byte target", withTarget(3, "0x" + "11".repeat(21)), "bad_target_length", 3, false),
  neg("neg-approve-execution-other-target", "APPROVE_EXECUTION flag with an explicit target that is not tx.sender", (() => { const t = base(); t.frames[2].target = DEST; return t; })(), "approve_execution_target_not_sender", 2, false),
  neg("neg-first-empty-rest-valid", "only the first of four frames has an empty target; the whole tx is rejected", withTarget(0, "0x"), "empty_target", 0),
];
const cases = [...positives, ...negatives];

const fixtures = {
  author: "Sirius (@siriusthemaster)",
  note: "Test material only. Disposable placeholder addresses, no keys, no network. All gas values are MODELLED from the EIP-8141 formulas; none was measured on a chain.",
  devnet: DEVNET,
  rules: RULES,
  placeholders: { factory: FACTORY, leansphincs_verifier: LEANSPHINCS_VERIFIER, secp256k1_verifier: SECP_VERIFIER, paymaster: PAYMASTER, note: "verifier and paymaster addresses are stand-ins; the draft leaves final verifier addresses open" },
  cases,
};
writeFileSync(new URL("./fixtures.json", import.meta.url), JSON.stringify(fixtures, null, 1) + "\n");
console.log(`wrote fixtures.json: ${positives.length} positive, ${negatives.length} negative`);
