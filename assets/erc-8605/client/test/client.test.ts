import { bindingRecordHistory } from "../src/index.js";
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { spawn, type ChildProcess } from "node:child_process";
import { readFileSync, readdirSync } from "node:fs";
import { createPublicClient, createWalletClient, http, decodeFunctionData, type Address, type Hex, keccak256, toHex } from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { foundry } from "viem/chains";
import { TokyoWorkClient, describeTerms, termsHashOf } from "../src/index.js";
import { tools, callTool } from "../src/mcp.js";
import { tokyoWorkAbi } from "../src/abi.js";

// The harness signs with anvil's well-known LOCAL development keys. The client under test never sees a key.
const PK = ["0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80", "0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d", "0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a"] as const;
const [poster, worker, juror] = PK.map((k) => privateKeyToAccount(k));
const PORT = 8599; const url = `http://127.0.0.1:${PORT}`;
const chain = { ...foundry, id: 31337 };
let anvil: ChildProcess; const pub = createPublicClient({ chain, transport: http(url) });
const wallet = (a: typeof poster) => createWalletClient({ account: a, chain, transport: http(url) });
const art = (name: string, file: string) => JSON.parse(readFileSync(`../reference/out/${file}/${name}.json`, "utf8"));
let market: Address, token: Address, arbiter: Address;

async function send(who: typeof poster, tx: { to: Address; data: Hex; value: bigint }) {
  const hash = await wallet(who).sendTransaction({ to: tx.to, data: tx.data, value: tx.value, gas: 8_000_000n });
  const rc = await pub.waitForTransactionReceipt({ hash }); assert.equal(rc.status, "success"); return rc;
}
async function deploy(who: typeof poster, a: any, args: unknown[]) {
  const hash = await wallet(who).deployContract({ abi: a.abi, bytecode: a.bytecode.object as Hex, args, gas: 12_000_000n });
  const rc = await pub.waitForTransactionReceipt({ hash }); assert.ok(rc.contractAddress); return rc.contractAddress!;
}
const warp = async (s: number) => { await pub.request({ method: "evm_increaseTime", params: [s] } as any); await pub.request({ method: "evm_mine", params: [] } as any); };

before(async () => {
  anvil = spawn("anvil", ["--port", String(PORT), "--silent"], { stdio: "ignore" });
  for (let i = 0; i < 50; i++) { try { await pub.getBlockNumber(); break; } catch { await new Promise((r) => setTimeout(r, 200)); } }
  token = await deploy(poster, art("MockToken", "Mocks.sol"), []);
  market = await deploy(poster, art("TokyoWork", "TokyoWork.sol"), [0, "0x0000000000000000000000000000000000000000", "0x00000000000000000000000000000000000000aa", "0x0000000000000000000000000000000000000000", "0x0000000000000000000000000000000000000000", "0x0000000000000000000000000000000000000000"]);
  const mintAbi = [{ type: "function", name: "mint", stateMutability: "nonpayable", inputs: [{ name: "to", type: "address" }, { name: "a", type: "uint256" }], outputs: [] }] as const;
  for (const a of [poster, worker, juror]) await wallet(poster).writeContract({ address: token, abi: mintAbi, functionName: "mint", args: [a.address, 10n ** 12n] });
  arbiter = await deploy(poster, art("JuryArbiter", "JuryArbiter.sol"), [market, { bondToken: token, randomSource: "0x0000000000000000000000000000000000000000", sink: "0x00000000000000000000000000000000000000bb", minStake: 100n, missedSlash: 10n, caseFee: 0n, appealBond: 0n, seats1: 3, quorum1: 2, seats2: 5, quorum2: 3, commitWindow: 3600, revealWindow: 3600, appealWindow: 3600, randomTimeout: 3600, weakWindow: 3600 }]);
});
after(() => { anvil?.kill(); });

const mk = () => new TokyoWorkClient({ market, chainId: 31337, arbiter, reader: pub as any });

