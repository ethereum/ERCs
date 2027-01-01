// Generates fixtures.json. Deterministic: every random input is a fixed label hash.
// Seeds are public BIP-39 test mnemonics. Nothing here is a real key. Run: node generate.mjs
import { writeFileSync } from "node:fs";
import { lib, ml_kem768 } from "./lib-node.mjs";
import { bip39Seed, deriveRecipient, bootstrapMeta, meta8441, send, hex, unhex, cat } from "./core.mjs";

const textEncoder = new TextEncoder();
const lab = (s) => hex(lib.sha256(textEncoder.encode(s)));

const P = {
  suite: "ML-KEM-1024", scheme_id: 3, purpose: 5564, kem_alg: "ML-KEM-1024",
  master_key_domain: "Ethereum PQ seed",
  hybrid_ds: "pq-stealth/hybrid-payment/v1", offset_ds: "pq-stealth/offset/v1", view_tag_ds: "pq-stealth/view-tag/v1",
  salt_ds: "PQSAB/salt/v1",
  factory: "0x4e59b44847b379578588920cA78FbF26c0B4956C",
  // ACCOUNT_INITCODE_PREFIX is TBD in the draft. This is a pinned stand-in so the fixtures are
  // deterministic. It is NOT the reference account code. Replace it when the draft fixes the prefix.
  initcode_prefix: hex(textEncoder.encode("C259-TEST-INITCODE-PREFIX-NOT-THE-REFERENCE-ACCOUNT")),
  ek_len: 1568, ct_len: 1568, meta_8441_len: 1634, meta_bootstrap_len: 1687,
};
const NOTE_ANN = { leanSPHINCS_verifier_placeholder: "0x" + "11".repeat(20) };
const MNEM_A = "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about";
const MNEM_B = "legal winner thank year wave sausage worth useful legal winner thank yellow";
const boot = (label, mode) => ({ verifier: NOTE_ANN.leanSPHINCS_verifier_placeholder, claim_key: hex(lib.keccak_256(textEncoder.encode(label))), mode });

const specs = [
  { id: "pos-plain-idx0", mnemonic: MNEM_A, passphrase: "", index: 0 },
  { id: "pos-bootstrap-pq-idx1", mnemonic: MNEM_A, passphrase: "", index: 1, bootstrap: boot("c259/claim/pq", 1) },
  { id: "pos-bootstrap-and-passphrase", mnemonic: MNEM_A, passphrase: "TREZOR", index: 0, bootstrap: boot("c259/claim/and", 2) },
  { id: "pos-plain-other-seed-idx5", mnemonic: MNEM_B, passphrase: "", index: 5 },
];

const cases = [];
const built = {};
for (const s of specs) {
  const input = { mnemonic: s.mnemonic, passphrase: s.passphrase, schemeId: 3, index: s.index,
    eph_sk: lab(`c259/eph/${s.id}`), kem_msg: lab(`c259/m/${s.id}`), ...(s.bootstrap ? { bootstrap: s.bootstrap } : {}) };
  const seed = await bip39Seed(s.mnemonic, s.passphrase);
  const r = deriveRecipient(lib, P, seed, 3, s.index);
  const bm = s.bootstrap ? bootstrapMeta(lib, P, r, s.bootstrap) : null;
  const plain = meta8441(r), meta = bm ? bm.meta : plain;
  const t = send(lib, P, meta, unhex(input.eph_sk), unhex(input.kem_msg), bm ? { mode: s.bootstrap.mode, key_id: bm.key_id } : null);
  const expected = {
    bip39_seed: hex(seed), master_key: hex(r.master_key), spend_node_key: hex(r.spend_node_key), view_node_key: hex(r.view_node_key),
    spending_pk: hex(r.spending_pk), viewing_pk_ec: hex(r.viewing_pk), kem_seed_d_z: hex(r.kem_seed),
    ek_keccak256: hex(lib.keccak_256(r.ek)), meta_8441_keccak256: hex(lib.keccak_256(plain)),
    ...(bm ? { meta_bootstrap_keccak256: hex(lib.keccak_256(bm.meta)), key_id: hex(bm.key_id) } : {}),
    epk: hex(t.epk), ct_keccak256: hex(lib.keccak_256(t.ct)), ss_ec: hex(t.ss_ec), ss_pq: hex(t.ss_pq), ss: hex(t.ss),
    view_tag: hex(Uint8Array.of(t.view_tag)), stealth_pk: hex(t.stealth_pk), ec_addr: hex(t.ec_addr),
    ...(bm ? { salt: hex(t.salt), initcode_keccak256: hex(t.initcode_keccak), account: hex(t.account) } : {}),
  };
  cases.push({ id: s.id, kind: "positive", input, expected });
  built[s.id] = { input, r, meta, t, bm };
}

