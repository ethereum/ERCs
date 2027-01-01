// Independent cross-check: re-derives the first case with a different noble version
// (the SDK's top-level @noble/hashes 1.8.2 and @noble/curves 1.9.8) and compares to the fixture.
import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
const req = createRequire(new URL("./package.json", import.meta.url));
const { hmac } = req("@noble/hashes/hmac");
const { sha512, sha256 } = req("@noble/hashes/sha2");
const { expand } = req("@noble/hashes/hkdf");
const { secp256k1 } = req("@noble/curves/secp256k1");
const { pbkdf2 } = req("@noble/hashes/pbkdf2");
const hex = (b) => "0x" + Buffer.from(b).toString("hex");
const textEncoder = new TextEncoder();
const fx = JSON.parse(readFileSync(new URL("./fixtures.json", import.meta.url), "utf8"));
let bad = 0;
const N = secp256k1.CURVE.n;
for (const c of fx.cases.filter((k) => k.kind === "positive")) {
  const i = c.input, x = c.expected;
  const seed = pbkdf2(sha512, textEncoder.encode(i.mnemonic), textEncoder.encode("mnemonic" + i.passphrase), { c: 2048, dkLen: 64 });
  const M = hmac(sha512, textEncoder.encode("Ethereum PQ seed"), seed);
  const ch = (n, idx) => { const d = new Uint8Array(37); d.set(n[0], 1); new DataView(d.buffer).setUint32(33, idx + 2 ** 31); const I = hmac(sha512, n[1], d); return [I.slice(0, 32), I.slice(32)]; };
  const path = (r) => [5564, 3, r, i.index].reduce(ch, [M.slice(0, 32), M.slice(32)]);
  const v = path(1), s = path(0);
  const info = (a, L) => { const b = textEncoder.encode(a); const o = new Uint8Array(b.length + 2); o.set(b); o[b.length] = L >> 8; o[b.length + 1] = L & 255; return o; };
  const sc = (k) => { let t = 0n; for (const b of expand(sha256, k, info("secp256k1", 48), 48)) t = (t << 8n) | BigInt(b); return (t % (N - 1n)) + 1n; };
  const got = {
    bip39_seed: hex(seed), master_key: hex(M.slice(0, 32)),
    spending_pk: hex(secp256k1.getPublicKey(sc(s[0]), true)), viewing_pk_ec: hex(secp256k1.getPublicKey(sc(v[0]), true)),
    kem_seed_d_z: hex(expand(sha256, v[0], info("ML-KEM-1024", 64), 64)),
  };
  for (const k of Object.keys(got)) if (got[k] !== x[k]) { bad++; console.log(`MISMATCH ${c.id} ${k}`); }
}
// Well-known BIP-39 value for the "abandon ... about" mnemonic with an empty passphrase.
const known = "0x5eb00bbddcf069084889a8ab9155568165f5c453ccb85e70811aaed6f6da5fc19a5ac40b389cd370d086206dec8aa6c43daea6690f20ad3d8d48b2d2ce9e38e4";
if (fx.cases[0].expected.bip39_seed !== known) { bad++; console.log("MISMATCH known BIP-39 seed"); }
console.log(bad ? `crosscheck FAILED (${bad})` : "crosscheck ok: seed, master, spending/viewing pk and KEM seed agree under noble hashes 1.8.2 / curves 1.9.8");
process.exit(bad ? 1 : 0);
