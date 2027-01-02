// One command for the whole shared interop suite, local only.
//   node run.mjs                run manifest, Node suites and headless browser
//   node run.mjs --node-only    skip the browser step
//   node run.mjs --browser-only manifest plus browser step only
// Exit 0 only if every step passes. BROWSER=/path/to/chrome overrides the browser binary.
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { join } from "node:path";

const root = fileURLToPath(new URL(".", import.meta.url));
const nodeOnly = process.argv.includes("--node-only");
const browserOnly = process.argv.includes("--browser-only");
const steps = [{ name: "manifest", dir: ".", file: "manifest.mjs" }];
for (const s of ["derivation", "frames", "receipts"]) {
  if (!browserOnly) {
    steps.push({ name: `${s} node`, dir: s, file: "verify-node.mjs" }, { name: `${s} selftest`, dir: s, file: "selftest.mjs" });
    if (s === "receipts") steps.push({ name: "receipts sender-guard", dir: s, file: "sender-guard.test.mjs" });
  }
  if (!nodeOnly) steps.push({ name: `${s} browser`, dir: s, file: "run-browser.mjs" });
}
if (!browserOnly) steps.push({ name: "schema validate", dir: "verify", file: "validate.mjs" }, { name: "roundtrip negatives", dir: "verify", file: "roundtrip-negative.mjs" });
const results = [];
for (const st of steps) {
  const r = spawnSync(process.execPath, [st.file], { cwd: join(root, st.dir), encoding: "utf8", timeout: 300000 });
  const lines = `${r.stdout}${r.stderr}`.trim().split("\n");
  const ok = r.status === 0;
  results.push({ ...st, ok });
  console.log(`${ok ? "PASS" : "FAIL"} ${st.name.padEnd(24)} ${lines.filter(Boolean).slice(-1)[0] ?? ""}`);
  if (!ok) console.log(lines.slice(-15).map((l) => `     ${l}`).join("\n"));
}
const failed = results.filter((r) => !r.ok);
console.log(failed.length ? `interop suite: FAIL (${failed.length} of ${results.length} steps)` : `interop suite: PASS (${results.length} steps)`);
process.exit(failed.length ? 1 : 0);
