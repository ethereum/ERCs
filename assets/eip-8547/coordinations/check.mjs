// ERC-8547 coordination-entry profile, second implementation: node check.mjs (Node 24 or later, no dependencies)
import { readFileSync } from 'node:fs';
import { createPublicKey, verify } from 'node:crypto';
import { isDeepStrictEqual } from 'node:util';
import { pathToFileURL } from 'node:url';

// Keccak-256 (padding 0x01), on 64-bit lanes.
const M = (1n << 64n) - 1n;
const rotl = (x, n) => (n ? ((x << n) | (x >> (64n - n))) & M : x);
export function keccak256(input) {
  const s = Array.from({ length: 5 }, () => new Array(5).fill(0n));
  const msg = new Uint8Array(Math.ceil((input.length + 1) / 136) * 136);
  msg.set(input);
  msg[input.length] = 1;
  msg[msg.length - 1] |= 0x80;
  const view = new DataView(msg.buffer);
  for (let at = 0; at < msg.length; at += 136) {
    for (let i = 0; i < 17; i++) s[i % 5][(i / 5) | 0] ^= view.getBigUint64(at + 8 * i, true);
    let r = 1;
    for (let round = 0; round < 24; round++) {
      const c = s.map((col) => col.reduce((a, b) => a ^ b));
      for (let x = 0; x < 5; x++) for (let y = 0; y < 5; y++) s[x][y] ^= c[(x + 4) % 5] ^ rotl(c[(x + 1) % 5], 1n);
      let [x, y, lane] = [1, 0, s[1][0]];
      for (let t = 0; t < 24; t++) {
        [x, y] = [y, (2 * x + 3 * y) % 5];
        [lane, s[x][y]] = [s[x][y], rotl(lane, BigInt((((t + 1) * (t + 2)) / 2) % 64))];
      }
      for (let j = 0; j < 5; j++) {
        const row = s.map((col) => col[j]);
        for (let i = 0; i < 5; i++) s[i][j] = row[i] ^ (~row[(i + 1) % 5] & M & row[(i + 2) % 5]);
      }
      for (let j = 0; j < 7; j++) {
        if (r & 1) s[0][0] ^= 1n << BigInt(2 ** j - 1);
        r = (r << 1) ^ (r & 0x80 ? 0x171 : 0);
      }
    }
  }
  const out = Buffer.alloc(32);
  for (let i = 0; i < 4; i++) out.writeBigUInt64LE(s[i][0], 8 * i);
  return out;
}

const utf8 = (t) => Buffer.from(t, 'utf8');
const hex = (b) => '0x' + b.toString('hex');
const hashOf = (...parts) => hex(keccak256(Buffer.concat(parts)));
function bytes(text, size) {
  if (typeof text !== 'string' || !/^0x(?:[0-9a-f]{2})*$/.test(text)) throw new RangeError('hex');
  const b = Buffer.from(text.slice(2), 'hex');
  if (size !== undefined && b.length !== size) throw new RangeError('size');
  return b;
}
function uint(n) {
  const v = BigInt(n);
  if (v < 0n || v >> 256n) throw new RangeError('uint256');
  return Buffer.from(v.toString(16).padStart(64, '0'), 'hex');
}
function decimal(text) {
  if (typeof text !== 'string' || !/^(?:0|[1-9][0-9]*)$/.test(text)) throw new RangeError('decimal');
  return uint(text);
}
const addr = (a) => Buffer.concat([Buffer.alloc(12), bytes(a, 20)]);
const dynamic = (b) => Buffer.concat([uint(b.length), b, Buffer.alloc((32 - (b.length % 32)) % 32)]);

const EXECUTED = hashOf(utf8('CoordinationExecuted(bytes32,address,bool,uint256,bytes)'));
const ACCEPTED = hashOf(utf8('CoordinationAccepted(bytes32,address,bytes32,uint256,uint256)'));
const PROPOSED = hashOf(utf8('CoordinationProposed(bytes32,address,bytes32,uint256,uint256)'));
const TRANSFER = hashOf(utf8('Transfer(address,address,uint256)'));
const INTENT_TYPE = keccak256(utf8('AgentIntent(bytes32 payloadHash,uint64 expiry,uint64 nonce,address agentId,bytes32 coordinationType,uint256 coordinationValue,address[] participants)'));
const PAYLOAD_TYPE = keccak256(utf8('CoordinationPayload(bytes32 version,bytes32 coordinationType,bytes coordinationData,bytes32 conditionsHash,uint256 timestamp,bytes metadata)'));

export const intentHash = (i) => hashOf(INTENT_TYPE, bytes(i.payloadHash, 32), decimal(i.expiry), decimal(i.nonce), addr(i.agentId),
  bytes(i.coordinationType, 32), decimal(i.coordinationValue), keccak256(Buffer.concat(i.participants.map(addr))));
