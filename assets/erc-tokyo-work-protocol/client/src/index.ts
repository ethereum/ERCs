// Tokyo Work client. Builds UNSIGNED transactions and reads state. It never holds a key, never signs and never sends.
// A wallet (or the caller's own signer) takes each `UnsignedTx`, shows it to the person, signs it and sends it.
import { encodeFunctionData, encodeAbiParameters, keccak256, type Address, type Hex, type PublicClient, parseAbiParameters, type AbiParameter } from "viem";
import { tokyoWorkAbi, juryArbiterAbi } from "./abi.js";

export interface UnsignedTx { to: Address; data: Hex; value: 0n; chainId: number; description: string }

export interface Terms {
  token: Address; reward: bigint; bond: bigint; deadline: bigint; reviewWindow: number; escalateWindow: number; rulingWindow: number;
  rejectBps: number; rulingLapseBps: number; forfeitToPosterBps: number; silenceBps: number; arbiter: Address; admitter: Address; reservedFor: Address; reservedUntil: bigint;
  contentHash: Hex; parent: Hex;
}

const ERC20_APPROVE = [{ type: "function", name: "approve", stateMutability: "nonpayable", inputs: [{ name: "spender", type: "address" }, { name: "amount", type: "uint256" }], outputs: [{ type: "bool" }] }] as const;
const ZERO = "0x0000000000000000000000000000000000000000" as Address;
const ZERO32 = ("0x" + "00".repeat(32)) as Hex;
export const STATUS = ["None", "Open", "Active", "Delivered", "RejectPending", "Disputed", "Paid", "Rejected", "Refunded", "Cancelled"] as const;

const TERMS_ABI = ((tokyoWorkAbi as any).find((x: any) => x.type === "function" && x.name === "getJob").outputs[0].components.find((c: any) => c.name === "terms").components) as AbiParameter[];
/** keccak256(abi.encode(terms)): the hash the contract binds an admission voucher to. */
export function termsHashOf(t: Terms): Hex { return keccak256(encodeAbiParameters([{ type: "tuple", components: TERMS_ABI }] as any, [t] as any)); }
/** One stable line naming EVERY value-moving field of the terms (and the market and chain), so a brief cannot hide an arbiter, admitter or reservation. */
export function describeTerms(t: Terms): string {
  return `token=${t.token} reward=${t.reward} bond=${t.bond} deadline=${t.deadline} reviewWindow=${t.reviewWindow} escalateWindow=${t.escalateWindow} rulingWindow=${t.rulingWindow} rejectBps=${t.rejectBps} rulingLapseBps=${t.rulingLapseBps} forfeitToPosterBps=${t.forfeitToPosterBps} silenceBps=${t.silenceBps} arbiter=${t.arbiter} admitter=${t.admitter} reservedFor=${t.reservedFor} reservedUntil=${t.reservedUntil} contentHash=${t.contentHash} parent=${t.parent}`;
}

export class TokyoWorkClient {
  constructor(readonly opts: { market: Address; chainId: number; arbiter?: Address; reader?: PublicClient }) {}

  private tx(to: Address, abi: any, functionName: string, args: unknown[], description: string): UnsignedTx {
    return { to, data: encodeFunctionData({ abi, functionName, args } as any), value: 0n, chainId: this.opts.chainId, description };
  }
  private m(fn: string, args: unknown[], d: string) { return this.tx(this.opts.market, tokyoWorkAbi, fn, args, d); }
  private a(fn: string, args: unknown[], d: string) {
    if (!this.opts.arbiter) throw new Error("no arbiter address configured");
    return this.tx(this.opts.arbiter, juryArbiterAbi, fn, args, d);
  }
  private get r(): PublicClient { if (!this.opts.reader) throw new Error("no reader (PublicClient) configured: reads are unavailable"); return this.opts.reader; }
  private chainOk?: Promise<void>;
  /** The reader, after checking once that it is connected to opts.chainId (else every read and description could come from the wrong chain). */
  private async rd(): Promise<PublicClient> {
    const r = this.r;
    this.chainOk ??= r.getChainId().then((id) => { if (id !== this.opts.chainId) throw new Error(`refused: the reader is on chain ${id} but the client is configured for chain ${this.opts.chainId}`); });
    try { await this.chainOk; } catch (e) { this.chainOk = undefined; throw e; }
    return r;
  }

