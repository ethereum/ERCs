// Pure derivation and scan logic shared by the Node runner and the browser page.
// All primitives are injected through `lib`, so the same file runs unchanged in both.
// lib = { hmac, sha512, sha256, expand, keccak_256, sha3_256, secp256k1, ml_kem1024 }
// Test material only. Nothing here touches a network or a real key.

const textEncoder = new TextEncoder();
const H = 2 ** 31;

export const hex = (b) => "0x" + Array.from(b, (x) => x.toString(16).padStart(2, "0")).join("");
export function unhex(s) {
  if (typeof s !== "string" || !/^0x([0-9a-fA-F]{2})*$/.test(s)) throw new Error("bad hex");
  const out = new Uint8Array((s.length - 2) / 2);
  for (let i = 0; i < out.length; i++) out[i] = parseInt(s.slice(2 + 2 * i, 4 + 2 * i), 16);
  return out;
}
export const cat = (...parts) => {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let o = 0;
  for (const p of parts) { out.set(p, o); o += p.length; }
  return out;
};
const be32 = (x) => { const o = new Uint8Array(32); for (let i = 31; i >= 0; i--) { o[i] = Number(x & 255n); x >>= 8n; } return o; };
const os2ip = (b) => b.reduce((a, v) => (a << 8n) | BigInt(v), 0n);
const eq = (a, b) => a.length === b.length && a.every((v, i) => v === b[i]);

export class Reject extends Error {
  constructor(code, detail = "") { super(detail ? `${code}: ${detail}` : code); this.code = code; }
}

/** BIP-39 seed: PBKDF2-HMAC-SHA512, 2048 rounds, via WebCrypto (Node 22 and browsers). */
export async function bip39Seed(mnemonic, passphrase) {
  const pw = textEncoder.encode(mnemonic.normalize("NFKD"));
  const salt = textEncoder.encode(("mnemonic" + passphrase).normalize("NFKD"));
  const key = await crypto.subtle.importKey("raw", pw, "PBKDF2", false, ["deriveBits"]);
  return new Uint8Array(await crypto.subtle.deriveBits({ name: "PBKDF2", hash: "SHA-512", salt, iterations: 2048 }, key, 512));
}

export function makeDeriver(lib, P) {
  const { hmac, sha512, sha256, expand, secp256k1 } = lib;
  const N = secp256k1.Point.Fn.ORDER;
  const master = (seed) => { const I = hmac(sha512, textEncoder.encode(P.master_key_domain), seed); return [I.slice(0, 32), I.slice(32)]; };
  const child = ([k, c], i) => {
    if (!(Number.isInteger(i) && i >= 0 && i < H)) throw new Reject("bad_index");
    const d = new Uint8Array(37); d.set(k, 1); new DataView(d.buffer).setUint32(33, i + H, false);
    const I = hmac(sha512, c, d); return [I.slice(0, 32), I.slice(32)];
  };
  const node = (seed, path) => path.reduce(child, master(seed));
  const comp = (key, alg, L) => {
    const a = textEncoder.encode(alg); const info = new Uint8Array(a.length + 2); info.set(a);
    new DataView(info.buffer).setUint16(a.length, L, false);
    return expand(sha256, key, info, L);
  };
  const scalar = (key) => (os2ip(comp(key, "secp256k1", 48)) % (N - 1n)) + 1n;
  return { master, node, comp, scalar, N };
}

/** Recipient key material from the seed, per the PQ Stealth Key Derivation ERC with ML-KEM-1024. */
export function deriveRecipient(lib, P, seed, schemeId, index) {
  const D = makeDeriver(lib, P);
  const spend = D.node(seed, [P.purpose, schemeId, 0, index]);
  const view = D.node(seed, [P.purpose, schemeId, 1, index]);
  const spending_sk = be32(D.scalar(spend[0]));
  const viewing_sk = be32(D.scalar(view[0]));
  const kem_seed = D.comp(view[0], P.kem_alg, 64);
  const kem = lib.ml_kem1024.keygen(kem_seed);
  const spending_pk = lib.secp256k1.getPublicKey(spending_sk, true);
  const viewing_pk = lib.secp256k1.getPublicKey(viewing_sk, true);
  return {
    master_key: lib.hmac(lib.sha512, textEncoder.encode(P.master_key_domain), seed).slice(0, 32),
    spend_node_key: spend[0], view_node_key: view[0],
    spending_sk, viewing_sk, spending_pk, viewing_pk, kem_seed, ek: kem.publicKey, dk: kem.secretKey,
  };
}

export const meta8441 = (r) => cat(r.spending_pk, r.viewing_pk, r.ek);

export function bootstrapMeta(lib, P, r, b) {
  const meta = cat(meta8441(r), unhex(b.verifier), unhex(b.claim_key), Uint8Array.of(b.mode));
  return { meta, key_id: lib.keccak_256(cat(unhex(b.verifier), unhex(b.claim_key))) };
}

