// Writes or verifies MANIFEST.json: sha256 of every shared interop fixture file.
//   node manifest.mjs           verify (exit 1 on any mismatch, missing or unlisted fixture file)
//   node manifest.mjs --write   rewrite MANIFEST.json (deterministic, no timestamps)
// Local only, no dependencies, Node 22.
import { readFileSync, writeFileSync, readdirSync, existsSync } from "node:fs";
import { createHash } from "node:crypto";
import { fileURLToPath } from "node:url";
import { join } from "node:path";

const root = fileURLToPath(new URL(".", import.meta.url));
const SUITES = ["derivation", "frames", "receipts"];
const sha256 = (p) => createHash("sha256").update(readFileSync(p)).digest("hex");
const count = (p) => JSON.parse(readFileSync(p, "utf8")).cases.length;

export function build() {
  return {
    name: "eip8571-pq-stealth-keystore-interop",
    suite_version: "1.0.0",
    author: "Sirius (@siriusthemaster)",
    pinned_devnet: "hegota-devnet-2",
    note: "Test material only. Disposable placeholders, no keys, no network. Hashes are sha256 of the raw file bytes.",
    fixtures: SUITES.map((s) => {
      const path = `${s}/fixtures.json`;
      return { suite: s, path, cases: count(join(root, path)), sha256: sha256(join(root, path)) };
    }),
  };
}

export function verify() {
  const m = JSON.parse(readFileSync(join(root, "MANIFEST.json"), "utf8"));
  const problems = [];
  for (const f of m.fixtures) {
    const p = join(root, f.path);
    if (!existsSync(p)) { problems.push(`missing ${f.path}`); continue; }
    const h = sha256(p);
    if (h !== f.sha256) problems.push(`sha256 mismatch ${f.path}: manifest ${f.sha256}, file ${h}`);
    else if (count(p) !== f.cases) problems.push(`case count mismatch ${f.path}`);
  }
  // any fixtures*.json under a suite folder (outside vendor) must be listed
  const listed = new Set(m.fixtures.map((f) => f.path));
  for (const s of readdirSync(root, { withFileTypes: true }).filter((d) => d.isDirectory())) {
    for (const e of readdirSync(join(root, s.name))) {
      if (/^fixtures.*\.json$/.test(e) && !listed.has(`${s.name}/${e}`)) problems.push(`unlisted fixture ${s.name}/${e}`);
    }
  }
  return { manifest: m, problems };
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  if (process.argv.includes("--write")) {
    writeFileSync(join(root, "MANIFEST.json"), JSON.stringify(build(), null, 2) + "\n");
    console.log("MANIFEST.json written");
  }
  const { manifest, problems } = verify();
  for (const f of manifest.fixtures) console.log(`${problems.some((p) => p.includes(f.path)) ? "FAIL" : "ok  "} ${f.path} ${f.cases} cases ${f.sha256}`);
  for (const p of problems) console.error(p);
  console.log(problems.length ? "manifest: FAIL" : "manifest: ok");
  process.exit(problems.length ? 1 : 0);
}