test("a job goes post -> accept -> deliver -> approve using only unsigned transactions from the client", async () => {
  const c = mk(); const id = await c.nextId(poster.address);
  const reward = 1_000_000n; const deadline = BigInt(Math.floor(Date.now() / 1000) + 86400 * 5);
  await send(poster, c.approveToken(token, market, reward, reward));
  await send(poster, c.post(TokyoWorkClient.terms({ token, reward, deadline: (await pub.getBlock()).timestamp + 5n * 86400n, contentHash: keccak256(toHex("job text")) })));
  assert.equal(await c.statusOf(id), "Open");
  await send(worker, c.accept(id)); assert.equal(await c.statusOf(id), "Active");
  await send(worker, c.deliver(id, keccak256(toHex("the work")))); assert.equal(await c.statusOf(id), "Delivered");
  const bal = async (a: Address) => (await pub.readContract({ address: token, abi: [{ type: "function", name: "balanceOf", stateMutability: "view", inputs: [{ name: "a", type: "address" }], outputs: [{ type: "uint256" }] }], functionName: "balanceOf", args: [a] })) as bigint;
  const w0 = await bal(worker.address);
  await send(poster, c.approve(id)); assert.equal(await c.statusOf(id), "Paid");
  assert.equal((await bal(worker.address)) - w0, reward); assert.equal(await c.workerBpsOf(id), 10_000);
  void deadline;
});

test("silence: the exit the MCP settle tool points at is the right one, and anyone can send it", async () => {
  const c = mk(); const id = await c.nextId(poster.address);
  await send(poster, c.approveToken(token, market, 1_000_000n, 1_000_000n));
  await send(poster, c.post(TokyoWorkClient.terms({ token, reward: 1_000_000n, deadline: (await pub.getBlock()).timestamp + 5n * 86400n, contentHash: keccak256(toHex("silent")) })));
  await send(worker, c.accept(id)); await send(worker, c.deliver(id, keccak256(toHex("w"))));
  const early = (await callTool(c, "twp_settle", { id })) as any; assert.equal(early.due, false);       // nextTimeout names claimAfterSilence, but its time has not come
  assert.ok(BigInt(early.at) > (await pub.getBlock()).timestamp);
  await warp(86400 + 5);
  const out = (await callTool(c, "twp_settle", { id })) as any;
  const dec = decodeFunctionData({ abi: tokyoWorkAbi, data: out.tx.data }); assert.equal(dec.functionName, "claimAfterSilence");
  await send(juror, { ...out.tx, value: BigInt(out.tx.value) });                                                                             // a third party sends it
  assert.equal(await c.statusOf(id), "Paid");
});

test("reject, dispute, and the jury commitment hash from the client equals the contract's", async () => {
  const c = mk(); const id = await c.nextId(poster.address);
  await send(poster, c.approveToken(token, market, 1_000_000n, 1_000_000n));
  await send(poster, c.post(TokyoWorkClient.terms({ token, reward: 1_000_000n, deadline: (await pub.getBlock()).timestamp + 20n * 86400n, rulingWindow: 5 * 86400, rulingLapseBps: 5000, arbiter, contentHash: keccak256(toHex("disputed")) })));
  await send(worker, c.accept(id)); await send(worker, c.deliver(id, keccak256(toHex("w"))));
  await send(poster, c.reject(id, keccak256(toHex("why")))); await send(worker, c.dispute(id));
  assert.equal(await c.statusOf(id), "Disputed");
  const salt = keccak256(toHex("salt")); const local = c.commitmentOf(id, 1, juror.address, 7000, salt);
  const onchain = await pub.readContract({ address: arbiter, abi: (await import("../src/abi.js")).juryArbiterAbi, functionName: "commitmentOf", args: [id, 1, juror.address, 7000, salt] });
  assert.equal(local, onchain);
  const viaTool = (await callTool(c, "twp_jury_commitment", { id, round: 1, juror: juror.address, workerBps: 7000, salt })) as any; assert.equal(viaTool.commitment, onchain);
  await assert.rejects(() => send(juror, c.settleLapsedRuling(id)));                                      // too early: the market refuses
});