const addr = (lib, pkCompressed) => {
  const u = lib.secp256k1.Point.fromBytes(pkCompressed).toBytes(false);
  return lib.keccak_256(u.slice(1)).slice(12);
};

/** hybrid_combine, offset, view tag and the stealth outputs from ss (ERC-8441 Sections 1 and 1.1). */
export function fromSecret(lib, P, ss, spending_pk, bootstrap) {
  const base = lib.sha256(cat(textEncoder.encode(P.offset_ds), ss));
  const off = os2ip(base);
  const N = lib.secp256k1.Point.Fn.ORDER;
  if (!(off > 0n && off < N)) throw new Reject("offset_out_of_range");
  const view_tag = lib.sha256(cat(textEncoder.encode(P.view_tag_ds), ss))[0];
  const stealth_pk = lib.secp256k1.Point.fromBytes(spending_pk).add(lib.secp256k1.Point.BASE.multiply(off)).toBytes(true);
  const out = { view_tag, offset: base, stealth_pk, ec_addr: addr(lib, stealth_pk) };
  if (bootstrap) {
    const mode = bootstrap.mode;
    const ecAddr = mode === 2 ? out.ec_addr : new Uint8Array(20);
    const salt = lib.keccak_256(cat(textEncoder.encode(P.salt_ds), ss));
    const initcode = cat(unhex(P.initcode_prefix), bootstrap.key_id, Uint8Array.of(mode), ecAddr);
    const h = lib.keccak_256(cat(Uint8Array.of(0xff), unhex(P.factory), salt, lib.keccak_256(initcode)));
    out.salt = salt; out.initcode_keccak = lib.keccak_256(initcode); out.account = h.slice(12);
  }
  return out;
}

const combine = (lib, P, ss_ec, ss_pq, epk, ct, viewing_pk, ek) =>
  lib.sha3_256(cat(textEncoder.encode(P.hybrid_ds), ss_ec, ss_pq, epk, ct, viewing_pk, ek));

/** Sender side with pinned randomness: fixed ephemeral scalar and fixed ML-KEM message m. */
export function send(lib, P, meta, eph_sk, m, bootstrap) {
  const spending_pk = meta.slice(0, 33), viewing_pk = meta.slice(33, 66), ek = meta.slice(66, 66 + P.ek_len);
  const epk = lib.secp256k1.getPublicKey(eph_sk, true);
  const ss_ec = lib.secp256k1.getSharedSecret(eph_sk, viewing_pk, true).slice(1);
  const { cipherText: ct, sharedSecret: ss_pq } = lib.ml_kem1024.encapsulate(ek, m);
  const ss = combine(lib, P, ss_ec, ss_pq, epk, ct, viewing_pk, ek);
  return { epk, ct, ss_ec, ss_pq, ss, ...fromSecret(lib, P, ss, spending_pk, bootstrap) };
}

/**
 * Recipient scan of one announcement. Throws Reject(code) for every refusal, in a fixed order:
 * scheme, suite, meta length, ek check, ciphertext length, view tag, address.
 */
export function scan(lib, P, r, ann) {
  if (ann.schemeId !== P.scheme_id) throw new Reject("wrong_scheme", `schemeId ${ann.schemeId}`);
  if (ann.suite !== P.suite) throw new Reject("suite_mismatch", `suite ${ann.suite}`);
  const meta = unhex(ann.meta);
  const plain = P.meta_8441_len, boot = P.meta_bootstrap_len;
  if (meta.length !== plain && meta.length !== boot) throw new Reject("truncated_key", `meta length ${meta.length}`);
  const ek = meta.slice(66, 66 + P.ek_len);
  try { lib.ml_kem1024.encapsulate(ek, new Uint8Array(32)); }
  catch (e) { throw new Reject("invalid_ek", String(e.message ?? e)); }
  const ct = unhex(ann.ct);
  if (ct.length !== P.ct_len) throw new Reject("bad_ciphertext_length", `ct length ${ct.length}`);
  const epk = unhex(ann.epk);
  const ss_ec = lib.secp256k1.getSharedSecret(r.viewing_sk, epk, true).slice(1);
  const ss_pq = lib.ml_kem1024.decapsulate(ct, r.dk);
  const ss = combine(lib, P, ss_ec, ss_pq, epk, ct, r.viewing_pk, r.ek);
  let bootstrap;
  if (meta.length === boot) {
    const mode = meta[boot - 1];
    if (mode !== 1 && mode !== 2) throw new Reject("bad_mode", `mode ${mode}`);
    const verifier = meta.slice(plain, plain + 20), claim = meta.slice(plain + 20, plain + 52);
    bootstrap = { mode, key_id: lib.keccak_256(cat(verifier, claim)) };
  }
  const o = fromSecret(lib, P, ss, r.spending_pk, bootstrap);
  if (o.view_tag !== ann.view_tag) throw new Reject("view_tag_mismatch", `got ${ann.view_tag} want ${o.view_tag}`);
  const want = bootstrap ? o.account : o.ec_addr;
  if (!eq(want, unhex(ann.stealth_address))) throw new Reject("address_mismatch");
  return { ss, ...o };
}

