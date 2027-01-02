// Browser entry. Serve the parent directory with any static server and open derivation/index.html in Chrome or Brave.
// A wallet can import runCase from ./core.mjs and pass its own `lib` to run the same fixtures.
import { hmac } from "../node_modules/@noble/hashes/hmac.js";
import { sha256, sha512 } from "../node_modules/@noble/hashes/sha2.js";
import { expand } from "../node_modules/@noble/hashes/hkdf.js";
import { keccak_256, sha3_256 } from "../node_modules/@noble/hashes/sha3.js";
import { secp256k1 } from "../node_modules/@noble/curves/secp256k1.js";
import { ml_kem1024 } from "../node_modules/@noble/post-quantum/ml-kem.js";
import { runCase } from "./core.mjs";

const lib = { hmac, sha256, sha512, expand, keccak_256, sha3_256, secp256k1, ml_kem1024 };
const out = document.getElementById("out");
const status = document.getElementById("status");
try {
  const fx = await (await fetch("./fixtures.json")).json();
  let bad = 0;
  const lines = [];
  for (const c of fx.cases) {
    const r = await runCase(lib, fx.params, c);
    if (!r.ok) bad++;
    lines.push(`${r.ok ? "PASS" : "FAIL"} ${c.kind.padEnd(8)} ${c.id}  ${r.detail.slice(0, 160)}`);
  }
  lines.push(`${fx.cases.length - bad}/${fx.cases.length} as expected`);
  out.textContent = lines.join("\n");
  status.textContent = bad ? "FAIL" : "PASS";
  document.title = bad ? "FAIL" : "PASS";
} catch (e) {
  out.textContent = String(e && e.stack ? e.stack : e);
  status.textContent = "ERROR";
  document.title = "ERROR";
}
