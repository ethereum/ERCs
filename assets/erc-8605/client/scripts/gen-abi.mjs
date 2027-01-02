// Regenerates src/abi.ts from the Foundry build output (run `forge build` in ../reference first).
import { readFileSync, writeFileSync } from "node:fs";
const names = ["TokyoWork", "JuryArbiter", "JobStats"];
let out = "// Generated from ../reference/out by scripts/gen-abi.mjs. Do not edit.\n";
for (const n of names) {
  const j = JSON.parse(readFileSync(`../reference/out/${n}.sol/${n}.json`, "utf8"));
  out += `export const ${n[0].toLowerCase() + n.slice(1)}Abi = ${JSON.stringify(j.abi)} as const;\n`;
}
writeFileSync("src/abi.ts", out);
console.log("wrote src/abi.ts");