/** Runs one fixture case. Returns {id, ok, detail}; ok means the case behaved as the fixture says. */
export async function runCase(lib, P, c) {
  try {
    if (c.kind === "positive") return await runPositive(lib, P, c);
    return await runNegative(lib, P, c);
  } catch (e) {
    return { id: c.id, ok: false, detail: `unexpected error: ${e && e.stack ? e.stack.split("\n")[0] : e}` };
  }
}

async function runPositive(lib, P, c) {
  const i = c.input, x = c.expected;
  const seed = await bip39Seed(i.mnemonic, i.passphrase);
  const r = deriveRecipient(lib, P, seed, i.schemeId, i.index);
  const bs = i.bootstrap ? { ...i.bootstrap } : null;
  const bm = bs ? bootstrapMeta(lib, P, r, bs) : null;
  const plain = meta8441(r);
  const meta = bm ? bm.meta : plain;
  const checks = [
    ["bip39_seed", hex(seed), x.bip39_seed], ["master_key", hex(r.master_key), x.master_key],
    ["spend_node_key", hex(r.spend_node_key), x.spend_node_key], ["view_node_key", hex(r.view_node_key), x.view_node_key],
    ["spending_pk", hex(r.spending_pk), x.spending_pk], ["viewing_pk_ec", hex(r.viewing_pk), x.viewing_pk_ec],
    ["kem_seed_d_z", hex(r.kem_seed), x.kem_seed_d_z],
    ["ek_length", String(r.ek.length), String(P.ek_len)], ["ek_keccak256", hex(lib.keccak_256(r.ek)), x.ek_keccak256],
    ["meta_8441_length", String(plain.length), String(P.meta_8441_len)], ["meta_8441_keccak256", hex(lib.keccak_256(plain)), x.meta_8441_keccak256],
  ];
  if (bm) checks.push(["meta_bootstrap_length", String(bm.meta.length), String(P.meta_bootstrap_len)],
    ["meta_bootstrap_keccak256", hex(lib.keccak_256(bm.meta)), x.meta_bootstrap_keccak256], ["key_id", hex(bm.key_id), x.key_id]);
  const s = send(lib, P, meta, unhex(i.eph_sk), unhex(i.kem_msg), bm ? { mode: bs.mode, key_id: bm.key_id } : null);
  checks.push(["epk", hex(s.epk), x.epk], ["ct_length", String(s.ct.length), String(P.ct_len)], ["ct_keccak256", hex(lib.keccak_256(s.ct)), x.ct_keccak256],
    ["ss_ec", hex(s.ss_ec), x.ss_ec], ["ss_pq", hex(s.ss_pq), x.ss_pq], ["ss", hex(s.ss), x.ss],
    ["view_tag", hex(Uint8Array.of(s.view_tag)), x.view_tag], ["stealth_pk", hex(s.stealth_pk), x.stealth_pk], ["ec_addr", hex(s.ec_addr), x.ec_addr]);
  if (bm) checks.push(["salt", hex(s.salt), x.salt], ["initcode_keccak256", hex(s.initcode_keccak), x.initcode_keccak256], ["account", hex(s.account), x.account]);
  const bad = checks.filter(([, got, want]) => got !== want).map(([n, got, want]) => `${n}: got ${got} want ${want}`);
  if (bad.length) return { id: c.id, ok: false, detail: bad.join("; ") };
  // Recipient scan of the announcement the sender built must accept and agree on ss.
  const got = scan(lib, P, r, { schemeId: P.scheme_id, suite: P.suite, meta: hex(meta), ct: hex(s.ct), epk: hex(s.epk),
    view_tag: s.view_tag, stealth_address: hex(bm ? s.account : s.ec_addr) });
  if (hex(got.ss) !== x.ss) return { id: c.id, ok: false, detail: "scan ss differs" };
  return { id: c.id, ok: true, detail: `${checks.length} fields and scan` };
}

async function runNegative(lib, P, c) {
  const base = c.base_input;
  const seed = await bip39Seed(base.mnemonic, base.passphrase);
  const r = deriveRecipient(lib, P, seed, base.schemeId, base.index);
  try { scan(lib, P, r, c.announcement); }
  catch (e) {
    if (!(e instanceof Reject)) throw e;
    return e.code === c.expect_error
      ? { id: c.id, ok: true, detail: `rejected: ${e.message}` }
      : { id: c.id, ok: false, detail: `wrong rejection: got ${e.code}, want ${c.expect_error}` };
  }
  return { id: c.id, ok: false, detail: "accepted a negative case" };
}