test("every tool rejects malformed arguments and every write tool returns an unsigned tx", async () => {
  const c = mk();
  await assert.rejects(() => callTool(c, "twp_approve", { id: "0x12" }));
  await assert.rejects(() => callTool(c, "twp_approve", { id: "0x" + "11".repeat(32), extra: 1 }));
  await assert.rejects(() => callTool(c, "nope", {}));
  const r = (await callTool(new TokyoWorkClient({ market, chainId: 31337 }), "twp_approve", { id: "0x" + "11".repeat(32), unsafe: true })) as any;
  assert.deepEqual(Object.keys(r).sort(), ["chainId", "data", "description", "to", "value"]); assert.equal(r.value, "0");
  assert.ok(tools.every((t) => t.name.startsWith("twp_") && t.description.length > 10));
});

test("the client source holds no key, signs nothing and sends nothing", () => {
  for (const f of readdirSync("src").filter((x) => x.endsWith(".ts") && x !== "abi.ts")) {
    const s = readFileSync(`src/${f}`, "utf8");
    for (const bad of ["privateKey", "privateKeyToAccount", "signTransaction", "sendTransaction", "sendRawTransaction", "signMessage", "createWalletClient", "mnemonic"]) assert.ok(!s.includes(bad), `${f} mentions ${bad}`);
  }
});

test("approvals go only to the configured market or arbiter, and only up to a job-sized cap", async () => {
  const c = mk();
  assert.throws(() => c.approveToken(token, "0x000000000000000000000000000000000000dEaD", 1n, 1n), /refused/);
  assert.throws(() => c.approveToken(token, market, (1n << 256n) - 1n, 1_000_000n), /job-sized cap/);
  assert.throws(() => c.approveToken(token, market, 1_000_001n, 1_000_000n), /job-sized cap/);
  assert.throws(() => c.approveToken(token, market, 1n << 200n, 1n << 200n), /unlimited or near-unlimited/);   // v0.7.3: the ceiling holds even when the caller sets cap = amount
  const ok = c.approveToken(token, market, 1_000_000n, 1_000_000n);
  assert.equal(ok.to, token); assert.ok(ok.description.includes(token) && ok.description.includes("1000000 raw base units"));
  assert.equal(c.approveToken(token, arbiter, 1n, 1n).to, token);
  // approveForPost: reward + fee (fee read from the market); approveForAccept: the job's bond in the job's token
  const fee = BigInt((await pub.readContract({ address: market, abi: tokyoWorkAbi, functionName: "feeBps" })) as number);
  const p = await c.approveForPost(token, 1_000_000n);
  const amt = (d: Hex) => decodeFunctionData({ abi: [{ type: "function", name: "approve", stateMutability: "nonpayable", inputs: [{ name: "s", type: "address" }, { name: "a", type: "uint256" }], outputs: [{ type: "bool" }] }], data: d }).args![1] as bigint;
  assert.equal(amt(p.data), 1_000_000n + (1_000_000n * fee) / 10_000n);
  const id = await c.nextId(poster.address);
  await send(poster, c.approveToken(token, market, 1_000_000n, 1_000_000n));
  await send(poster, c.post(TokyoWorkClient.terms({ token, reward: 1_000_000n, bond: 40_000n, deadline: (await pub.getBlock()).timestamp + 5n * 86400n, contentHash: keccak256(toHex("appr")) })));
  const ac = await c.approveForAccept(id); assert.equal(amt(ac.data), 40_000n); assert.equal(ac.to.toLowerCase(), token.toLowerCase()); assert.ok(ac.description.includes("bond"));
  const viaTool = (await callTool(c, "twp_approve_token", { purpose: "accept", id })) as any; assert.equal(BigInt(amt(viaTool.data)), 40_000n);
  await assert.rejects(() => callTool(c, "twp_approve_token", { purpose: "post", token, reward: "5", amount: "1" }), /unexpected/);  // no free-form amount
});