  /** Terms with safe defaults: no arbiter, no admission, no reservation. The caller supplies the money terms and the content hash. */
  static terms(p: Pick<Terms, "token" | "reward" | "deadline" | "contentHash"> & Partial<Terms>): Terms {
    return { bond: 0n, reviewWindow: 86400, escalateWindow: 86400, rulingWindow: 259200, rejectBps: 0, rulingLapseBps: 0, forfeitToPosterBps: 0, silenceBps: 10000,
      arbiter: ZERO, admitter: ZERO, reservedFor: ZERO, reservedUntil: 0n, parent: ZERO32, ...p };
  }

  // ---- approvals (the market pulls reward + fee at post, and the bond at accept)
  /** Low level: approve `amount` (raw base units) of `token` to the configured market or arbiter. `cap` is the most this job can need; an amount above it is refused. Prefer approveForPost / approveForAccept, which compute the cap. */
  approveToken(token: Address, spender: Address, amount: bigint, cap: bigint): UnsignedTx {
    const ok = [this.opts.market, this.opts.arbiter].some((a) => a && a.toLowerCase() === spender.toLowerCase());
    if (!ok) throw new Error("refused: the spender must be the configured market or arbiter");
    if (amount > cap) throw new Error(`refused: amount ${amount} is above the job-sized cap ${cap}; approve only what this job needs`);
    if (amount >= 1n << 128n) throw new Error("refused: no unlimited or near-unlimited approvals (an amount of 2^128 or more), whatever cap is given");   // the caller supplies the cap, so the absolute ceiling must live here
    return this.tx(token, ERC20_APPROVE, "approve", [spender, amount], `Allow ${spender} to move ${amount} raw base units (no decimals applied) of token ${token}`);
  }
  /** Approve exactly reward + fee for posting (the fee rate is read from the market; needs a reader). */
  async approveForPost(token: Address, reward: bigint): Promise<UnsignedTx> {
    const bps = BigInt((await (await this.rd()).readContract({ address: this.opts.market, abi: tokyoWorkAbi, functionName: "feeBps" })) as number);
    const need = reward + (reward * bps) / 10_000n;
    const tx = this.approveToken(token, this.opts.market, need, need);
    return { ...tx, description: `${tx.description}; covers reward ${reward} + fee ${need - reward} for posting a job` };
  }
  /** Approve exactly the bond of an Open job, in that job's own token (needs a reader). */
  async approveForAccept(id: Hex): Promise<UnsignedTx> {
    const { t } = await this.openJob(id, {});   // refuses a job that is not Open: no standing allowance for a settled or taken job
    const tx = this.approveToken(t.token, this.opts.market, t.bond, t.bond);
    return { ...tx, description: `${tx.description}; covers the bond of job ${id}` };
  }

