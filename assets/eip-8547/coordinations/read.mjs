// Reads the chain itself and reports each coordination entry of an attestation (ERC-8547 optional profile).
// No dependencies, Node 24+:  node read.mjs <rpc-url> <run.json>      run.json: {"attestation": …, "coordinators": […]}
import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
import { evaluate, integrity, keccak256, report } from './check.mjs';

const id = (text) => '0x' + keccak256(Buffer.from(text, 'utf8')).toString('hex');
const PROPOSED = id('CoordinationProposed(bytes32,address,bytes32,uint256,uint256)');
const ACCEPTED = id('CoordinationAccepted(bytes32,address,bytes32,uint256,uint256)');
const EXECUTED = id('CoordinationExecuted(bytes32,address,bool,uint256,bytes)');
const PROPOSE = id('proposeCoordination((bytes32,uint64,uint64,address,bytes32,uint256,address[]),bytes,(bytes32,bytes32,bytes,bytes32,uint256,bytes))').slice(2, 10);
const LOOKBACK = 100000; // blocks before the execution in which the proposal is looked for
const TOO_WIDE = /range|response size|requested blocks/i; // how nodes say that eth_getLogs asked for too many blocks
const qty = (n) => `0x${n.toString(16)}`;

export function client(url) {
  return async (method, params) => {
    for (let attempt = 0; ; attempt++) {
      try {
        const res = await fetch(url, { method: 'POST', signal: AbortSignal.timeout(20000), headers: { 'content-type': 'application/json' }, body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params }) });
        const body = await res.json();
        if (body.error) throw new Error(`${method}: ${body.error.message}`);
        if (body.result === undefined) throw new Error(`${method}: no result`);
        return body.result; // null is an answer: the node does not have it
      } catch (e) {
        if (attempt === 4 || TOO_WIDE.test(e.message) || /pruned/i.test(e.message)) throw e; // asking again would not help
        await new Promise((r) => setTimeout(r, 500 * 2 ** attempt));
      }
    }
  };
}

// The intent and payload in the calldata of proposeCoordination, also inside a wrapping call. Nothing is trusted here: the checker
// recomputes both hashes, so a wrong reading only makes the preimage unavailable.
export function preimages(input) {
  for (let at = input.indexOf(PROPOSE, 2); at >= 0; at = input.indexOf(PROPOSE, at + 1)) {
    if (at % 2) continue;
    try {
      const data = Buffer.from(input.slice(at + 8), 'hex');
      const word = (p) => { if (p + 32 > data.length) throw new RangeError('calldata'); return data.subarray(p, p + 32); };
      const num = (p) => BigInt('0x' + word(p).toString('hex'));
      const pos = (p) => { const n = num(p); if (n > BigInt(data.length)) throw new RangeError('calldata'); return Number(n); };
      const hex = (p) => '0x' + word(p).toString('hex');
      const address = (p) => '0x' + word(p).subarray(12).toString('hex');
      const bytes = (p) => { const n = pos(p); if (p + 32 + n > data.length) throw new RangeError('calldata'); return '0x' + data.subarray(p + 32, p + 32 + n).toString('hex'); };
      const i = pos(0), p = pos(64), list = i + pos(i + 192);
      return {
        intent: { payloadHash: hex(i), expiry: String(num(i + 32)), nonce: String(num(i + 64)), agentId: address(i + 96), coordinationType: hex(i + 128),
          coordinationValue: String(num(i + 160)), participants: Array.from({ length: pos(list) }, (_, k) => address(list + 32 + 32 * k)) },
        payload: { version: hex(p), coordinationType: hex(p + 32), coordinationData: bytes(p + pos(p + 64)), conditionsHash: hex(p + 96),
          timestamp: String(num(p + 128)), metadata: bytes(p + pos(p + 160)) },
      };
    } catch (e) {
      if (!(e instanceof RangeError)) throw e;
    }
  }
  return null;
}

export async function read(rpc, { attestation, coordinators }) {
  const chain = `eip155:${Number(await rpc('eth_chainId', []))}`;
  // Only finalized blocks count: anything newer can still be replaced.
  const finalizedBlock = Number((await rpc('eth_getBlockByNumber', ['finalized', false])).number);
  const source = { chain, finalizedBlock, coordinators };
  const evidence = { transactions: {}, preimages: {} };
  const listed = new Set(coordinators.map((c) => c.address));

  const transaction = async (hash) => {
    if (evidence.transactions[hash]) return evidence.transactions[hash];
    const r = await rpc('eth_getTransactionReceipt', [hash]);
    if (!r) return null;
    const block = await rpc('eth_getBlockByNumber', [r.blockNumber, false]);
    if (!block) throw new Error(`no block ${r.blockNumber}`);
    return (evidence.transactions[hash] = { block: Number(r.blockNumber), transactionIndex: Number(r.transactionIndex), blockTimestamp: Number(block.timestamp),
      status: Number(r.status), logs: r.logs.map((l) => ({ logIndex: Number(l.logIndex), address: l.address.toLowerCase(), topics: l.topics, data: l.data })) });
  };

  // Back from the execution to the proposal: every acceptance lies between the two.
  const history = async (coordinator, intent, last) => {
    // Nodes cap the block range of eth_getLogs, each differently: shrink until this one accepts it.
    for (let to = last, size = 10000; to >= 0 && to > last - LOOKBACK;) {
      const from = Math.max(0, to - size + 1);
      let logs;
      try {
        logs = await rpc('eth_getLogs', [{ address: coordinator, fromBlock: qty(from), toBlock: qty(to), topics: [[PROPOSED, ACCEPTED], intent] }]);
      } catch (e) {
        if (!(TOO_WIDE.test(e.message) || /limit/i.test(e.message)) || size <= 10) throw e;
        size = Math.floor(size / (size > 2000 ? 5 : 10));
        continue;
      }
      for (const l of logs) await transaction(l.transactionHash);
      const proposal = logs.find((l) => l.topics[0] === PROPOSED);
      if (proposal) {
        const tx = await rpc('eth_getTransactionByHash', [proposal.transactionHash]);
        const found = tx && preimages(tx.input);
        if (found) evidence.preimages[intent] = found;
        return;
      }
      to = from - 1;
    }
    console.error(`no proposal of ${intent} in the ${LOOKBACK} blocks before its execution`);
  };

  const done = new Set();
  for (const text of attestation.entries) {
    const f = text.split('|');
    if (f[1] !== 'erc8001' || f.length !== 7 || f[2] !== chain || !listed.has(f[4])) continue;
    const hash = f[6] || f[3];
    if (!/^0x[0-9a-f]{64}$/.test(hash)) continue;
    const tx = await transaction(hash);
    // Every listed execution in the transaction, not only the entry's: the effect of one payment depends on the others (section 4).
    for (const l of tx?.logs ?? []) {
      const key = l.address + l.topics[1];
      if (l.topics[0] !== EXECUTED || l.topics.length !== 3 || !listed.has(l.address) || done.has(key)) continue;
      done.add(key);
      await history(l.address, l.topics[1], tx.block);
    }
  }
  return { source, evidence };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [url, file] = process.argv.slice(2);
  if (!url || !file) { console.error('usage: node read.mjs <rpc-url> <run.json>'); process.exit(2); }
  const run = JSON.parse(readFileSync(file, 'utf8')), att = run.attestation;
  if (!integrity(att)) { console.error('integrity FAILED: not the log the key signed'); process.exit(1); }
  console.error('integrity ok');
  const { source, evidence } = await read(client(url), run);
  console.log(report(att, source, evaluate(att.day, att.entries, att.wallets, source, evidence)));
}
