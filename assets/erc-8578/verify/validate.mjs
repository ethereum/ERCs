// Validates every shared interop fixture file against the strict schema, plus MANIFEST.json.
//   node validate.mjs      exit 0 only if every file is valid
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { join } from "node:path";
import { validate, validateSuite, SUITE_SCHEMAS } from "./schema.mjs";

const root = join(fileURLToPath(new URL(".", import.meta.url)), "..");
const manifestSchema = { t: "obj", props: {
  name: { t: "str", re: /^.+$/ }, suite_version: { t: "str", re: /^\d+\.\d+\.\d+$/ }, author: { t: "lit", v: "Sirius (@siriusthemaster)" },
  pinned_devnet: { t: "lit", v: "hegota-devnet-2" }, note: { t: "str" },
  fixtures: { t: "arr", min: 3, max: 3, of: { t: "obj", props: { suite: { t: "enum", v: Object.keys(SUITE_SCHEMAS) }, path: { t: "str", re: /^[a-z]+\/fixtures\.json$/ }, cases: { t: "int", min: 1 }, sha256: { t: "str", re: /^[0-9a-f]{64}$/ } }, opt: [] } },
}, opt: [] };

export function validateAll() {
  const out = [];
  const m = JSON.parse(readFileSync(join(root, "MANIFEST.json"), "utf8"));
  out.push({ name: "MANIFEST.json", errors: validate(m, manifestSchema), cases: m.fixtures.length });
  for (const s of Object.keys(SUITE_SCHEMAS)) {
    const fx = JSON.parse(readFileSync(join(root, s, "fixtures.json"), "utf8"));
    out.push({ name: `${s}/fixtures.json`, errors: validateSuite(s, fx), cases: fx.cases.length });
  }
  return out;
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const res = validateAll();
  let bad = 0;
  for (const r of res) {
    console.log(`${r.errors.length ? "FAIL" : "ok  "} ${r.name} (${r.cases})`);
    for (const e of r.errors.slice(0, 20)) console.log(`     ${e}`);
    bad += r.errors.length;
  }
  console.log(bad ? `schema: FAIL (${bad} problems)` : `schema: ok (${res.length} files, strict)`);
  process.exit(bad ? 1 : 0);
}
