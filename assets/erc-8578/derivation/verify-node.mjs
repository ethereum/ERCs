// Runs every case in fixtures.json under Node. Exit 1 if any positive fails or any negative is accepted.
import { readFileSync } from "node:fs";
import { lib } from "./lib-node.mjs";
import { runCase } from "./core.mjs";

const fx = JSON.parse(readFileSync(new URL("./fixtures.json", import.meta.url), "utf8"));
let bad = 0;
for (const c of fx.cases) {
  const r = await runCase(lib, fx.params, c);
  if (!r.ok) bad++;
  console.log(`${r.ok ? "PASS" : "FAIL"} ${c.kind.padEnd(8)} ${c.id}  ${r.detail.slice(0, 200)}`);
}
console.log(`${fx.cases.length - bad}/${fx.cases.length} as expected`);
process.exit(bad ? 1 : 0);