  // ---- the lifecycle
  /** A non-zero `t.parent` is routed to postSub (the market's post() reverts for a parent; only the parent's worker may call postSub). */
  post(t: Terms) {
    const d = `on market ${this.opts.market} (chain ${this.opts.chainId}): ${describeTerms(t)}`;
    return t.parent !== ZERO32 ? this.m("postSub", [t.parent, t], `Post a helper job under parent ${t.parent} ${d}`) : this.m("post", [t], `Post a job ${d}`);
  }
  accept(id: Hex, agentId = 0n) { return this.m("accept", [id, agentId], `Accept job ${id}`); }
  /** Reads the live job and refuses unless it is Open, its bond is within `maxBond`, its terms hash equals `expectedTermsHash` and its admitter equals `admitter` (each only when given). */
  private async openJob(id: Hex, o: { maxBond?: bigint; expectedTermsHash?: Hex; admitter?: Address }) {
    const j = (await this.getJob(id)) as any; const t = j.terms as Terms; const status = STATUS[j.status as number];
    if (status !== "Open") throw new Error(`refused: job ${id} is ${status}, not Open`);
    if (o.maxBond !== undefined && t.bond > o.maxBond) throw new Error(`refused: the job's bond ${t.bond} exceeds maxBond ${o.maxBond}`);
    if (o.expectedTermsHash !== undefined && termsHashOf(t).toLowerCase() !== o.expectedTermsHash.toLowerCase()) throw new Error(`refused: the job's terms hash ${termsHashOf(t)} differs from the expected ${o.expectedTermsHash}`);
    if (o.admitter !== undefined && t.admitter.toLowerCase() !== o.admitter.toLowerCase()) throw new Error(`refused: the job's admitter ${t.admitter} differs from the given ${o.admitter}`);
    return { j, t, status, desc: `status=${status} market=${this.opts.market} chainId=${this.opts.chainId} poster=${j.poster} ${describeTerms(t)}` };
  }
  /** Reads the live job first (needs a reader). Refuses a non-Open job, a bond above `maxBond`, or terms whose hash differs from `expectedTermsHash`. Always binds the reward (acceptAt with max(minReward, live reward)). */
  async acceptDescribed(id: Hex, agentId = 0n, o: { minReward?: bigint; maxBond?: bigint; expectedTermsHash?: Hex } = {}): Promise<UnsignedTx> {
    const { t, desc } = await this.openJob(id, o);
    const floor = o.minReward !== undefined && o.minReward > t.reward ? o.minReward : t.reward;
    return this.m("acceptAt", [id, agentId, floor], `Accept job ${id} agentId=${agentId} only if the reward is at least ${floor} (${desc})`);
  }
  /** Only for a job whose terms name an admitter: submits the admitter's signed voucher. */
  acceptWithAdmission(id: Hex, agentId: bigint, voucherDeadline: bigint, signature: Hex) { return this.m("acceptWithAdmission", [id, agentId, voucherDeadline, signature], `Accept job ${id} with an admission voucher signed by the job's admitter (voucher valid until ${voucherDeadline})`); }
  /** Like acceptWithAdmission, but reads the live job first (needs a reader): refuses a non-Open job, a bond above maxBond, a terms-hash mismatch, or an admitter that differs from `admitter`; prints the terms. */
  async acceptWithAdmissionDescribed(id: Hex, agentId: bigint, voucherDeadline: bigint, signature: Hex, o: { maxBond?: bigint; expectedTermsHash?: Hex; admitter?: Address } = {}): Promise<UnsignedTx> {
    const { desc } = await this.openJob(id, o);
    const tx = this.acceptWithAdmission(id, agentId, voucherDeadline, signature);
    return { ...tx, description: `${tx.description} agentId=${agentId} (${desc})` };
  }
  /** EIP-712 typed data for an admission voucher, derived from the ON-CHAIN job (reward and terms hash are never caller-supplied). Needs a reader; refuses as acceptWithAdmissionDescribed does. `description` prints the terms; it is not part of the signed message. */
  async admissionTypedData(id: Hex, worker: Address, agentId: bigint, voucherDeadline: bigint, o: { maxBond?: bigint; expectedTermsHash?: Hex; admitter?: Address } = {}) {
    const { t, desc } = await this.openJob(id, o);
    return {
      description: `Admission voucher for job ${id} worker=${worker} agentId=${agentId} valid until ${voucherDeadline} (${desc})`,
      domain: { name: "TokyoWork", version: "1", chainId: this.opts.chainId, verifyingContract: this.opts.market },
      types: { Accept: [{ name: "id", type: "bytes32" }, { name: "worker", type: "address" }, { name: "agentId", type: "uint256" }, { name: "deadline", type: "uint64" }, { name: "reward", type: "uint256" }, { name: "termsHash", type: "bytes32" }] },
      primaryType: "Accept" as const,
      message: { id, worker, agentId, deadline: voucherDeadline, reward: t.reward, termsHash: termsHashOf(t) },
    };
  }
  acceptAt(id: Hex, agentId: bigint, minReward: bigint) { return this.m("acceptAt", [id, agentId, minReward], `Accept job ${id} only if the reward is at least ${minReward}`); }
  deliver(id: Hex, deliverable: Hex) { return this.m("deliver", [id, deliverable], `Deliver work (hash ${deliverable}) for ${id}`); }
  approve(id: Hex) { return this.m("approve", [id], `Approve and pay job ${id}`); }
  /** Reads the live job first (needs a reader). Refuses unless it is Delivered, and prints the deliverable hash being paid for. */
  async approveDescribed(id: Hex): Promise<UnsignedTx> {
    const j = (await this.getJob(id)) as any; const t = j.terms as Terms; const status = STATUS[j.status as number];
    if (status !== "Delivered") throw new Error(`refused: job ${id} is ${status}, not Delivered`);
    return this.m("approve", [id], `Approve and pay job ${id} status=${status} market=${this.opts.market} chainId=${this.opts.chainId} poster=${j.poster} worker=${j.worker} deliverable=${j.deliverable} ${describeTerms(t)}`);
  }
  reject(id: Hex, reasonHash: Hex) { return this.m("reject", [id, reasonHash], `Reject job ${id} (reason hash ${reasonHash})`); }
  dispute(id: Hex) { return this.m("dispute", [id], `Dispute the rejection of ${id}`); }
  cancel(id: Hex) { return this.m("cancel", [id], `Cancel open job ${id}`); }
  /** The exits anyone can call once their time has come. */
  claimAfterSilence(id: Hex) { return this.m("claimAfterSilence", [id], `Pay the worker: the poster stayed silent on ${id}`); }
  settleRejection(id: Hex) { return this.m("settleRejection", [id], `Settle the standing rejection of ${id}`); }
  settleLapsedRuling(id: Hex) { return this.m("settleLapsedRuling", [id], `Settle ${id}: the arbiter did not rule in time`); }
  expire(id: Hex) { return this.m("expire", [id], `Expire ${id}: never delivered by the deadline`); }
  withdraw(token: Address, to: Address) { return this.m("withdraw", [token, to], `Withdraw credit in ${token} to ${to}`); }

