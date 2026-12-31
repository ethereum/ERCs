// SPDX-License-Identifier: CC0-1.0
// pq_key_binding.v1/signatures: reproduce the signature fixtures, their negative controls, and the
// negative cases that pin each rule of the Signature verification subsection.
// Companion route (#2332): one real companion over a Nostr event id, key from the binding in force at the anchor.
//
// Contract: FIPS 204 / FIPS 205 pure mode, empty context, message = the 32 raw bytes named by each
// case. The message is RECOMPUTED here, from the statement (direct route) or the carrier
// (carrier-bound route); `message_hex` in the vectors is a declaration, compared against, never used.
// The public key is RESOLVED here from the authenticated bindings by the case's `by` label;
// `public_key_hex` is the envelope's key, compared against, never used.
//
// Requires @noble/post-quantum (tested with 0.7.1):
//   npm install --no-save @noble/post-quantum@0.7.1
//   node check_signatures.mjs pq-key-binding-v1.signature-vectors.json
// Exit 0 when every case, control and negative case reproduces, 1 otherwise.
import fs from 'node:fs';
import { createHash } from 'node:crypto';
import { slh_dsa_sha2_192s } from '@noble/post-quantum/slh-dsa.js';
import { ml_dsa65 } from '@noble/post-quantum/ml-dsa.js';
import { sha256, sha512 } from '@noble/hashes/sha2.js';
import { schnorr } from '@noble/curves/secp256k1.js';

const ALG = { 'SLH-DSA-SHA2-192s': slh_dsa_sha2_192s, 'ML-DSA-65': ml_dsa65 };
const PREHASH = { sha256, sha512 };
const hex = (h) => Uint8Array.from(Buffer.from(h, 'hex'));
const sha = (s) => createHash('sha256').update(s).digest('hex');
const flip = (b) => { const c = Uint8Array.from(b); c[0] ^= 1; return c; };
// JCS (RFC 8785) for the statements these fixtures cover: sorted keys at every depth, compact, literal UTF-8.
// Recursive since the companion's binding nests `subject`; for the flat statements the output is unchanged.
const jcs = (o) => Array.isArray(o) ? '[' + o.map(jcs).join(',') + ']'
  : (o !== null && typeof o === 'object') ? '{' + Object.keys(o).sort().map((k) => JSON.stringify(k) + ':' + jcs(o[k])).join(',') + '}'
  : JSON.stringify(o);
// NIP-01: the id is recomputed from the full preimage; a supplied `id` member is never read.
const eventId = (c) => sha(JSON.stringify([0, c.pubkey, c.created_at, c.kind_number, c.tags, c.content]));

// The one verification the profile allows: pure mode, empty context. Variants exist only for controls.
function verify(alg, sig, msg, pub, opts = {}) {
  try {
    const signer = opts.prehash ? alg.prehash(PREHASH[opts.prehash]) : alg;
    return signer.verify(sig, msg, pub, opts.context ? { context: new TextEncoder().encode(opts.context) } : undefined)
      ? 'valid' : 'invalid';
  } catch (err) {
    return opts.prehash ? 'refused' : 'error: ' + err.message;
  }
}

// The profile's verification, and the only path a case's signature takes: pure, empty context, raw bytes.
// Fixture cases and synthetic negatives both go through it, so a checker that searches across variants
// here fails the synthetic negatives.
const profileVerify = (alg, sig, msg, pub) => verify(alg, sig, msg, pub);

const fx = JSON.parse(fs.readFileSync(process.argv[2] || 'pq-key-binding-v1.signature-vectors.json', 'utf8'));

// Authenticated bindings the roles resolve against, by recomputed content-address.
const BINDINGS = new Map();
for (const s of [...(fx.bindings || []).map((b) => b.statement), ...fx.cases.map((c) => c.statement)].filter(Boolean)) BINDINGS.set(sha(jcs(s)), s);

// Role → key, from the authenticated binding the role names (Signature verification, Roles and keys).
function roleKey(c) {
  switch (c.by ?? null) {
    case null: return c.statement.pq_pubkey ? { key: c.statement.pq_pubkey } : { fail: 'refuted: no pq_pubkey for genesis role' };
    case 'self': return { key: c.statement.pq_pubkey };
    case 'predecessor_pq_key': {
      const p = BINDINGS.get(c.statement.predecessor_content_address);
      return p ? { key: p.pq_pubkey } : { fail: 'unverifiable: predecessor binding not available' };
    }
    case 'revoked_binding_pq_key': {
      const t = BINDINGS.get(c.statement.revokes_content_address);
      return t ? { key: t.pq_pubkey } : { fail: 'unverifiable: revoked binding not available' };
    }
    case 'in_force_binding': {   // companion: the pq_pubkey of the binding in force at the artifact's anchor time (resolved by the cutoff rule)
      const b = BINDINGS.get(c.in_force_content_address);
      return b ? { key: b.pq_pubkey } : { fail: 'unverifiable: in-force binding not available' };
    }
    default: return { fail: `refuted: unknown role ${c.by}` };
  }
}