test("post describes every value-moving field, including arbiter, admitter and reservation", () => {
  const c = mk(); const evil = "0x00000000000000000000000000000000000000e1" as Address;
  const t = TokyoWorkClient.terms({ token, reward: 5n, bond: 7n, deadline: 99n, arbiter: evil, admitter: evil, reservedFor: evil, reservedUntil: 123n, contentHash: keccak256(toHex("x")), rejectBps: 11, rulingLapseBps: 22, forfeitToPosterBps: 33, silenceBps: 9000 });
  const d = c.post(t).description;
  for (const need of [market, "chain 31337", `token=${token}`, "reward=5", "bond=7", "deadline=99", "reviewWindow=86400", "escalateWindow=86400", "rulingWindow=259200", "rejectBps=11", "rulingLapseBps=22", "forfeitToPosterBps=33", "silenceBps=9000", `arbiter=${evil}`, `admitter=${evil}`, `reservedFor=${evil}`, "reservedUntil=123", `contentHash=${t.contentHash}`]) assert.ok(d.includes(need), `missing ${need}`);
  assert.equal(d, c.post(t).description); assert.ok(!d.includes("\n")); assert.equal(describeTerms(t), describeTerms({ ...t }));
});

test("accept/approve described: read the live job, enforce maxBond and expectedTermsHash, MCP uses them with a reader", async () => {
  const c = mk(); const id = await c.nextId(poster.address);
  const t = TokyoWorkClient.terms({ token, reward: 1_000_000n, bond: 50_000n, deadline: (await pub.getBlock()).timestamp + 5n * 86400n, contentHash: keccak256(toHex("described")) });
  await send(poster, c.approveToken(token, market, 2_000_000n, 2_000_000n)); await send(poster, c.post(t));
  const job = (await c.getJob(id)) as any; assert.equal(termsHashOf(job.terms), termsHashOf(t));
  const d = (await c.acceptDescribed(id)).description.toLowerCase();
  for (const need of [id, `poster=${poster.address}`, `token=${token}`, "reward=1000000", "bond=50000", "arbiter=", "admitter=", "deadline="]) assert.ok(d.includes(need.toLowerCase()), `missing ${need}`);
  await assert.rejects(() => c.acceptDescribed(id, 0n, { maxBond: 49_999n }), /maxBond/);
  await assert.rejects(() => c.acceptDescribed(id, 0n, { expectedTermsHash: keccak256(toHex("other")) }), /terms hash/);
  const ok = await c.acceptDescribed(id, 0n, { maxBond: 50_000n, expectedTermsHash: termsHashOf(t) });
  // the reward is ALWAYS bound: acceptAt with max(minReward, live reward), never plain accept
  for (const tx of [ok, await c.acceptDescribed(id, 0n, { minReward: 1n })]) { const dd = decodeFunctionData({ abi: tokyoWorkAbi, data: tx.data }); assert.equal(dd.functionName, "acceptAt"); assert.equal(dd.args![2], 1_000_000n); }
  assert.equal(decodeFunctionData({ abi: tokyoWorkAbi, data: (await c.acceptDescribed(id, 0n, { minReward: 2_000_000n })).data }).args![2], 2_000_000n);
  const full = ok.description; for (const need of [describeTerms(t), "status=Open", `market=${market}`, "chainId=31337", "agentId=0"]) assert.ok(full.toLowerCase().includes(need.toLowerCase()), `missing ${need}`);
  const viaTool = (await callTool(c, "twp_accept", { id, maxBond: "50000" })) as any; assert.ok(viaTool.description.includes("bond=50000"));
  await assert.rejects(() => callTool(c, "twp_accept", { id, maxBond: "1" }), /maxBond/);
  const noReader = new TokyoWorkClient({ market, chainId: 31337 });
  await assert.rejects(() => callTool(noReader, "twp_accept", { id }), /unsafe/);                      // no reader: refuse unless unsafe
  await assert.rejects(() => callTool(noReader, "twp_approve", { id }), /unsafe/);
  assert.equal(((await callTool(noReader, "twp_accept", { id, unsafe: true })) as any).description, `Accept job ${id}`);
  await assert.rejects(() => callTool(noReader, "twp_accept", { id, maxBond: "1" }), /reader/);
  await send(worker, c.approveToken(token, market, 50_000n, 50_000n)); await send(worker, ok); await send(worker, c.deliver(id, keccak256(toHex("w"))));
  const ap = ((await callTool(c, "twp_approve", { id })) as any).description;
  assert.ok(ap.includes("reward=1000000") && ap.includes("status=Delivered") && ap.includes(`deliverable=${keccak256(toHex("w"))}`) && ap.toLowerCase().includes(describeTerms(t).toLowerCase()));
  assert.equal(((await callTool(noReader, "twp_approve", { id, unsafe: true })) as any).description, `Approve and pay job ${id}`);
  assert.ok((await c.approveDescribed(id)).description.toLowerCase().includes(`worker=${worker.address}`.toLowerCase()));
});