  // ---- jury arbiter (separate contract)
  bond(amount: bigint) { return this.a("bond", [amount], `Bond ${amount} to be a juror`); }
  openCase(id: Hex) { return this.a("openCase", [id], `Open an arbitration case for ${id}`); }
  startDraw(id: Hex) { return this.a("startDraw", [id], `Ask the random source to draw the panel for ${id}`); }
  startWeakDraw(id: Hex) { return this.a("startWeakDraw", [id], `WEAKER fallback: start a block-hash draw for ${id}`); }
  pinWeakDraw(id: Hex) { return this.a("pinWeakDraw", [id], `WEAKER fallback: finish the block-hash draw for ${id}`); }
  commit(id: Hex, commitment: Hex) { return this.a("commit", [id, commitment], `Commit a hidden vote on ${id}`); }
  reveal(id: Hex, workerBps: number, salt: Hex) { return this.a("reveal", [id, workerBps, salt], `Reveal the vote ${workerBps} bps on ${id}`); }
  settleRound(id: Hex) { return this.a("settleRound", [id], `Settle the voting round for ${id}`); }
  appeal(id: Hex) { return this.a("appeal", [id], `Appeal the panel's result on ${id} (costs the appeal bond)`); }
  finalize(id: Hex) { return this.a("finalize", [id], `Apply the final ruling to ${id}`); }

