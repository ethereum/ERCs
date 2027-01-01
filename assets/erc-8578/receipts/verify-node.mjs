// Runs every case under Node. Exit 1 if a positive is rejected or a negative is accepted or gives another reason.
import { readFileSync } from "node:fs";
import { runCase } from "./core.mjs";
const fx = JSON.parse(readFileSync(new URL("./fixtures.json", import.meta.url), "utf8"));
let bad = 0;
for (const c of fx.cases) {
  const r = await runCase(c, fx);
  if (!r.ok) bad++;
  console.log(`${r.ok ? "PASS" : "FAIL"} ${c.kind.padEnd(8)} ${c.id.padEnd(40)} ${c.expected.verdict}/${c.expected.reason}  ${r.detail}`);
}
console.log(`${fx.cases.length - bad}/${fx.cases.length} as expected`);
process.exit(bad ? 1 : 0);