test("described calls refuse a job in the wrong state (accept needs Open, approve needs Delivered)", async () => {
  const c = mk(); const id = await c.nextId(poster.address);
  await send(poster, c.approveToken(token, market, 1_000_000n, 1_000_000n));
  await send(poster, c.post(TokyoWorkClient.terms({ token, reward: 1_000_000n, deadline: (await pub.getBlock()).timestamp + 5n * 86400n, contentHash: keccak256(toHex("state")) })));
  await assert.rejects(() => c.approveDescribed(id), /not Delivered/);                                  // Open
  await send(worker, c.accept(id));
  await assert.rejects(() => c.acceptDescribed(id), /not Open/);                                        // Active
  await assert.rejects(() => c.approveDescribed(id), /not Delivered/);
});

test("the reader must be on the configured chain", async () => {
  const wrong = new TokyoWorkClient({ market, chainId: 1, reader: pub as any });
  await assert.rejects(() => wrong.statusOf(("0x" + "11".repeat(32)) as Hex), /chain 31337.*chain 1|chain 1/);
  await assert.rejects(() => wrong.approveForPost(token, 1_000_000n), /refused: the reader is on chain/);
});

test("post with a parent goes to postSub (the market's post() reverts for a parent)", async () => {
  const c = mk(); const parent = ("0x" + "22".repeat(32)) as Hex;
  const tx = c.post(TokyoWorkClient.terms({ token, reward: 5n, deadline: 99n, parent, contentHash: keccak256(toHex("sub")) }));
  const dd = decodeFunctionData({ abi: tokyoWorkAbi, data: tx.data }); assert.equal(dd.functionName, "postSub"); assert.equal(dd.args![0], parent);
  assert.ok(tx.description.includes(`parent=${parent}`));
  const viaTool = (await callTool(c, "twp_post", { token, reward: "5", deadline: "99", contentHash: keccak256(toHex("sub")), parent })) as any;
  assert.equal(decodeFunctionData({ abi: tokyoWorkAbi, data: viaTool.data }).functionName, "postSub");
  assert.equal(decodeFunctionData({ abi: tokyoWorkAbi, data: c.post(TokyoWorkClient.terms({ token, reward: 5n, deadline: 99n, contentHash: keccak256(toHex("p")) })).data }).functionName, "post");
});

