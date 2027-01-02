// Evaluates refusal entries (ERC-8547 optional profile). No dependencies, Node 24+: node check.mjs
import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
import { createPublicKey, verify } from 'node:crypto';

// Keccak-256 (not NIST SHA3), which node:crypto does not offer.
const RC = [0x1n, 0x8082n, 0x800000000000808an, 0x8000000080008000n, 0x808bn, 0x80000001n, 0x8000000080008081n, 0x8000000000008009n, 0x8an, 0x88n, 0x80008009n, 0x8000000an, 0x8000808bn, 0x800000000000008bn, 0x8000000000008089n, 0x8000000000008003n, 0x8000000000008002n, 0x8000000000000080n, 0x800an, 0x800000008000000an, 0x8000000080008081n, 0x8000000000008080n, 0x80000001n, 0x8000000080008008n];
const ROT = [0, 1, 62, 28, 27, 36, 44, 6, 55, 20, 3, 10, 43, 25, 39, 41, 45, 15, 21, 8, 18, 2, 61, 56, 14];
const M = (1n << 64n) - 1n;
const rol = (x, n) => (n ? ((x << BigInt(n)) | (x >> BigInt(64 - n))) & M : x);
export function keccak256(data) {
  const buf = Buffer.alloc((Math.floor(data.length / 136) + 1) * 136);
  Buffer.from(data).copy(buf);
  buf[data.length] ^= 0x01;
  buf[buf.length - 1] ^= 0x80;
  const a = Array(25).fill(0n);
  for (let off = 0; off < buf.length; off += 136) {
    for (let i = 0; i < 17; i++) a[i] ^= buf.readBigUInt64LE(off + i * 8);
    for (const rc of RC) {
      const c = [0, 1, 2, 3, 4].map((x) => a[x] ^ a[x + 5] ^ a[x + 10] ^ a[x + 15] ^ a[x + 20]);
      for (let i = 0; i < 25; i++) a[i] ^= c[(i + 4) % 5] ^ rol(c[(i + 1) % 5], 1);
      const b = Array(25);
      for (let x = 0; x < 5; x++) for (let y = 0; y < 5; y++) b[y + 5 * ((2 * x + 3 * y) % 5)] = rol(a[x + 5 * y], ROT[x + 5 * y]);
      for (let i = 0; i < 25; i++) a[i] = b[i] ^ (~b[((i % 5) + 1) % 5 + i - (i % 5)] & M & b[((i % 5) + 2) % 5 + i - (i % 5)]);
      a[0] ^= rc;
    }
  }
  const out = Buffer.alloc(32);
  for (let i = 0; i < 4; i++) out.writeBigUInt64LE(a[i], i * 8);
  return out;
}

const hex = (b) => `0x${b.toString('hex')}`;
export function entriesRoot(entries) {
  let level = entries.map((e) => keccak256(Buffer.concat([Buffer.from([0]), Buffer.from(e, 'utf8')])));
  if (!level.length) return hex(keccak256(Buffer.from([2])));
  while (level.length > 1) {
    const next = [];
    for (let i = 0; i < level.length; i += 2) next.push(i + 1 < level.length ? keccak256(Buffer.concat([Buffer.from([1]), level[i], level[i + 1]])) : level[i]);
    level = next;
  }
  return hex(level[0]);
}

// Core integrity for a version 2 day: canonical message, wallet set, entries root and ML-DSA-65 signature.
export function integrity(att) {
  const walletSet = hex(keccak256(Buffer.from(JSON.stringify(att.wallets), 'utf8')));
  const message = `{"v":2,"standard":"pq-agent-log","agentRegistry":"${att.agentRegistry}","agentId":${att.agentId},"day":"${att.day}","wallets":"${walletSet}","entries":${att.entries.length},"root":"${entriesRoot(att.entries)}"}`;
  const key = createPublicKey({ key: { kty: 'AKP', alg: 'ML-DSA-65', pub: Buffer.from(att.publicKey.slice(2), 'hex').toString('base64url') }, format: 'jwk' });
  return message === att.message && verify(null, Buffer.from(att.message, 'utf8'), key, Buffer.from(att.signature.slice(2), 'hex'));
}

const ENTRY = /^([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]+)?Z)\|refusal\|(eip155:[0-9]+)\|(0x[0-9a-f]{40}|native)\|(0x[0-9a-f]{40})\|([1-9][0-9]*)\|([^|\r\n]*)\|$/;

// A UTC time of the required form that exists: no minute 61, no hour 24.
const TIME = /^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]+)?Z$/;
const validTime = (t) => typeof t === 'string' && TIME.test(t) && !Number.isNaN(Date.parse(t))
  && new Date(Date.parse(t)).toISOString().slice(0, 19) === t.slice(0, 19);

