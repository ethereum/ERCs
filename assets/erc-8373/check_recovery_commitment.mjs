// SPDX-License-Identifier: CC0-1.0
// Independent checker for recovery-commitment-vectors.json (ERC-8373 D5, draft).
// Written from the encoding text, not from recovery_commitment.py: its own JCS, and inclusion is
// checked by recursive root reconstruction (split at the largest power of two below the size),
// not by the RFC 9162 section 2.1.3.2 bit loop the Python reference uses. node:crypto only.
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';

const SCHEMA = 'erc8373.recovery_leaf.v1';
const MEMBERS = ['agent_id', 'algorithm', 'pq_pubkey', 'predecessor_content_address', 'registry', 'schema', 'seed_epoch'];
const sha = (...parts) => { const h = createHash('sha256'); for (const p of parts) h.update(p); return h.digest(); };
const leafHash = (b) => sha(Buffer.from([0]), b);
const node = (l, r) => sha(Buffer.from([1]), l, r);
const hex = (b) => Buffer.from(b).toString('hex');

// RFC 8785 for the leaf profile: flat object, ASCII strings, safe integers.
function jcs(o) {
  const keys = Object.keys(o).sort();
  return Buffer.from('{' + keys.map(k => JSON.stringify(k) + ':' + (typeof o[k] === 'number' ? String(o[k]) : JSON.stringify(o[k]))).join(',') + '}', 'utf8');
}
const split = (n) => { let k = 1; while (k * 2 < n) k *= 2; return k; };
function mth(hs) { if (hs.length === 1) return hs[0]; const k = split(hs.length); return node(mth(hs.slice(0, k)), mth(hs.slice(k))); }

// Recompute the root of a size-n tree from leaf m's hash and its path (path is ordered leaf to root).
function rootFrom(m, n, lh, path) {
  if (n === 1) return path.length === 0 ? lh : null;
  if (path.length === 0) return null;
  const k = split(n), sib = path[path.length - 1], rest = path.slice(0, -1);
  if (m < k) { const l = rootFrom(m, k, lh, rest); return l && node(l, sib); }
  const r = rootFrom(m - k, n - k, lh, rest); return r && node(sib, r);
}

// Public-key lengths in bytes from Member formats (FIPS 204, FIPS 205).
const KEY_BYTES = { 'ML-DSA-44': 1312, 'ML-DSA-65': 1952, 'ML-DSA-87': 2592 };
for (const h of ['SHA2', 'SHAKE']) for (const [n, size] of [['128', 32], ['192', 48], ['256', 64]]) for (const v of ['s', 'f']) KEY_BYTES[`SLH-DSA-${h}-${n}${v}`] = size;
const isHex64 = (s) => typeof s === 'string' && /^[0-9a-f]{64}$/.test(s);
function leafOk(l) {
  const ks = Object.keys(l).sort();
  return ks.length === MEMBERS.length && ks.every((k, i) => k === MEMBERS[i]) && l.schema === SCHEMA
    && /^0x[0-9a-f]{40}$/.test(l.registry) && typeof l.agent_id === 'string' && /^(0|[1-9][0-9]*)$/.test(l.agent_id)
    && Number.isSafeInteger(l.seed_epoch) && l.seed_epoch > 0 && isHex64(l.predecessor_content_address)
    && typeof l.algorithm === 'string' && Object.hasOwn(KEY_BYTES, l.algorithm)
    && typeof l.pq_pubkey === 'string' && /^[0-9a-f]+$/.test(l.pq_pubkey) && l.pq_pubkey.length === 2 * KEY_BYTES[l.algorithm];
}

function check(c) {
  const rec = c.record, p = c.proof;
  if (!p || p.leaf === undefined || p.path === undefined) return ['unverifiable', 'proof_unavailable'];
  if (!isHex64(rec.recovery_root)) return ['refuted', 'root_format'];
  const raw = Buffer.from(p.leaf, 'hex'); let leaf;
  try { leaf = JSON.parse(raw.toString('utf8')); } catch { return ['refuted', 'leaf_not_json']; }
  if (typeof leaf !== 'object' || leaf === null || Array.isArray(leaf) || !jcs(leaf).equals(raw)) return ['refuted', 'leaf_not_canonical'];
  if (!leafOk(leaf)) return ['refuted', 'leaf_members'];
  if (leaf.seed_epoch !== rec.seed_epoch) return ['refuted', 'leaf_epoch'];
  if (rec.leaves) {
    const ids = rec.leaves.map(l => l.registry + '/' + l.agent_id);
    if (new Set(ids).size !== ids.length) return ['refuted', 'duplicate_identity'];
    const hs = rec.leaves.map(l => leafHash(jcs(l))).sort(Buffer.compare);
    if (hex(mth(hs)) !== rec.recovery_root || hs.length !== rec.leaf_count) return ['refuted', 'root_mismatch'];
  }
  const idx = p.leaf_index, n = rec.leaf_count;
  const root = Number.isInteger(idx) && idx >= 0 && idx < n ? rootFrom(idx, n, leafHash(raw), p.path.map(h => Buffer.from(h, 'hex'))) : null;
  if (!root || hex(root) !== rec.recovery_root) return ['refuted', 'path_mismatch'];
  const b = c.successor, id = c.identity;
  if (leaf.registry !== id.registry || leaf.agent_id !== id.agent_id || leaf.predecessor_content_address !== b.predecessor_content_address
      || leaf.algorithm !== b.algorithm || leaf.pq_pubkey !== b.pq_pubkey) return ['refuted', 'committed_fields'];
  return ['verified', null];
}

const doc = JSON.parse(readFileSync(process.argv[2] ?? 'recovery-commitment-vectors.json', 'utf8'));
// The published fleet: its root recomputes from the listed leaves in leaf-hash order.
const fh = doc.fleet.leaves.map(l => leafHash(jcs(l))).sort(Buffer.compare);
const fleetOk = hex(mth(fh)) === doc.fleet.recovery_root && fh.every((h, i) => hex(h) === doc.fleet.ordered_leaf_hashes[i]);
console.log(`${fleetOk ? 'OK ' : 'BAD'} fleet root ${doc.fleet.recovery_root}`);
let bad = fleetOk ? 0 : 1;
for (const c of doc.cases) {
  const [ev, why] = check(c), ok = ev === c.expected_evidence && why === c.expected_reason;
  if (!ok) bad++;
  console.log(`${ok ? 'OK ' : 'BAD'} ${c.case_id} ${ev}/${why}` + (ok ? '' : `  WANT ${c.expected_evidence}/${c.expected_reason}`));
}
console.log(`${doc.cases.length + 1 - bad}/${doc.cases.length + 1} checks reproduced`);
process.exit(bad ? 1 : 0);
