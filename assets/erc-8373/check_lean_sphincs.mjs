// SPDX-License-Identifier: CC0-1.0
// lean_sphincs.v1: reproduce the profile's test vectors.
//
// Everything is RECOMPUTED here from the statements: content-addresses (JCS + SHA-256), the terminal
// message, the tagged leanSPHINCS message of §4.2, and the key and algorithm each role names (§4.3).
// Cases carry only a statement reference, a role, a signature and the expected result.
//
// ML-DSA-65 and SLH-DSA-SHA2-128s are verified here with @noble/post-quantum 0.7.1 (pure, empty context).
// leanSPHINCS-v1 has no verifier in this file. Its results come from runs of real verifiers:
//   --oracle FILE        results keyed by the exact inputs (pk, msg, sha256 and length of the signature), each naming
//                        the verifier revisions that returned it, e.g. lean_sphincs.v1.verify-results.json
//   --require-verifier ID  every leanSPHINCS check must have a result from verifier ID (repeatable)
//   --emit-requests F    write every leanSPHINCS check as a `verify-expect` request for such a verifier
// A leanSPHINCS check with no result (or none from a required verifier) is NOT RUN and fails the run: it is never
// counted as passed. A result that names no known verifier revision, or results that disagree, are BAD.
//
//   node check_lean_sphincs.mjs lean_sphincs.v1.vectors.json --oracle lean_sphincs.v1.verify-results.json
// Exit 0 only when every case and control reproduces and nothing was left unrun.
import fs from 'node:fs';
import { createHash } from 'node:crypto';
import { ml_dsa65 } from '@noble/post-quantum/ml-dsa.js';
import { slh_dsa_sha2_128s } from '@noble/post-quantum/slh-dsa.js';

const args = process.argv.slice(2);
const opt = (n) => { const i = args.indexOf(n); return i >= 0 ? args[i + 1] : null; };
const V = JSON.parse(fs.readFileSync(args[0], 'utf8'));
const ORA = opt('--oracle') ? JSON.parse(fs.readFileSync(opt('--oracle'), 'utf8')) : { entries: [], verifiers: {} };
const ORACLE = ORA.entries, VERIFIERS = ORA.verifiers ?? {};
const REQUIRED = args.flatMap((a, i) => (a === '--require-verifier' ? [args[i + 1]] : []));
for (const r of REQUIRED) if (!VERIFIERS[r]) { console.error(`--require-verifier ${r}: not in the oracle's verifiers`); process.exit(2); }
const USED = new Set();
const EMIT = opt('--emit-requests');

const H = (...parts) => createHash('sha256').update(Buffer.concat(parts)).digest();
const hx = (b) => Buffer.from(b).toString('hex');
const ub = (h) => Buffer.from(h, 'hex');
const utf8 = (s) => Buffer.from(s, 'utf8');

// RFC 8785 for flat objects of strings and safe integers (the only shapes these statements use).
function jcs(o) {
  if (typeof o === 'string') return JSON.stringify(o);
  if (Number.isSafeInteger(o)) return String(o);
  if (o && typeof o === 'object' && !Array.isArray(o)) return '{' + Object.keys(o).sort().map((k) => JSON.stringify(k) + ':' + jcs(o[k])).join(',') + '}';
  throw new Error('shape outside these vectors');
}
const CA = (s) => H(utf8(jcs(s)));
const LS_TAG = 'erc8373.lean_sphincs.v1';
const lsMsg = (m) => H(utf8(LS_TAG), Buffer.from([0]), m);
const termMsg = (c) => H(utf8('erc8373.agent_terminal.v1'), Buffer.from([0]), c);
const lsKey = (k) => k;

// Known answers from the profile (§4.2) and the core terminal-message vectors.
const KAT = [
  [hx(lsMsg(ub('2b03448b4334dbf8a9796400111e75cdc7cfe82bd8224c2670ba2851b4792385'))), 'd6bd51ef964c413f5f68106a4865f231a862e1216ba3710a47fef2ea5881db4e'],
  [hx(termMsg(CA({ schema: 'erc8373.agent_terminal.v1', registry: '0x8004a169fb4a3325136eb29fa0ceb6d2e539a432', agent_id: '8', subtype: 'terminal_owner', authority_binding: 'a1'.repeat(32) }))), '2b03448b4334dbf8a9796400111e75cdc7cfe82bd8224c2670ba2851b4792385'],
];
for (const [got, want] of KAT) if (got !== want) { console.log('BAD known answer', got, want); process.exit(1); }

// Registry rows this file covers, and their member form for pq_pubkey (lowercase hex of the raw key).
const ROWS = { 'leanSPHINCS-v1': 64, 'ML-DSA-65': 3904, 'SLH-DSA-SHA2-128s': 64 };
const memberFormatOk = (s) => s.algorithm in ROWS && new RegExp(`^[0-9a-f]{${ROWS[s.algorithm]}}$`).test(s.pq_pubkey);

// Authenticated statements, by recomputed content-address.
const BY_CA = new Map(Object.values(V.statements).map((s) => [hx(CA(s)), s]));
const isBinding = (s) => typeof s.pq_pubkey === 'string';