// ERC-8001 fixes no encoding for payloadHash: each listed coordinator names the one it computes.
const members = (p, data, meta, ...rest) => [bytes(p.version, 32), bytes(p.coordinationType, 32), data, bytes(p.conditionsHash, 32), decimal(p.timestamp), meta, ...rest];
const short = (p) => members(p, keccak256(bytes(p.coordinationData)), keccak256(bytes(p.metadata)));
export const payloadHash = new Map([
  ['abi', (p) => {
    const data = dynamic(bytes(p.coordinationData));
    return hashOf(...members(p, uint(192), uint(192 + data.length), data, dynamic(bytes(p.metadata))));
  }],
  ['abi-hashed', (p) => hashOf(...short(p))],
  ['eip712', (p) => hashOf(PAYLOAD_TYPE, ...short(p))],
]);

const DAY = 86400000;
const H = '0x[0-9a-f]{64}', A = '0x[0-9a-f]{40}';
const ENTRY = new RegExp(`^(\\d{4}-\\d\\d-\\d\\dT\\d\\d:\\d\\d:\\d\\d)(?:\\.\\d+)?Z\\|erc8001\\|(eip155:\\d+)\\|(${H}|${A}|)\\|(${A})\\|(${H})\\|(${H}|)$`);
function parse(text, day) {
  const m = ENTRY.exec(text);
  // Exactly one of the two transaction fields holds the hash.
  if (!m || /[\r\n]/.test(text) || (m[3].length === 66) === (m[6] !== '')) return null;
  const at = Date.parse(m[1] + 'Z'), start = Date.parse(day + 'T00:00:00Z');
  if (Number.isNaN(at) || new Date(at).toISOString().slice(0, 19) !== m[1] || at < start || at >= start + DAY) return null;
  return { chain: m[2], tx: m[6] || m[3], coordinator: m[4], intent: m[5] };
}

class Reader {
  constructor(source, evidence) {
    this.coordinators = new Map(source.coordinators.map((c) => [c.address, c]));
    this.txs = evidence.transactions;
    this.pre = evidence.preimages;
  }
  // A preimage counts only when it hashes to what was committed.
  verified(value, hash, want) {
    try { return value && hash(value) === want ? value : null; } catch { return null; }
  }
  intent(ih) { return this.verified(this.pre[ih]?.intent, intentHash, ih); }
  payload(coordinator, ih) {
    const i = this.intent(ih), hash = payloadHash.get(this.coordinators.get(coordinator).payloadHash);
    return i && hash ? this.verified(this.pre[ih].payload, hash, i.payloadHash) : null;
  }
  executionLogs(tx) {
    return tx.logs.filter((l) => l.topics.length === 3 && l.topics[0] === EXECUTED && this.coordinators.has(l.address))
      .map((l) => ({ coordinator: l.address, intent: l.topics[1], ok: BigInt(l.data.slice(0, 66)) === 1n, logIndex: l.logIndex }));
  }
  // A payment.v1 payload as "token|payer|payee|amount".
  terms({ coordinator, intent }) {
    const p = this.payload(coordinator, intent);
    if (!p) return { reason: 'payload_not_available' };
    const f = this.coordinators.get(coordinator).formats.find((x) => x.coordinationType === p.coordinationType && x.version === p.version);
    if (f?.reader !== 'payment.v1') return { reason: 'format_not_listed' };
    const m = /^0x0{24}([0-9a-f]{40})0{24}([0-9a-f]{40})([0-9a-f]{64})$/.exec(p.coordinationData);
    if (!m || BigInt('0x' + m[3]) === 0n) return { reader: f.reader, reason: 'undecodable' };
    return { terms: `0x${m[1]}|${this.intent(intent).agentId}|0x${m[2]}|${BigInt('0x' + m[3])}` };
  }
  effect(entry, tx) {
    const mine = this.terms(entry);
    if (!mine.terms) return { ...mine, effect: 'unread' };
    const moved = tx.logs.filter((l) => l.topics.length === 3 && l.topics[0] === TRANSFER && l.data.length === 66
      && `${l.address}|0x${l.topics[1].slice(26)}|0x${l.topics[2].slice(26)}|${BigInt(l.data)}` === mine.terms).length;
    const all = this.executionLogs(tx).filter((e) => e.ok).map((e) => this.terms(e).terms);
    const clear = all.every(Boolean) && all.filter((t) => t === mine.terms).length === moved;
    return { reader: 'payment.v1', effect: moved === 0 ? 'not_observed' : clear ? 'observed' : 'ambiguous' };
  }
}