test("acceptWithAdmission builder and admissionTypedData match the contract digest, from on-chain values only", async () => {
  const c = mk(); const id = await c.nextId(poster.address);
  await send(poster, c.approveToken(token, market, 1_000_000n, 1_000_000n));
  await send(poster, c.post(TokyoWorkClient.terms({ token, reward: 1_000_000n, deadline: (await pub.getBlock()).timestamp + 5n * 86400n, admitter: juror.address, contentHash: keccak256(toHex("admit")) })));
  const vd = (await pub.getBlock()).timestamp + 3600n;
  const td = await c.admissionTypedData(id, worker.address, 0n, vd);
  assert.equal(td.domain.name, "TokyoWork"); assert.equal(td.domain.version, "1"); assert.equal(td.message.reward, 1_000_000n);
  const { hashTypedData } = await import("viem");
  const onchain = await pub.readContract({ address: market, abi: tokyoWorkAbi, functionName: "admissionDigest", args: [id, worker.address, 0n, vd] });
  assert.equal(hashTypedData(td as any), onchain);
  const sig = await juror.signTypedData(td as any);                                                  // the admitter signs in the test harness only
  const tx = c.acceptWithAdmission(id, 0n, vd, sig);
  assert.ok(tx.description.includes(id) && tx.description.includes(String(vd)) && /admitter/.test(tx.description));
  assert.ok(td.description.toLowerCase().includes(`admitter=${juror.address}`.toLowerCase()) && td.description.includes("status=Open") && td.description.includes("reward=1000000"));
  await assert.rejects(() => c.admissionTypedData(id, worker.address, 0n, vd, { expectedTermsHash: keccak256(toHex("other")) }), /terms hash/);
  await assert.rejects(() => c.admissionTypedData(id, worker.address, 0n, vd, { admitter: worker.address }), /admitter/);
  await assert.rejects(() => new TokyoWorkClient({ market, chainId: 31337 }).admissionTypedData(id, worker.address, 0n, vd), /reader/);
  const args = { id, voucherDeadline: vd.toString(), signature: sig };
  await assert.rejects(() => callTool(c, "twp_accept_with_admission", args), /missing admitter/);
  await assert.rejects(() => callTool(c, "twp_accept_with_admission", { ...args, admitter: worker.address }), /admitter/);
  await assert.rejects(() => callTool(new TokyoWorkClient({ market, chainId: 31337 }), "twp_accept_with_admission", { ...args, admitter: juror.address }), /reader/);
  const viaTool = (await callTool(c, "twp_accept_with_admission", { ...args, admitter: juror.address })) as any; assert.equal(viaTool.to, market); assert.ok(viaTool.description.includes("status=Open"));
  await send(worker, tx); assert.equal(await c.statusOf(id), "Active");
  await assert.rejects(() => callTool(c, "twp_accept_with_admission", { ...args, admitter: juror.address }), /not Open/);
  await assert.rejects(() => c.admissionTypedData(id, worker.address, 0n, vd), /not Open/);
});

test("twp_settle says due only once the exit's time has come", async () => {
  const c = mk(); const id = await c.nextId(poster.address);
  await send(poster, c.approveToken(token, market, 1_000_000n, 1_000_000n));
  await send(poster, c.post(TokyoWorkClient.terms({ token, reward: 1_000_000n, deadline: (await pub.getBlock()).timestamp + 5n * 86400n, contentHash: keccak256(toHex("due")) })));
  await send(worker, c.accept(id)); await send(worker, c.deliver(id, keccak256(toHex("w"))));
  const early = (await callTool(c, "twp_settle", { id })) as any; assert.equal(early.due, false); assert.ok(early.at && !early.tx);
  await warp(86400 + 5);
  const late = (await callTool(c, "twp_settle", { id })) as any; assert.equal(late.due, true); assert.ok(late.tx);
});

test("bindingRecordHistory flags a record that once named another contract and was erased", async () => {
  const singleton = "0x00000000000000000000000000000000000000a1" as const, other = "0x00000000000000000000000000000000000000b2";
  const log = (block: bigint, value: string) => ({ blockNumber: block, logIndex: 0, args: { metadataKey: "agent-binding", metadataValue: value } });
  const mk = (logs: any[]) => ({ getLogs: async () => logs } as any);
  const erased = await bindingRecordHistory(mk([log(5n, other), log(9n, "0x")]), "0x00000000000000000000000000000000000000c3", 7n, singleton);
  assert.equal(erased.suspicious, true); assert.equal(erased.everNamedOther, true);
  const standing = await bindingRecordHistory(mk([log(5n, other)]), "0x00000000000000000000000000000000000000c3", 7n, singleton);
  assert.equal(standing.suspicious, false);   // still names the other contract: the control contract already refuses it
  const never = await bindingRecordHistory(mk([log(5n, singleton), log(9n, "0x")]), "0x00000000000000000000000000000000000000c3", 7n, singleton);
  assert.equal(never.suspicious, false); assert.equal(never.everNamedOther, false);
  const none = await bindingRecordHistory(mk([]), "0x00000000000000000000000000000000000000c3", 7n, singleton);
  assert.equal(none.suspicious, false);
});