// The binding a role names (§4.3). Returns { binding, m } or { fail }.
function resolve(role, subj) {
  switch (role) {
    case 'genesis_possession':
    case 'rotation_possession':
      return { binding: subj, m: CA(subj) };
    case 'rotation_continuity': {
      const p = BY_CA.get(subj.predecessor_content_address);
      return p ? { binding: p, m: CA(subj) } : { fail: 'unverifiable: predecessor not available' };
    }
    case 'revocation_authorization': {
      const r = BY_CA.get(subj.revokes_content_address);
      return r ? { binding: r, m: CA(subj) } : { fail: 'unverifiable: revoked binding not available' };
    }
    case 'companion': {
      // the subject's binding in force at issued_at: the latest one bound at or before it
      const inForce = [...BY_CA.values()].filter((s) => isBinding(s) && s.secp256k1_pubkey === subj.subject && s.bound_at <= subj.issued_at).sort((a, b) => a.bound_at - b.bound_at).pop();
      return inForce ? { binding: inForce, m: CA(subj) } : { fail: 'unverifiable: no binding in force' };
    }
    case 'terminal_owner': {
      const t = BY_CA.get(subj.authority_binding);
      return t ? { binding: t, m: termMsg(CA(subj)) } : { fail: 'unverifiable: authority binding not available' };
    }
    default: return { fail: 'refuted: unknown role ' + role };
  }
}

const REQ = [];
function lsVerify(pk, msg, sig, label, expect) {
  if (pk.length !== 32) return 'refuted: public key length ' + pk.length;
  if (sig.length !== 7740) return 'refuted: signature length ' + sig.length;
  const want = expect === 'valid' ? 'true' : expect === 'invalid' ? 'false' : null;
  if (want) REQ.push(`verify-expect ${label} ${hx(pk)} ${hx(msg)} ${hx(sig)} ${want}`);
  const s = hx(createHash('sha256').update(sig).digest());
  const es = ORACLE.filter((o) => o.pk === hx(pk) && o.msg === hx(msg) && o.sig_sha256 === s && o.sig_len === sig.length);
  if (!es.length) return `NOT RUN: no leanSPHINCS result for pk ${hx(pk).slice(0, 8)} msg ${hx(msg).slice(0, 8)} sig ${s.slice(0, 8)}`;
  if (es.some((e) => !Array.isArray(e.verifiers) || !e.verifiers.length || e.verifiers.some((v) => !VERIFIERS[v])))
    return 'BAD-ORACLE: a result names no known verifier revision';
  if (new Set(es.map((e) => e.result)).size > 1) return 'BAD-ORACLE: verifiers disagree: ' + es.map((e) => e.verifiers + '=' + e.result).join(' ');
  const by = new Set(es.flatMap((e) => e.verifiers));
  const missing = REQUIRED.filter((r) => !by.has(r));
  if (missing.length) return `NOT RUN: no result from ${missing.join(', ')} for pk ${hx(pk).slice(0, 8)} msg ${hx(msg).slice(0, 8)}`;
  by.forEach((v) => USED.add(v));
  const r = es[0].result;
  return r === 'true' ? 'valid' : r === 'false' ? 'invalid' : 'refuted: ' + r;
}
const NOBLE = { 'ML-DSA-65': ml_dsa65, 'SLH-DSA-SHA2-128s': slh_dsa_sha2_128s };
function verifyUnder(alg, pk, m, sig, label, expect) {
  if (alg === 'leanSPHINCS-v1') return lsVerify(lsKey(pk), lsMsg(m), sig, label, expect);
  const a = NOBLE[alg];
  if (!a) return 'refuted: algorithm not admitted ' + alg;
  try { return a.verify(sig, m, pk) ? 'valid' : 'invalid'; } catch { return 'invalid'; }
}

function evaluate(c) {
  const subj = c.statement ?? V.statements[c.subject];
  if (!subj) return 'refuted: unknown subject';
  if (isBinding(subj) && !memberFormatOk(subj)) return 'refuted: member format';
  const r = resolve(c.role, subj);
  if (r.fail) return r.fail;
  if (!memberFormatOk(r.binding)) return 'refuted: member format';
  return verifyUnder(r.binding.algorithm, ub(r.binding.pq_pubkey), r.m, ub(c.signature_hex), c.id, c.expect);
}

let bad = 0, notRun = 0;
const report = (id, got, want) => {
  const ok = got === want;
  if (got.startsWith('NOT RUN')) notRun++;
  else if (!ok) bad++;
  console.log(`${got.startsWith('NOT RUN') ? 'NOT RUN' : ok ? 'ok ' : 'BAD'}  ${id}  ${got}${ok ? '' : '  (expected ' + want + ')'}`);
};
for (const c of V.cases) report(c.id, evaluate(c), c.expect);
// Controls: each refuted signature is genuine over what it really signed, under the algorithm that made it.
const rawVerify = (k) => (k.algorithm ?? 'leanSPHINCS-v1') === 'leanSPHINCS-v1'
  ? lsVerify(ub(k.public_key_hex), ub(k.message_hex), ub(k.signature_hex), 'ctl-' + k.id, k.expect)
  : (() => { try { return NOBLE[k.algorithm].verify(ub(k.signature_hex), ub(k.message_hex), ub(k.public_key_hex)) ? 'valid' : 'invalid'; } catch { return 'invalid'; } })();
for (const k of V.controls) report('control ' + k.id, rawVerify(k), k.expect);

if (EMIT) fs.writeFileSync(EMIT, `count ${REQ.length}\n` + REQ.join('\n') + '\n');
for (const v of [...USED].sort()) console.log(`leanSPHINCS results from ${v}: ${VERIFIERS[v].implementation} at ${VERIFIERS[v].commit}`);
console.log(`${V.cases.length} cases, ${V.controls.length} controls: ${bad} bad, ${notRun} not run`);
process.exit(bad || notRun ? 1 : 0);