function judge(e, day, signed, source, r) {
  const unknown = (reason) => ({ outcome: 'unknown', reason }), refuted = (reason) => ({ outcome: 'refuted', reason });
  if (signed === null) return unknown('no_signed_wallet_set');
  if (e.chain !== source.chain) return unknown('chain_not_read');
  if (!r.coordinators.has(e.coordinator)) return unknown('coordinator_not_recognised');
  const tx = r.txs[e.tx];
  if (!tx) return unknown('transaction_not_found');
  if (tx.block > source.finalizedBlock) return unknown('not_final');
  if (tx.status !== 1) return refuted('reverted');
  if (new Date(tx.blockTimestamp * 1000).toISOString().slice(0, 10) !== day) return refuted('block_outside_day');
  const runs = r.executionLogs(tx).filter((x) => x.coordinator === e.coordinator && x.intent === e.intent);
  if (!runs.length) return refuted('not_executed');
  const done = runs.filter((x) => x.ok).sort((a, b) => a.logIndex - b.logIndex)[0];
  if (!done) return refuted('execution_failed');
  const intent = r.intent(e.intent);
  if (!intent) return unknown('intent_not_available');
  if (!intent.participants.some((p) => signed.includes(p))) return refuted('not_a_party');
  if (BigInt(tx.blockTimestamp) >= BigInt(intent.expiry)) return refuted('expired');
  const before = (t, l) => (t.block - tx.block || t.transactionIndex - tx.transactionIndex || l.logIndex - done.logIndex) < 0;
  const accepted = new Set(Object.values(r.txs).flatMap((t) => t.logs.filter((l) => l.address === e.coordinator && l.topics.length === 3
    && l.topics[1] === e.intent && before(t, l)).map((l) => ({ event: l.topics[0], who: '0x' + l.topics[2].slice(26) }))
    .filter(({ event, who }) => event === ACCEPTED || (event === PROPOSED && who === intent.agentId)).map((x) => x.who)));
  if (!intent.participants.every((p) => accepted.has(p))) return unknown('acceptance_not_found');
  const payload = r.payload(e.coordinator, e.intent);
  return { outcome: 'confirmed', role: signed.includes(intent.agentId) ? 'proposer' : 'participant', participants: intent.participants,
    ...(payload && { conditionsHash: payload.conditionsHash }), payload: r.effect(e, tx) };
}

export function evaluate(day, entries, signed, source, evidence) {
  const r = new Reader(source, evidence), seen = new Map(), out = [];
  entries.forEach((text, entry) => {
    if (text.split('|')[1] !== 'erc8001') return;
    const e = parse(text, day);
    if (!e) return out.push({ entry, outcome: 'malformed' });
    const key = JSON.stringify(e), first = seen.get(key);
    if (first === undefined) seen.set(key, entry);
    out.push({ entry, ...judge(e, day, signed, source, r), ...(first !== undefined && { sameAs: first }) });
  });
  return out;
}

const canonical = (v) => Array.isArray(v) ? `[${v.map(canonical).join(',')}]`
  : v && typeof v === 'object' ? `{${Object.keys(v).sort().map((k) => JSON.stringify(k) + ':' + canonical(v[k])).join(',')}}` : JSON.stringify(v);
export const report = (att, source, coordinations) => canonical({ v: 1, standard: 'pq-agent-log-coordination-report',
  messageHash: hashOf(utf8(att.message)), source, coordinations });

function expectedMessage(att) {
  let level = att.entries.map((e) => keccak256(Buffer.concat([Buffer.of(0), utf8(e)])));
  while (level.length > 1) level = level.flatMap((l, i) => i % 2 ? [] : i + 1 < level.length ? [keccak256(Buffer.concat([Buffer.of(1), l, level[i + 1]]))] : [l]);
  return `{"v":2,"standard":"pq-agent-log","agentRegistry":"${att.agentRegistry}","agentId":${att.agentId},"day":"${att.day}",`
    + `"wallets":"${hashOf(utf8(JSON.stringify(att.wallets)))}","entries":${att.entries.length},"root":"${hex(level[0])}"}`;
}
function signatureOk(att) {
  const pub = bytes(att.publicKey).toString('base64url');
  return verify(null, utf8(att.message), createPublicKey({ key: { kty: 'AKP', alg: 'ML-DSA-65', pub }, format: 'jwk' }), bytes(att.signature));
}

// The three offline checks of the core, for the message version 2 this profile's examples use.
export const integrity = (att) => expectedMessage(att) === att.message && signatureOk(att);

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const data = JSON.parse(readFileSync(new URL('./coordination-vectors.json', import.meta.url), 'utf8'));
  const att = data.attestation;
  let pass = 0, total = 0;
  const check = (ok, name) => { total++; pass += ok ? 1 : 0; console.log(ok ? 'PASS' : 'FAIL', name); };
  check(hashOf() === '0xc5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470', 'keccak-256 known answer');
  check(expectedMessage(att) === att.message, 'signed message is canonical');
  check(signatureOk(att), 'ML-DSA-65 signature verifies');
  check(data.cases.every((c) => !c.signed || isDeepStrictEqual(c.entries, att.entries)), 'case A uses the signed entry');
  for (const c of data.cases) {
    const got = evaluate(c.day, c.entries, c.signedWallets, c.source, c.evidence);
    check(isDeepStrictEqual(got, c.expected), `${c.id} ${c.title}`);
    if (c.id === data.report.case) {
      const text = report(att, c.source, got);
      check(text === data.report.bytes && hashOf(utf8(text)) === data.report.keccak256, 'report bytes and hash');
    }
  }
  console.log(`${pass}/${total} pass`);
  process.exitCode = pass === total ? 0 : 1;
}
