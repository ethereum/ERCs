// Optional cross-check of the cost model against a second local oracle: the intrinsic-cost vectors that
// stream E generated from a local execution-specs checkout (vectors/devnet2-intrinsic.json).
// Pass the path as argv[2] or set E_VECTORS. Exits 0 with "skipped" when the file is absent.
import { existsSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { modelGas, encodeFrame } from "./core.mjs";
const p = process.argv[2] ?? process.env.E_VECTORS ?? `${homedir()}/wt/e/8141-stealth-frames/vectors/devnet2-intrinsic.json`;
if (!existsSync(p)) { console.log(`crosscheck skipped: ${p} not found`); process.exit(0); }
const j = JSON.parse(readFileSync(p, "utf8"));
let bad = 0, n = 0;
for (const c of j.cases) {
  const frames = c.frames.map((f) => ({ mode: f.mode, flags: f.flags, target: f.target, limits: { execution: Number(f.executionGas), state: Number(f.stateGas) }, value: Number(f.value ?? 0), data: f.data }));
  const sender = "0x" + "ee".repeat(20);
  const g = modelGas({ sender, frames });
  const rl = frames.reduce((s, f) => s + encodeFrame(f).length, 0);
  const ok = String(g.frame_tx_intrinsic_gas) === c.intrinsicExecution && String(g.calldata_floor_gas) === c.calldataFloor && rl === c.frames.reduce((s, f) => s + f.rlpLength, 0);
  n++; if (!ok) { bad++; console.log(`MISMATCH ${c.name}: model ${g.frame_tx_intrinsic_gas}/${g.calldata_floor_gas} oracle ${c.intrinsicExecution}/${c.calldataFloor}`); }
}
console.log(bad ? `crosscheck FAILED ${bad}/${n}` : `crosscheck ok: ${n} cases agree with the EELS-derived vectors (intrinsic, floor, RLP length)`);
process.exit(bad ? 1 : 0);
