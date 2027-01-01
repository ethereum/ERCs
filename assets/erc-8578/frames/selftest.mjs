// Meta-test: tampering must be detected, the generator must be deterministic, and no empty or zero
// target may ever resolve to the sender.
import { readFileSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { runCase, resolveTarget, validateTx, modelGas } from "./core.mjs";
const path = new URL("./fixtures.json", import.meta.url);
const raw = readFileSync(path, "utf8");
const fx = JSON.parse(raw);
let bad = 0, n = 0;
const miss = (m) => { bad++; console.log("NOT DETECTED " + m); };
for (const c of fx.cases.filter((k) => k.kind === "positive")) {
  for (const k of ["frame_tx_intrinsic_gas", "calldata_floor_gas", "standard_gas_limit", "max_gas", "content_bytes"]) {
    const t = structuredClone(c); t.expected.gas_modelled_9000[k] += 1; n++;
    if (runCase(t).ok) miss(`${c.id}.${k}`);
  }
  const t = structuredClone(c); t.expected.resolved_targets[0] = "0x" + "77".repeat(20); n++;
  if (runCase(t).ok) miss(`${c.id}.resolved`);
  // the old 12,000 price must not satisfy the 9,000 expectation
  const o = structuredClone(c); o.expected.gas_modelled_9000.frame_tx_intrinsic_gas += 3000; n++;
  if (runCase(o).ok) miss(`${c.id}.old-12000`);
  // every frame, one at a time, with an empty and a zero target: always rejected, never the sender
  for (let i = 0; i < c.tx.frames.length; i++) for (const bt of ["0x", null, "0x" + "00".repeat(20)]) {
    const t2 = structuredClone(c.tx); t2.frames[i].target = bt; n++;
    const v = validateTx(t2);
    if (v.ok) miss(`${c.id} frame ${i} target ${bt}`);
    try { resolveTarget(t2.frames[i]); miss(`${c.id} frame ${i} resolved ${bt}`); } catch {}
  }
}
for (const c of fx.cases.filter((k) => k.kind === "negative")) {
  const t = structuredClone(c); t.expected.code = "other"; n++;
  if (runCase(t).ok) miss(`${c.id}.code`);
  const f = structuredClone(c); f.expected.frame += 1; n++;
  if (runCase(f).ok) miss(`${c.id}.frame`);
}
const dm = (tx) => modelGas(tx, 9000).frame_tx_intrinsic_gas - modelGas(tx, 12000).frame_tx_intrinsic_gas;
for (const c of fx.cases.filter((k) => k.kind === "positive")) if (dm(c.tx) !== -3000) miss(`${c.id} delta`);
execFileSync("node", ["generate.mjs"], { cwd: new URL(".", import.meta.url).pathname });
if (readFileSync(path, "utf8") !== raw) { bad++; console.log("generator is not deterministic"); }
console.log(bad ? `selftest FAILED (${bad})` : `selftest ok: ${n} tamperings all detected, generator deterministic, 9,000 vs 12,000 delta is 3,000 on every positive`);
process.exit(bad ? 1 : 0);