  /** The hash a juror commits to. Matches JuryArbiter.commitmentOf byte for byte (tested). Keep the salt secret until reveal. */
  commitmentOf(id: Hex, round: number, juror: Address, workerBps: number, salt: Hex): Hex {
    if (!this.opts.arbiter) throw new Error("no arbiter address configured");
    const tag = keccak256(new TextEncoder().encode("TokyoJury.vote.v1") as any);
    return keccak256(encodeAbiParameters(parseAbiParameters("bytes32, address, bytes32, uint8, address, uint16, bytes32"), [tag, this.opts.arbiter, id, round, juror, workerBps, salt]));
  }

  // ---- reads (need a reader)
  async nextId(poster: Address): Promise<Hex> { return (await (await this.rd()).readContract({ address: this.opts.market, abi: tokyoWorkAbi, functionName: "nextId", args: [poster] })) as Hex; }
  async statusOf(id: Hex): Promise<(typeof STATUS)[number]> { const s = (await (await this.rd()).readContract({ address: this.opts.market, abi: tokyoWorkAbi, functionName: "statusOf", args: [id] })) as number; return STATUS[s]!; }
  async getJob(id: Hex) { return (await this.rd()).readContract({ address: this.opts.market, abi: tokyoWorkAbi, functionName: "getJob", args: [id] }); }
  async nextTimeout(id: Hex) { const [at, selector] = (await (await this.rd()).readContract({ address: this.opts.market, abi: tokyoWorkAbi, functionName: "nextTimeout", args: [id] })) as [bigint, Hex]; return { at, selector }; }
  async claimable(token: Address, who: Address) { return (await (await this.rd()).readContract({ address: this.opts.market, abi: tokyoWorkAbi, functionName: "claimable", args: [token, who] })) as bigint; }
  async workerBpsOf(id: Hex) { return Number(await (await this.rd()).readContract({ address: this.opts.market, abi: tokyoWorkAbi, functionName: "workerBpsOf", args: [id] })); }
}

const METADATA_SET = { type: "event", name: "MetadataSet", inputs: [
  { name: "agentId", type: "uint256", indexed: true }, { name: "indexedMetadataKey", type: "string", indexed: true },
  { name: "metadataKey", type: "string", indexed: false }, { name: "metadataValue", type: "bytes", indexed: false }] } as const;

/** The history of the ERC-8004 record `agent-binding` of one agent, read from the identity registry's `MetadataSet` events. An erased record and a record that never existed look the same on chain, so this is the check that tells them apart:
 *  `suspicious` is true when the record once named another contract than `singleton` (a clean 20-byte address) and is empty or gone now, that is, when the owner of the ERC-8004 token may have erased a binding that the agent still has elsewhere.
 *  Off chain and complete from `fromBlock` (default: the beginning); the control contract's `observe(agentId)` is the on-chain latch for the same case. */
export async function bindingRecordHistory(reader: PublicClient, identity: Address, agentId: bigint, singleton: Address, fromBlock: bigint = 0n) {
  const logs = (await reader.getLogs({ address: identity, event: METADATA_SET, args: { agentId }, fromBlock, toBlock: "latest" } as any)) as any[];
  const values = logs.filter((l) => l.args?.metadataKey === "agent-binding")
    .sort((a, b) => Number(a.blockNumber - b.blockNumber) || Number(a.logIndex - b.logIndex))
    .map((l) => ({ block: l.blockNumber as bigint, value: (l.args.metadataValue as Hex).toLowerCase() as Hex }));
  const namesOther = (v: Hex) => v.length === 42 && v !== ("0x" + "00".repeat(20)) && v !== singleton.toLowerCase();
  const everNamedOther = values.some((x) => namesOther(x.value));
  const last = values.length ? values[values.length - 1].value : ("0x" as Hex);
  return { values, everNamedOther, current: last, suspicious: everNamedOther && !namesOther(last) };
}