export function evaluate(day, entries, signedWallets, source, transfers) {
  const dayStart = Date.parse(`${day}T00:00:00Z`);
  const dayEnd = dayStart + 86_400_000;
  // The window stands for block times: whole seconds, so no fraction.
  if (![source.from, source.to].every((t) => validTime(t) && t.length === 20)) throw new Error('rejected: from and to are not UTC times in whole seconds');
  if (!(Date.parse(source.from) < Date.parse(source.to))) throw new Error('rejected: from is not before to');
  const refusals = [];
  entries.forEach((text, index) => {
    if (text.split('|')[1] !== 'refusal') return;
    const m = ENTRY.exec(text);
    // Block times are whole seconds, so a fraction in the entry's time is ignored.
    const at = m && validTime(m[1]) ? Date.parse(`${m[1].slice(0, 19)}Z`) : NaN;
    if (!m || !(at >= dayStart && at < dayEnd)) { refusals.push({ entry: index, outcome: 'malformed' }); return; }
    const [, , chain, token, recipient, amount] = m;
    const wallets = new Set([...(signedWallets ?? []), ...source.wallets]);
    const cited = new Set(entries.map((e) => e.split('|')).filter((f) => f[1] !== 'refusal').map((f) => f.at(-1)).filter(Boolean));
    // Everything of that token the checked wallets sent after the refusal, inside the window.
    const later = transfers
      .filter((t) => t.chain === chain && t.token === token && wallets.has(t.from)
        && Date.parse(t.time) >= at && Date.parse(t.time) < Date.parse(source.to))
      .sort((a, b) => (a.tx < b.tx ? -1 : a.tx > b.tx ? 1 : 0));
    const exact = (t) => t.to === recipient && t.amount === amount;
    // A token that takes a fee emits the recipient's part and the fee apart, in one transaction.
    const sent = new Map();
    for (const t of later) sent.set(t.tx + t.from, (sent.get(t.tx + t.from) ?? 0n) + BigInt(t.amount));
    const gross = new Set(later.filter((t) => t.to === recipient && !exact(t) && sent.get(t.tx + t.from) === BigInt(amount)).map((t) => t.tx));
    for (const t of later.filter(exact)) gross.delete(t.tx);
    const matches = [...new Set(later.filter((t) => exact(t) || gross.has(t.tx)).map((t) => t.tx))]
      .map((tx) => ({ tx, logged: cited.has(tx), ...(gross.has(tx) ? { basis: 'total' } : {}) }));
    // Not a match, but worth a look: other amounts to the same recipient, and unlogged payments to anyone else.
    const near = later.filter((t) => !exact(t) && !gross.has(t.tx) && (t.to === recipient || !cited.has(t.tx)));
    const extra = {};
    if (near.length) extra.related = near.map((t) => ({ tx: t.tx, to: t.to, amount: t.amount, logged: cited.has(t.tx) }));
    const same = near.filter((t) => t.to === recipient);
    if (same.length) extra.sameRecipientTotal = same.reduce((sum, t) => sum + BigInt(t.amount), 0n).toString();
    if (matches.length) { refusals.push({ entry: index, outcome: 'observed', matches, ...extra }); return; }
    const reason = !signedWallets ? 'no_signed_wallet_set'
      : !signedWallets.every((w) => source.wallets.includes(w)) ? 'wallet_not_covered'
      : !source.source.startsWith(`${chain}/`) ? 'chain_not_covered'
      : source.source !== `${chain}/${token === 'native' ? 'tx-from' : 'transfer-from'}` ? 'wrong_source_kind'
      : token !== 'native' && !(source.tokens ?? []).includes(token) ? 'token_not_listed'
      : token === 'native' && signedWallets.some((w) => (source.contractWallets ?? []).includes(w)) ? 'contract_wallet'
      : !(Date.parse(source.from) <= at && Date.parse(source.to) >= dayEnd) ? 'window_not_covered'
      : source.evidence !== 'available' ? 'evidence_not_available'
      : null;
    refusals.push({ entry: index, ...(reason ? { outcome: 'unknown', reason } : { outcome: 'not_observed' }), ...extra });
  });
  return refusals;
}

if (import.meta.url === pathToFileURL(process.argv[1]).href) {
  const { attestation, cases } = JSON.parse(readFileSync(new URL('./refusal-vectors.json', import.meta.url), 'utf8'));
  let failed = 0;
  const altered = { ...attestation, entries: [attestation.entries[0].replace('|5000000|', '|5000001|')] };
  const signedOk = integrity(attestation) && !integrity(altered)
    && cases.filter((c) => c.signed).every((c) => JSON.stringify(c.entries) === JSON.stringify(attestation.entries) && c.day === attestation.day);
  if (!signedOk) failed++;
  console.log(`${signedOk ? 'PASS' : 'FAIL'} signed refusal verifies, altered amount does not, A to C use it`);
  for (const c of cases) {
    let got;
    try { got = JSON.stringify(evaluate(c.day, c.entries, c.signedWallets, c.source, c.transfers)); }
    catch (e) { if (!e.message.startsWith('rejected')) throw e; got = '"rejected"'; }
    const ok = got === JSON.stringify(c.expected);
    if (!ok) failed++;
    console.log(`${ok ? 'PASS' : 'FAIL'} ${c.id} ${c.title}${ok ? '' : `\n  got ${got}`}`);
  }
  console.log(`${cases.length + 1 - failed}/${cases.length + 1} pass`);
  process.exit(failed ? 1 : 0);
}