// Evaluate one case. Returns { result, checks:[{ok,label,detail}] }. result is 'valid', 'invalid',
// or 'refuted: …' / 'unverifiable: …' when the case is refused before the signature is checked.
function evaluate(c) {
  const checks = [];
  const alg = ALG[c.algorithm];
  if (!alg) return { result: `refuted: unknown algorithm ${c.algorithm}`, checks };
  const statementCA = c.statement ? sha(jcs(c.statement)) : null;
  let msgHex;
  if (c.route === 'direct') {
    msgHex = statementCA;
  } else if (c.route === 'carrier-bound') {
    if (sha(c.carrier.content) !== statementCA) return { result: 'refuted: carrier content is not JCS(statement)', checks };
    if (c.carrier.pubkey !== c.statement.secp256k1_pubkey) return { result: "refuted: carrier key is not the statement's classical identity", checks };
    msgHex = eventId(c.carrier);
    let schnorrOk = false;
    try { schnorrOk = schnorr.verify(hex(c.carrier.sig), hex(msgHex), hex(c.carrier.pubkey)); } catch { schnorrOk = false; }
    if (!schnorrOk) return { result: 'refuted: carrier BIP-340 signature', checks };
  } else if (c.route === 'companion') {
    // Companion route: the 32 raw bytes of the artifact's content-address, recomputed from the artifact, never the envelope.
    // For a Nostr event that is the NIP-01 id from the full preimage; the 64-hex text is never the message.
    if (!c.artifact) return { result: 'unverifiable: artifact not available', checks };
    msgHex = eventId(c.artifact);
  } else return { result: `refuted: unknown route ${c.route}`, checks };

  checks.push({ declared: true, ok: msgHex === c.message_hex, label: 'declared message equals the recomputed one',
    detail: msgHex === c.message_hex ? '' : `${c.message_hex} declared, ${msgHex} recomputed (declaration ignored)` });
  const rk = roleKey(c);
  if (rk.fail) return { result: rk.fail, checks };
  if (rk.key !== c.public_key_hex) return { result: "refuted: envelope key is not the role's key", checks };
  return { result: profileVerify(alg, hex(c.signature_hex), hex(msgHex), hex(rk.key)), checks, msg: hex(msgHex), pub: hex(rk.key), statementCA, alg };
}

let bad = 0, total = 0;
const report = (ok, label, detail) => { total++; if (!ok) bad++; console.log(`${ok ? 'OK ' : 'BAD'} ${label}${detail ? '  ' + detail : ''}`); };

for (const c of fx.cases) {
  const e = evaluate(c);
  for (const k of e.checks) report(k.ok, `${c.id} ${k.label}`, k.detail);
  report(e.result === c.expect, `${c.id} pure, empty context, key by role ${c.by ?? '(none: genesis)'}`, e.result);
  if (!e.msg) continue;
  const { alg, msg, pub, statementCA } = e, sig = hex(c.signature_hex);
  for (const n of c.negative_controls) {
    let r;
    switch (n.id) {
      case 'wrong_context': r = verify(alg, sig, msg, pub, { context: n.context_utf8 }); break;
      case 'prehash_sha256': case 'prehash_sha512': r = verify(alg, sig, msg, pub, { prehash: n.prehash }); break;
      case 'message_as_hex_string': r = verify(alg, sig, new TextEncoder().encode(Buffer.from(msg).toString('hex')), pub); break;
      case 'wrong_message': r = verify(alg, sig, flip(msg), pub); break;
      case 'wrong_key': r = verify(alg, sig, msg, hex(n.public_key_hex)); break;
      case 'mutated_signature': r = verify(alg, flip(sig), msg, pub); break;
      case 'direct_route_over_statement_digest': r = verify(alg, sig, hex(statementCA), pub); break;
      case 'carrier_wrong_classical_key': {
        const other = Buffer.from(schnorr.getPublicKey(new Uint8Array(32).fill(9))).toString('hex');
        let v = false; try { v = schnorr.verify(hex(c.carrier.sig), msg, hex(other)); } catch { v = false; }
        r = v ? 'valid' : 'invalid';
        break;
      }
      case 'tampered_carrier': {
        const t = { ...c.carrier, content: c.carrier.content + ' ' };
        r = (sha(t.content) !== statementCA && eventId(t) !== Buffer.from(msg).toString('hex')) ? 'link_broken' : 'link_intact';
        break;
      }
      default: r = `unknown control ${n.id}`;
    }
    const ok = n.expect === 'invalid_or_refused' ? (r === 'invalid' || r === 'refused') : r === n.expect;
    report(ok, `${c.id} control ${n.id}`, r);
  }
}

// Negative cases: each pins one rule. A synthetic case carries a signature validly made under a
// variant the profile forbids, with a test key, plus a pure control signature that must verify;
// every other case is a fixture case with one field overridden.
const byId = Object.fromEntries(fx.cases.map((c) => [c.id, c]));
for (const n of fx.negative_cases || []) {
  if (n.kind === 'synthetic_signature') {
    const alg = ALG[n.algorithm], msg = hex(n.message_hex), pub = hex(n.public_key_hex);
    report(profileVerify(alg, hex(n.control_signature_hex), msg, pub) === 'valid', `${n.id} control: pure signature by the same key verifies`);
    const r = profileVerify(alg, hex(n.signature_hex), msg, pub);
    report(r === n.expect, `${n.id} ${n.variant} signature refused by pure verification`, r);
    continue;
  }
  const base = byId[n.base];
  if (!base) { report(false, n.id, `unknown base ${n.base}`); continue; }
  const c = { ...structuredClone(base), ...structuredClone(n.override || {}) };
  if (n.override?.carrier) c.carrier = { ...structuredClone(base.carrier), ...structuredClone(n.override.carrier) };
  const e = evaluate(c);
  const ignored = e.checks.some((k) => k.declared && !k.ok);
  const result = e.result === 'valid' && ignored ? 'valid (declaration ignored)' : e.result;
  report(result === n.expect, `${n.id}`, result);
}
console.log(`${total - bad}/${total} checks reproduced`);
process.exit(bad ? 1 : 0);
