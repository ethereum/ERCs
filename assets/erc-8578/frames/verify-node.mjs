// Runs every case under Node. Exit 1 if a positive fails or a negative is accepted.
import { readFileSync } from "node:fs";
import { runCase } from "./core.mjs";
const fx = JSON.parse(readFileSync(new URL("./fixtures.json", import.meta.url), "utf8"));
let bad = 0;
for (const c of fx.cases) {
  const r = runCase(c);
  if (!r.ok) bad++;
  console.log(`${r.ok ? "PASS" : "FAIL"} ${c.kind.padEnd(8)} ${c.id}  ${r.detail}`);
}
console.log(`${fx.cases.length - bad}/${fx.cases.length} as expected (${fx.devnet}, gas MODELLED)`);
process.exit(bad ? 1 : 0);
