// Reads the chain itself and reports each refusal entry of an attestation (ERC-8547 optional profile).
// No dependencies, Node 24+:  node read.mjs <rpc-url> <attestation.json>
import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
import { evaluate, integrity, keccak256 } from './check.mjs';

const TRANSFER = '0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef';
const qty = (n) => `0x${n.toString(16)}`;
const topic = (a) => `0x${'0'.repeat(24)}${a.slice(2)}`;
const iso = (s) => new Date(s * 1000).toISOString().replace('.000Z', 'Z');

export function client(url) {
  return async (method, params) => {
    for (let attempt = 0; ; attempt++) {
      try {
        const res = await fetch(url, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params }) });
        const body = await res.json();
        if (body.error) throw new Error(`${method}: ${body.error.message}`);
        if (body.result === null || body.result === undefined) throw new Error(`${method}: no result`);
        return body.result;
      } catch (e) {
        if (attempt === 4 || /range|pruned/i.test(e.message)) throw e; // asking again would not help
        await new Promise((r) => setTimeout(r, 500 * 2 ** attempt));
      }
    }
  };
}

// First block in [lo, hi] for which `test` holds, assuming it holds for every later one. hi + 1 if none.
async function firstBlock(lo, hi, test) {
  let [a, b] = [lo, hi + 1];
  while (a < b) {
    const mid = Math.floor((a + b) / 2);
    if (await test(mid)) b = mid; else a = mid + 1;
  }
  return a;
}

export async function readSource(rpc, { day, entries, wallets }) {
  const refusals = entries.map((e) => e.split('|')).filter((f) => f[1] === 'refusal' && f.length === 8);
  if (!refusals.length) throw new Error('no refusal entry to check');
  const chain = refusals[0][2];
  if (refusals.some((f) => f[2] !== chain)) throw new Error('one chain per run: split the entries by chain');
  if (`eip155:${Number(await rpc('eth_chainId', []))}` !== chain) throw new Error(`the RPC is not on ${chain}`);

  const tokens = [...new Set(refusals.map((f) => f[3]).filter((t) => t !== 'native'))];
  const wantNative = refusals.some((f) => f[3] === 'native');
  const stamp = async (n) => Number((await rpc('eth_getBlockByNumber', [qty(n), false])).timestamp);
  // Only finalized blocks count: anything newer can still be replaced.
  const latest = Number((await rpc('eth_getBlockByNumber', ['finalized', false])).number);
  const dayStart = Date.parse(`${day}T00:00:00Z`) / 1000;
  // Nothing before the earliest refusal can match it, and nodes keep recent state longer than old state.
  const times0 = refusals.map((f) => Math.floor(Date.parse(f[0]) / 1000)).filter((t) => t >= dayStart && t < dayStart + 86400);
  const start = times0.length ? Math.min(...times0) : dayStart;
  // Walk back from the head instead of searching from block 0: many nodes prune old blocks.
  let step = 1000;
  while (latest - step > 0 && (await stamp(latest - step)) >= start) step *= 2;
  const first = await firstBlock(Math.max(0, latest - step), latest, async (n) => (await stamp(n)) >= start);
  const after = await firstBlock(first, latest, async (n) => (await stamp(n)) >= dayStart + 86400);
  const last = after - 1;
  if (first > last) throw new Error(`no finalized blocks yet for ${day}`);
  // The window ends where the day ends, or at the last finalized block if that is earlier.
  const to = after <= latest ? dayStart + 86400 : (await stamp(latest)) + 1; // the window excludes `to`

  const transfers = [];
  const contractWallets = [];
  // Each source has its own evidence: a node that cannot serve one may still serve the other.
  const evidence = { token: 'available', native: 'available' };
  const failed = (kind, e) => {
    console.error(`${kind} evidence incomplete: ${e.message}`);
    evidence[kind] = transfers.some((t) => (t.token === 'native') === (kind === 'native')) ? 'partial' : 'unavailable';
  };
  const times = new Map();
  const timeOf = async (n) => { if (!times.has(n)) times.set(n, await stamp(n)); return iso(times.get(n)); };

  try {
    if (tokens.length) {
      // Nodes cap the block range of eth_getLogs, each differently: shrink until this one accepts it.
      for (let from = first, size = 10000; from <= last;) {
        let logs;
        try {
          logs = await rpc('eth_getLogs', [{ address: tokens, fromBlock: qty(from), toBlock: qty(Math.min(from + size - 1, last)), topics: [TRANSFER, wallets.map(topic)] }]);
        } catch (e) {
          if (!/range|limit/i.test(e.message) || size <= 10) throw e;
          size = Math.floor(size / (size > 2000 ? 5 : 10));
          continue;
        }
        from += size;
        for (const l of logs) {
          if (l.topics.length !== 3) continue; // ERC-721 shares the topic and has a fourth one: not covered
          transfers.push({ tx: l.transactionHash, chain, token: l.address.toLowerCase(), from: `0x${l.topics[1].slice(26)}`, to: `0x${l.topics[2].slice(26)}`, amount: BigInt(l.data).toString(), time: await timeOf(Number(l.blockNumber)) });
        }
      }
    }
  } catch (e) {
    failed('token', e);
  }
  try {
    if (wantNative) {
      for (const wallet of wallets) {
        if ((await rpc('eth_getCode', [wallet, qty(last)])) !== '0x') { contractWallets.push(wallet); continue; }
        // A wallet without code can only send native coin in its own transactions, and each one raises its nonce.
        const nonce = async (n) => Number(await rpc('eth_getTransactionCount', [wallet, qty(n)]));
        const before = await nonce(first - 1);
        const end = await nonce(last);
        let low = first;
        for (let n = before; n < end; n++) {
          const at = await firstBlock(low, last, async (b) => (await nonce(b)) > n);
          const block = await rpc('eth_getBlockByNumber', [qty(at), true]);
          const tx = block.transactions.find((t) => t.from.toLowerCase() === wallet && Number(t.nonce) === n);
          if (!tx) { evidence.native = 'partial'; continue; }
          low = at;
          const receipt = await rpc('eth_getTransactionReceipt', [tx.hash]);
          if (receipt.status !== '0x1' || !tx.to || BigInt(tx.value) === 0n) continue;
          transfers.push({ tx: tx.hash, chain, token: 'native', from: wallet, to: tx.to.toLowerCase(), amount: BigInt(tx.value).toString(), time: await timeOf(at) });
        }
      }
    }
  } catch (e) {
    failed('native', e);
  }

  const shared = { from: iso(start), to: iso(to), wallets };
  return {
    transfers,
    token: tokens.length ? { source: `${chain}/transfer-from`, ...shared, tokens, evidence: evidence.token } : null,
    native: wantNative ? { source: `${chain}/tx-from`, ...shared, contractWallets, evidence: evidence.native } : null,
    blocks: { from: first, to: last },
  };
}