// Negatives. Each presents a mutated announcement to the recipient of a positive case.
const ann = (b, over = {}) => ({ schemeId: 3, suite: "ML-KEM-1024", meta: hex(b.meta), ct: hex(b.t.ct), epk: hex(b.t.epk),
  view_tag: b.t.view_tag, stealth_address: hex(b.bm ? b.t.account : b.t.ec_addr), ...over });
const neg = (id, baseId, expect_error, why, over) => cases.push({ id, kind: "negative", base: baseId, base_input: built[baseId].input,
  expect_error, why, announcement: ann(built[baseId], typeof over === "function" ? over(built[baseId]) : over) });

const p = built["pos-plain-idx0"], q = built["pos-bootstrap-pq-idx1"];
neg("neg-wrong-scheme-id", "pos-plain-idx0", "wrong_scheme", "announcement carries schemeId 1 instead of 3", { schemeId: 1 });
{
  const k768 = ml_kem768.keygen(new Uint8Array(64).fill(7));
  const enc = ml_kem768.encapsulate(k768.publicKey, new Uint8Array(32).fill(9));
  neg("neg-wrong-suite-ml-kem-768", "pos-plain-idx0", "suite_mismatch",
    "announcement uses ML-KEM-768 (1184 B ek, 1088 B ct) where ML-KEM-1024 is required",
    (b) => ({ suite: "ML-KEM-768", meta: hex(cat(b.r.spending_pk, b.r.viewing_pk, k768.publicKey)), ct: hex(enc.cipherText) }));
}
neg("neg-truncated-meta-ek-1633", "pos-plain-idx0", "truncated_key", "meta-address is one byte short (1633 B instead of 1634 B)", (b) => ({ meta: hex(b.meta.slice(0, -1)) }));
neg("neg-truncated-bootstrap-meta-1686", "pos-bootstrap-pq-idx1", "truncated_key", "bootstrap meta-address is one byte short (1686 B instead of 1687 B)", (b) => ({ meta: hex(b.meta.slice(0, -1)) }));
neg("neg-noncanonical-ek", "pos-plain-idx0", "invalid_ek", "ek coefficient 0xfff is not below q, so the FIPS 203 input check fails",
  (b) => { const m = b.meta.slice(); m[66] = 0xff; m[67] = 0xff; return { meta: hex(m) }; });
neg("neg-truncated-ciphertext-1567", "pos-plain-idx0", "bad_ciphertext_length", "ML-KEM-1024 ciphertext is one byte short (1567 B instead of 1568 B)", (b) => ({ ct: hex(b.t.ct.slice(0, -1)) }));
neg("neg-view-tag-mismatch", "pos-plain-idx0", "view_tag_mismatch", "announced view tag differs from the one the recipient computes", (b) => ({ view_tag: b.t.view_tag ^ 0x01 }));
neg("neg-view-tag-mismatch-bootstrap", "pos-bootstrap-pq-idx1", "view_tag_mismatch", "same, on a bootstrap output", (b) => ({ view_tag: b.t.view_tag ^ 0x80 }));
neg("neg-address-mismatch", "pos-plain-idx0", "address_mismatch", "view tag matches but the announced stealth address has one flipped byte",
  (b) => { const a = b.t.ec_addr.slice(); a[19] ^= 1; return { stealth_address: hex(a) }; });
neg("neg-bootstrap-bad-mode", "pos-bootstrap-pq-idx1", "bad_mode", "mode octet 0x03 is neither MODE_PQ nor MODE_AND",
  (b) => { const m = b.meta.slice(); m[m.length - 1] = 3; return { meta: hex(m) }; });

const out = {
  name: "pq-stealth-derivation-ml-kem-1024",
  version: 1,
  author: "Sirius (@siriusthemaster)",
  description: "Deterministic ML-KEM-1024 key derivation and payment discovery vectors for the PQ Stealth Account Bootstrap and the PQ Stealth Key Derivation drafts. Test material only.",
  sources: {
    bootstrap_draft: "ethereum/ERCs pull 2406 (ERC-8578 text), local worktree branch origin/pr/pq-stealth-account-bootstrap",
    derivation_draft: "PQ Stealth Key Derivation draft, local worktree branch origin/pq-stealth-key-derivation (ML-KEM-1024 component row)",
    hybrid_scheme: "ERC-8441 Sections 1, 1.1, 2.3 to 2.5, with ML-KEM-1024 (ek 1568 B, ct 1568 B)",
  },
  oracle: "noble-curves 2.5.2, noble-hashes 2.5.1, noble-post-quantum 0.8.1 (vendored), WebCrypto PBKDF2",
  params: P,
  cases,
};
writeFileSync(new URL("./fixtures.json", import.meta.url), JSON.stringify(out, null, 2) + "\n");
console.log(`wrote fixtures.json: ${cases.filter((c) => c.kind === "positive").length} positive, ${cases.filter((c) => c.kind === "negative").length} negative`);
