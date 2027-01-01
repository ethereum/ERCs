// Meta-test: the verifier must notice tampering. Flips one hex nibble of every expected field of
// every positive case and requires a failure, and requires the generator to be deterministic.
import { readFileSync, writeFileSync, mkdtempSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { lib } from "./lib-node.mjs";
import { runCase } from "./core.mjs";

const path = new URL("./fixtures.json", import.meta.url);
const raw = readFileSync(path, "utf8");
const fx = JSON.parse(raw);
let bad = 0, n = 0;
for (const c of fx.cases.filter((k) => k.kind === "positive")) {
  for (const k of Object.keys(c.expected)) {
    const t = structuredClone(c);
    const v = t.expected[k];
    t.expected[k] = v.slice(0, -1) + (v.endsWith("0") ? "1" : "0");
    n++;
    if ((await runCase(lib, fx.params, t)).ok) { bad++; console.log(`NOT DETECTED ${c.id}.${k}`); }
  }
}
execFileSync("node", ["generate.mjs"], { cwd: new URL(".", import.meta.url).pathname });
if (readFileSync(path, "utf8") !== raw) { bad++; console.log("generator is not deterministic"); }
console.log(bad ? `selftest FAILED (${bad})` : `selftest ok: ${n} tampered fields all detected, generator deterministic`);
process.exit(bad ? 1 : 0);