// RFC 8785 for the values used here: strings, integers, arrays and plain objects.
export const jcs = (v) => Array.isArray(v) ? `[${v.map(jcs).join(',')}]`
  : v && typeof v === 'object' ? `{${Object.keys(v).sort().map((k) => `${JSON.stringify(k)}:${jcs(v[k])}`).join(',')}}`
  : JSON.stringify(v);

export async function report(rpc, att) {
  const read = await readSource(rpc, att);
  const messageHash = `0x${keccak256(Buffer.from(att.message, 'utf8')).toString('hex')}`;
  // One report per source: token entries and native entries are read differently.
  return ['token', 'native'].filter((k) => read[k]).map((k) => {
    const all = evaluate(att.day, att.entries, att.wallets, read[k], read.transfers);
    const mine = all.filter((r) => (att.entries[r.entry].split('|')[3] === 'native') === (k === 'native'));
    return { v: 1, standard: 'pq-agent-log-refusal-report', messageHash, source: read[k], refusals: mine };
  });
}

if (import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [url, file] = process.argv.slice(2);
  if (!url || !file) { console.error('usage: node read.mjs <rpc-url> <attestation.json>'); process.exit(2); }
  const att = JSON.parse(readFileSync(file, 'utf8'));
  if (!integrity(att)) { console.error('integrity FAILED: not the log the key signed'); process.exit(1); }
  console.error('integrity ok');
  for (const r of await report(client(url), att)) console.log(jcs(r));
}
