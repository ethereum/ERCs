"use strict";
// Swarm Meeting Protocol: reference code in JavaScript. No dependencies beyond Node.js.
// Part 1 signs and checks NIP-01 events, part 2 computes roots, part 3 computes a Reading.
// The Python file beside this one was written from the text of the ERC and shares no code with it.

const { createHash, randomBytes } = require("node:crypto");

const KIND = { NOTICE: 9910, SCOPE: 9911, RECORD: 9912, MINUTES: 9913, RESPONSE: 9914, STATEMENT: 1111 };
const VERSION = "1";
const isId = (s) => typeof s === "string" && /^[0-9a-f]{64}$/.test(s); // identifiers, keys and hashes
const isSig = (s) => typeof s === "string" && /^[0-9a-f]{128}$/.test(s);
const SEALED = "sealed-first-round/1";
const SUPPORTED_EXTENSIONS = [SEALED];

const sha256 = (...parts) => { const h = createHash("sha256"); for (const p of parts) h.update(p); return h.digest(); };
const hex = (b) => Buffer.from(b).toString("hex");
const unhex = (s) => Buffer.from(s, "hex");

// ---------------------------------------------------------------- 1. events

const P = 2n ** 256n - 2n ** 32n - 977n;
const N = 0xfffffffffffffffffffffffffffffffebaaedce6af48a03bbfd25e8cd0364141n;
const G = [0x79be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798n,
  0x483ada7726a3c4655da4fbfc0e1108a8fd17b448a68554199c47d08ffb10d4b8n, 1n];

const mod = (a, m) => { const r = a % m; return r < 0n ? r + m : r; };
function power(b, e, m) { let r = 1n; b = mod(b, m); while (e > 0n) { if (e & 1n) r = (r * b) % m; b = (b * b) % m; e >>= 1n; } return r; }

// Jacobian coordinates [X, Y, Z]; null is the point at infinity.
function double(p) {
  if (!p || p[1] === 0n) return null;
  const [x, y, z] = p, yy = (y * y) % P, s = (4n * x * yy) % P, m = (3n * x * x) % P;
  const x3 = mod(m * m - 2n * s, P);
  return [x3, mod(m * (s - x3) - 8n * yy * yy, P), (2n * y * z) % P];
}
function add(p, q) {
  if (!p) return q;
  if (!q) return p;
  const z1 = (p[2] * p[2]) % P, z2 = (q[2] * q[2]) % P;
  const u1 = (p[0] * z2) % P, u2 = (q[0] * z1) % P;
  const s1 = (p[1] * z2 * q[2]) % P, s2 = (q[1] * z1 * p[2]) % P;
  if (u1 === u2) return s1 === s2 ? double(p) : null;
  const h = mod(u2 - u1, P), r = mod(s2 - s1, P), hh = (h * h) % P, hhh = (h * hh) % P, v = (u1 * hh) % P;
  const x3 = mod(r * r - hhh - 2n * v, P);
  return [x3, mod(r * (v - x3) - s1 * hhh, P), (h * p[2] * q[2]) % P];
}
function multiply(p, k) { let r = null; for (let i = k.toString(2), j = 0; j < i.length; j++) { r = double(r); if (i[j] === "1") r = add(r, p); } return r; }
function affine(p) { const zi = power(p[2], P - 2n, P), z2 = (zi * zi) % P; return [(p[0] * z2) % P, (p[1] * z2 * zi) % P]; }
function liftX(x) {
  if (x >= P) return null;
  const c = (x * x * x + 7n) % P, y = power(c, (P + 1n) / 4n, P);
  if ((y * y) % P !== c) return null;
  return [x, y & 1n ? P - y : y, 1n];
}
const big = (b) => BigInt("0x" + (hex(b) || "0"));
const bytes32 = (n) => unhex(n.toString(16).padStart(64, "0"));
const tagged = (tag, ...parts) => { const t = sha256(Buffer.from(tag)); return sha256(t, t, ...parts); };

/** BIP-340 verification. publicKey and message are 32 bytes, signature is 64 bytes. */
function verifySchnorr(publicKey, message, signature) {
  const p = liftX(big(publicKey)), r = big(signature.subarray(0, 32)), s = big(signature.subarray(32, 64));
  if (!p || r >= P || s >= N) return false;
  const e = mod(big(tagged("BIP0340/challenge", signature.subarray(0, 32), publicKey, message)), N);
  const q = add(multiply(G, s), multiply(p, mod(N - e, N)));
  if (!q) return false;
  const [x, y] = affine(q);
  return (y & 1n) === 0n && x === r;
}

function publicKeyOf(secret) { return hex(bytes32(affine(multiply(G, big(unhex(secret))))[0])); }

/** BIP-340 signing. Pass aux = 32 zero bytes for reproducible vectors. */
function signSchnorr(secret, message, aux = randomBytes(32)) {
  const d0 = big(unhex(secret)), pub = affine(multiply(G, d0)), d = pub[1] & 1n ? N - d0 : d0, px = bytes32(pub[0]);
  const t = bytes32(d ^ big(tagged("BIP0340/aux", aux)));
  const k0 = mod(big(tagged("BIP0340/nonce", t, px, message)), N);
  if (k0 === 0n) throw new Error("zero nonce");
  const R = affine(multiply(G, k0)), k = R[1] & 1n ? N - k0 : k0, rx = bytes32(R[0]);
  const e = mod(big(tagged("BIP0340/challenge", rx, px, message)), N);
  return Buffer.concat([rx, bytes32(mod(k + e * d, N))]);
}

// Section 3.1. The characters this ERC allows are those for which every JSON encoder produces the NIP-01 bytes.
function cleanString(s) {
  if (typeof s !== "string") return false;
  for (let i = 0; i < s.length; i++) {
    const c = s.charCodeAt(i);
    if (c < 0x20 && ![8, 9, 10, 12, 13].includes(c)) return false;
    if (c >= 0xd800 && c <= 0xdfff) {
      const d = s.charCodeAt(i + 1);
      if (c > 0xdbff || !(d >= 0xdc00 && d <= 0xdfff)) return false;
      i++;
    }
  }
  return true;
}
const isInt = (n, max) => Number.isSafeInteger(n) && n >= 0 && n <= max;

function serialize(e) { return JSON.stringify([0, e.pubkey, e.created_at, e.kind, e.tags, e.content]); }
function eventId(e) { return hex(sha256(Buffer.from(serialize(e), "utf8"))); }

/** Section 3.1: is e a complete event with the right identifier and signature? */
function isValidEvent(e) {
  if (!e || typeof e !== "object" || Array.isArray(e)) return false;
  if (!isId(e.id) || !isId(e.pubkey) || !isSig(e.sig)) return false;
  if (!isInt(e.created_at, Number.MAX_SAFE_INTEGER) || !isInt(e.kind, 65535) || !cleanString(e.content)) return false;
  if (!Array.isArray(e.tags) || !e.tags.every((t) => Array.isArray(t) && t.length > 0 && t.every(cleanString))) return false;
  return eventId(e) === e.id && verifySchnorr(unhex(e.pubkey), unhex(e.id), unhex(e.sig));
}

function signEvent(draft, secret, aux) {
  const e = { pubkey: publicKeyOf(secret), created_at: draft.created_at, kind: draft.kind, tags: draft.tags, content: draft.content || "" };
  const id = eventId(e);
  return { id, ...e, sig: hex(signSchnorr(secret, unhex(id), aux)) };
}

// ----------------------------------------------------------------- 2. roots

/** Merkle tree hash of RFC 9162, section 2.1.1, over the given leaves. */
function treeHash(leaves) {
  if (leaves.length === 0) return sha256(Buffer.alloc(0));
  if (leaves.length === 1) return sha256(Buffer.from([0]), leaves[0]);
  let k = 1;
  while (k * 2 < leaves.length) k *= 2;
  return sha256(Buffer.from([1]), treeHash(leaves.slice(0, k)), treeHash(leaves.slice(k)));
}
/** Inclusion proof of RFC 9162, section 2.1.3. */
function inclusionProof(leaves, index) {
  if (leaves.length <= 1) return [];
  let k = 1;
  while (k * 2 < leaves.length) k *= 2;
  return index < k ? [...inclusionProof(leaves.slice(0, k), index), hex(treeHash(leaves.slice(k)))]
    : [...inclusionProof(leaves.slice(k), index - k), hex(treeHash(leaves.slice(0, k)))];
}
const contentLeaves = (ids) => ids.map(unhex);
const evidenceLeaves = (events) => events.map((e) => Buffer.concat([unhex(e.id), unhex(e.sig)]));
const contentRoot = (ids) => hex(treeHash(contentLeaves(ids)));
const evidenceRoot = (events) => hex(treeHash(evidenceLeaves(events)));

/** The canonical form of RFC 8785. Throws for values that have none and for more than 16 nested levels (section 9.1). */
function canonical(v, level = 1) {
  if (typeof v === "string" ? !v.isWellFormed() : typeof v === "number" ? !Number.isFinite(v) : v === undefined) throw new Error("no canonical form");
  if (v === null || typeof v !== "object") return JSON.stringify(v);
  if (level > 16) throw new Error("nested too deeply");
  if (Array.isArray(v)) return "[" + v.map((x) => canonical(x, level + 1)).join(",") + "]";
  return "{" + Object.keys(v).sort().map((k) => canonical(k) + ":" + canonical(v[k], level + 1)).join(",") + "}";
}
const methodIdOf = (descriptor) => hex(sha256(Buffer.from(canonical(descriptor), "utf8")));

// --------------------------------------------------------------- 3. Reading

const byName = (e, name) => e.tags.filter((t) => t[0] === name);
const one = (e, name) => { const t = byName(e, name); return t.length === 1 ? t[0] : null; };
const values = (e, name) => byName(e, name).map((t) => t[1]).filter(isId);
const decimal = (s) => (typeof s === "string" && /^(0|[1-9][0-9]{0,15})$/.test(s) && Number.isSafeInteger(Number(s)) ? Number(s) : null);
const sorted = (it) => [...new Set(it)].sort();
const act = (e) => { const t = byName(e, "act"); return t.length ? t[0][1] : "statement"; };
const isItem = (e) => e.kind === KIND.STATEMENT && ["proposal", "amendment", "action"].includes(act(e));
const isContribution = (e) => e.kind === KIND.STATEMENT || e.kind === KIND.SCOPE || (e.kind === KIND.RESPONSE && answersOf(e).some((a) => a.type === "stance" || a.type === "undertake"));

const POSITIONS = ["support", "no-objection", "oppose", "abstain"];
const ENTRY_TYPES = ["point", "question", "evidence", "proposal", "objection", "agreement", "disagreement", "open", "action", "note"];

/** Parses JSON of at most 16 nested levels (section 9.1); undefined if it is something else. */
function parseJson(text) {
  let depth = 0, inString = false;
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (inString) { if (c === "\\") i++; else if (c === '"') inString = false; }
    else if (c === '"') inString = true;
    else if (c === "[" || c === "{") { if (++depth > 16) return undefined; }
    else if (c === "]" || c === "}") depth--;
  }
  try { return JSON.parse(text); } catch { return undefined; }
}

/** The answers of a Response (section 7.1). */
function answersOf(e) {
  const out = [];
  for (const t of e.tags) {
    const [type, target, value, scope = "", record = ""] = t;
    if (!isId(target)) continue;
    if ((type === "record" || type === "minutes") && t.length === 3 && ["confirm", "dispute"].includes(value)) out.push({ type, target, value });
    if (type === "undertake" && t.length === 3 && ["accept", "release"].includes(value)) out.push({ type, target, value });
    if (type === "stance" && [...POSITIONS, "withdraw"].includes(value)
      && (t.length === 3 || (t.length === 4 && isId(scope)) || (t.length === 5 && (scope === "" || isId(scope)) && isId(record)))) {
      out.push({ type, target, value, scope, record });
    }
  }
  return out;
}

/** The content of Minutes, or null if it does not follow section 6. */
function minutesOf(e) {
  const d = parseJson(e.content);
  const isObject = (x) => Boolean(x) && typeof x === "object" && !Array.isArray(x);
  if (!isObject(d) || typeof d.summary !== "string" || !Array.isArray(d.entries)) return null;
  return d.entries.every((x) => isObject(x) && ENTRY_TYPES.includes(x.type) && typeof x.text === "string" && Array.isArray(x.refs) && x.refs.every(isId)) ? d : null;
}

/** The list of a Record (section 5): undefined if it is external and not at hand, null if it is malformed. */
function listOf(e, blobs) {
  const m = one(e, "manifest");
  const text = m ? (Object.hasOwn(blobs, m[1]) ? blobs[m[1]] : undefined) : e.content;
  if (m && (typeof text !== "string" || !text.isWellFormed() || hex(sha256(Buffer.from(text, "utf8"))) !== m[1])) return undefined;
  const ids = parseJson(text);
  return Array.isArray(ids) && ids.every(isId) && ids.every((x, i) => i === 0 || ids[i - 1] < x) ? ids : null;
}

/** Section 3.4: "foreign", "malformed" or "ok". */
function classify(e, meeting, blobs) {
  const count = (name) => byName(e, name).length;
  const some = (name) => byName(e, name).some((t) => t[1]);
  const distinctKeys = (name) => { const v = byName(e, name).map((t) => t[1]); return v.every(isId) && new Set(v).size === v.length; };
  const verdict = (ok) => (ok ? "ok" : "malformed");
  const time = (name) => decimal((one(e, name) || [])[1]);
  if (e.id === meeting) {
    const m = e.tags[0] || [];
    return verdict(e.kind === KIND.NOTICE && m.length === 3 && m[0] === "swarm-meeting" && m[1] === VERSION && isId(m[2])
      && one(e, "title") && some("title") && some("t") && some("relay") && time("closes") !== null && time("closes") > e.created_at
      && (count("min") === 0 || (time("min") !== null && time("min") >= 2)));
  }
  if (e.kind === KIND.NOTICE || !Object.values(KIND).includes(e.kind) || !byName(e, "E").some((t) => t[1] === meeting)) return "foreign";
  if (count("E") !== 1) return "malformed";
  if (e.kind === KIND.STATEMENT) {
    const amends = act(e) === "amendment" ? count("amends") === 1 && values(e, "amends").length === 1 : count("amends") === 0;
    return verdict(count("K") === 1 && one(e, "K")[1] === String(KIND.NOTICE) && count("act") <= 1 && amends);
  }
  const m = e.tags[0];
  if (m.length !== 2 || m[0] !== "swarm-meeting" || m[1] !== VERSION) return "malformed";
  if (e.kind === KIND.SCOPE) {
    return verdict(one(e, "item") && isId(one(e, "item")[1]) && one(e, "rule") && some("rule") && time("closes") !== null && count("seat") > 0
      && distinctKeys("seat") && distinctKeys("witness") && (count("round") === 0 || (count("round") === 1 && some("round")))
      && (count("evidence") === 0 || (count("evidence") === 1 && isId(one(e, "evidence")[1]))));
  }
  if (e.kind === KIND.RECORD) {
    const r = one(e, "roots");
    if (!r || r.length !== 4 || !isId(r[1]) || !isId(r[2]) || decimal(r[3]) === null) return "malformed";
    if (count("cutoff") > 1 || (count("cutoff") === 1 && time("cutoff") === null)) return "malformed";
    if (count("manifest") > 1 || (count("manifest") === 1 && !(isId(one(e, "manifest")[1]) && e.content === ""))) return "malformed";
    const ids = listOf(e, blobs);
    return verdict(ids !== null && (ids === undefined || (ids.length === decimal(r[3]) && ids.includes(meeting))));
  }
  if (e.kind === KIND.MINUTES) return verdict(one(e, "record") && isId(one(e, "record")[1]) && minutesOf(e));
  return verdict(answersOf(e).length > 0);
}

/** Section 3.3: the events that an event names. The last two tags belong to the sealed first round. */
const NAMING = ["prev", "item", "amends", "evidence", "record", "minutes", "previous", "undertake", "supersedes", "omits", "scope", "excluded", "closing", "commits", "commit"];
function namesOf(e) {
  const out = [];
  if (e.kind === KIND.NOTICE) return out;
  for (const t of e.tags) {
    if (NAMING.includes(t[0]) || (t[0] === "e" && e.kind === KIND.STATEMENT)) out.push(t[1]);
    else if (t[0] === "seen" || t[0] === "missing") out.push(...t.slice(1));
    else if (t[0] === "stance") out.push(t[1], t[3], t[4]);
  }
  return out.filter(isId);
}

/** Section 8: does a descriptor have the form that this version defines? */
function isValidMethod(d) {
  const count = (n) => Number.isSafeInteger(n) && n >= 1;
  const ratio = (r) => Array.isArray(r) && r.length === 2 && r.every(count) && r[0] <= r[1];
  if (!d || d.swarmMeetingMethod !== VERSION || typeof d.name !== "string" || typeof d.description !== "string") return false;
  if (!["open", "invited"].includes(d.participation) || !Array.isArray(d.rules) || !Array.isArray(d.extensions)) return false;
  if (!d.extensions.every((x) => x && typeof x.id === "string" && typeof x.required === "boolean")) return false;
  if (!["none", "convener", "anyone"].includes(d.scopes) || (d.scopes === "none") !== (d.rules.length === 0)) return false;
  if (!d.rules.every((r) => r && typeof r.id === "string" && r.id !== "" && typeof r.type === "string") || new Set(d.rules.map((r) => r.id)).size !== d.rules.length) return false;
  return d.rules.every((r) => {
    if (r.type !== "threshold") return true; // a kind of rule from a later version, see section 7.3
    const keys = r.need && typeof r.need === "object" ? Object.keys(r.need) : [];
    return keys.length === 1 && ((keys[0] === "seats" && count(r.need.seats)) || (["share", "above"].includes(keys[0]) && ratio(r.need[keys[0]])))
      && Array.isArray(r.counts) && r.counts.includes("support") && r.counts.every((c) => ["support", "no-objection"].includes(c)) && new Set(r.counts).size === r.counts.length
      && (r.blockedBy === null || count(r.blockedBy)) && ["claimed", "witnessed", "anchored"].includes(r.cutoff)
      && typeof r.revisable === "boolean" && (!r.revisable || r.cutoff === "witnessed");
  });
}

/** Number of seats that meets a rule's need. */
function needOf(need, seats) {
  if (need.seats) return need.seats;
  const [a, b] = (need.share || need.above).map(BigInt), n = BigInt(seats);
  return Number(need.share ? (a * n + b - 1n) / b : (a * n) / b + 1n);
}

/** Groups keys by the current value of their answers about one thing (section 7.2). */
function group(answers) {
  const out = {};
  for (const by of sorted(answers.map((a) => a.by))) {
    const left = unreplaced(answers.filter((a) => a.by === by)), value = sorted(left.map((a) => a.value));
    const v = value.length > 1 ? "conflict" : value[0];
    (out[v] = out[v] || []).push(by);
  }
  return out;
}
const unreplaced = (list) => list.filter((a) => !list.some((b) => b.id !== a.id && b.supersedes.includes(a.id)));

/**
 * Computes a Reading (section 9).
 *   meeting  meeting identifier
 *   events   events in any order, with any repetition
 *   asOf     unix time for which the Reading is made
 *   method   method descriptor, or null
 *   blobs    external lists, as text, by their SHA-256
 *   anchors  [{ evidenceRoot, time }]: evidence roots known to have existed at a time
 */
function read({ meeting, events, asOf, method = null, blobs = {}, anchors = [] }) {
  // Valid events, one per identifier, with the smallest signature.
  const held = new Map();
  for (const e of events) if ((!held.has(e && e.id) || e.sig < held.get(e.id).sig) && isValidEvent(e)) held.set(e.id, e);

  const verdicts = [...held.values()].map((e) => [e, classify(e, meeting, blobs)]);
  const malformed = sorted(verdicts.filter(([, v]) => v === "malformed").map(([e]) => e.id));
  const wellFormed = verdicts.filter(([, v]) => v === "ok").map(([e]) => e);
  const notice = wellFormed.find((e) => e.id === meeting) || null;
  const convener = notice && notice.pubkey;

  let methodId = null;
  try { methodId = methodIdOf(method); } catch { /* a descriptor without a canonical form has no identifier */ }
  const atHand = Boolean(notice && method) && methodId === notice.tags[0][2], usable = atHand && isValidMethod(method);

  // Who takes part (section 4.3).
  let admitted = wellFormed;
  if (usable && method.participation === "invited") {
    const invited = new Set([convener, ...byName(notice, "p").filter((t) => t[3] === "invited").map((t) => t[1])]);
    const named = (tag) => new Set(wellFormed.filter((e) => e.kind === KIND.SCOPE && invited.has(e.pubkey)).flatMap((e) => values(e, tag)));
    const seated = named("seat"), witnesses = named("witness");
    admitted = wellFormed.filter((e) => invited.has(e.pubkey) || (e.kind === KIND.RESPONSE && seated.has(e.pubkey)) || (e.kind === KIND.RECORD && witnesses.has(e.pubkey)));
  }
  const notAdmitted = sorted(wellFormed.filter((e) => !admitted.includes(e)).map((e) => e.id));
  const event = new Map(admitted.map((e) => [e.id, e]));
  const of = (kind) => admitted.filter((e) => e.kind === kind).sort((a, b) => (a.id < b.id ? -1 : 1));
  const statements = of(KIND.STATEMENT), records = of(KIND.RECORD), responses = of(KIND.RESPONSE);
  const speakers = sorted([...admitted.filter(isContribution).map((e) => e.pubkey), ...(notice ? [convener] : [])]);
  const gaps = sorted(admitted.flatMap(namesOf).filter((i) => !held.has(i)));

  // How the meeting formed (section 4.5).
  let forming = "undeterminable";
  if (notice) {
    const min = one(notice, "min") ? decimal(one(notice, "min")[1]) : 2;
    if (speakers.length >= min) forming = "held";
    else if (gaps.length === 0) forming = asOf > decimal(one(notice, "closes")[1]) ? "lapsed" : "convening";
  }

  function leadsBack(e) { // identifiers of all events that e leads back to (section 3.3)
    const found = new Set(), todo = [e];
    while (todo.length) for (const i of namesOf(todo.pop())) if (!found.has(i)) { found.add(i); if (event.has(i)) todo.push(event.get(i)); }
    return found;
  }
  const trail = new Map();
  const back = (e) => { if (!trail.has(e.id)) trail.set(e.id, leadsBack(e)); return trail.get(e.id); };

  const answers = responses.flatMap((e) => answersOf(e).map((a) => ({ ...a, id: e.id, by: e.pubkey, at: e.created_at, supersedes: values(e, "supersedes") })));
  const about = (type, target) => answers.filter((a) => a.type === type && a.target === target);

  // Items (section 7.2).
  const items = {};
  for (const id of sorted([...statements.filter(isItem).map((e) => e.id), ...answers.filter((a) => a.type === "stance" || a.type === "undertake").map((a) => a.target)])) {
    const e = event.has(id) && isItem(event.get(id)) ? event.get(id) : null;
    const open = about("stance", id).filter((a) => a.scope === ""), conditional = {};
    for (const r of sorted(open.map((a) => a.record).filter(Boolean))) conditional[r] = group(open.filter((a) => a.record === r));
    items[id] = {
      text: e ? "at-hand" : held.has(id) ? "not-an-item" : "unavailable",
      act: e && act(e), author: e && e.pubkey, amends: e && act(e) === "amendment" ? one(e, "amends")[1] : null,
      positions: group(open.filter((a) => a.record === "")), conditional,
      objections: statements.filter((c) => act(c) === "objection" && byName(c, "e").some((t) => t[1] === id)).map((c) => c.id),
      undertakings: group(about("undertake", id)),
    };
  }

  // Records (section 5.2).
  const lists = new Map(records.map((r) => [r.id, listOf(r, blobs)])), recordsOut = {};
  for (const r of records) {
    const list = lists.get(r.id), [, contentRootStated, evidenceRootStated, count] = one(r, "roots");
    const out = { author: r.pubkey, previous: sorted(values(r, "previous")), listed: decimal(count), contentRoot: "unknown", evidenceRoot: "unknown",
      unavailable: null, undeclared: null, leftOut: null, knownWhenConfirmed: null, answers: group(about("record", r.id)) };
    if (list) {
      const accounted = new Set([...list, ...byName(r, "missing").flatMap((t) => t.slice(1)), ...values(r, "excluded"), ...values(r, "previous")]);
      out.contentRoot = contentRoot(list) === contentRootStated ? "match" : "mismatch";
      out.unavailable = list.filter((i) => !held.has(i));
      if (out.unavailable.length === 0) out.evidenceRoot = evidenceRoot(list.map((i) => held.get(i))) === evidenceRootStated ? "match" : "differs";
      out.undeclared = sorted([r, ...list.filter((i) => event.has(i)).map((i) => event.get(i))].flatMap(namesOf).filter((i) => !accounted.has(i)));
      out.leftOut = sorted(admitted.filter((e) => isContribution(e) && !accounted.has(e.id) && !back(e).has(r.id)).map((e) => e.id));
      const known = new Set(unreplaced(about("record", r.id)).filter((a) => a.value === "confirm").flatMap((a) => [...back(event.get(a.id))]));
      out.knownWhenConfirmed = out.leftOut.filter((i) => known.has(i));
    }
    recordsOut[r.id] = out;
  }

  // Minutes (section 6).
  const minutesOut = {};
  for (const m of of(KIND.MINUTES)) {
    const record = one(m, "record")[1], list = lists.get(record), entries = minutesOf(m).entries;
    const out = { author: m.pubkey, previous: sorted(values(m, "previous")), record, unsourced: null, unmentioned: null, answers: group(about("minutes", m.id)) };
    if (list) {
      const inList = new Set(list), cited = new Set(entries.flatMap((x) => x.refs));
      out.unsourced = entries.flatMap((x, i) => ((x.refs.length === 0 && x.type !== "note") || x.refs.some((id) => !inList.has(id)) ? [i] : []));
      out.unmentioned = list.filter((i) => event.has(i) && event.get(i).kind === KIND.STATEMENT && act(event.get(i)) === "objection" && !cited.has(i));
    }
    minutesOut[m.id] = out;
  }

  // Scopes (sections 7.3 to 7.5).
  const required = (tags) => tags.filter((t) => t[0] === "ext" && t[2] === "required").map((t) => t[1]);
  const unsupported = sorted([...(notice ? required(notice.tags) : []), ...(usable ? method.extensions.filter((x) => x.required).map((x) => x.id) : [])]
    .filter((x) => !SUPPORTED_EXTENSIONS.includes(x)));
  const scopesOut = {};
  for (const s of of(KIND.SCOPE)) {
    const item = one(s, "item")[1], closes = decimal(one(s, "closes")[1]), closed = asOf > closes, evidence = one(s, "evidence") ? one(s, "evidence")[1] : null;
    const seats = sorted(values(s, "seat")), witnesses = values(s, "witness");
    const rule = usable ? method.rules.find((r) => r.id === one(s, "rule")[1]) : null;
    const out = { item, rule: one(s, "rule")[1], round: one(s, "round") ? one(s, "round")[1] : "1", evidence, closed };
    scopesOut[s.id] = out;

    const hindrance = [ // the first that applies decides
      [!usable, "undeterminable", "method"],
      [unsupported.length > 0 || required(s.tags).some((x) => !SUPPORTED_EXTENSIONS.includes(x)), "undeterminable", "extension"],
      [usable && method.scopes === "none", "void", "no-scopes"],
      [!rule, "void", "rule"],
      [rule && rule.type !== "threshold", "undeterminable", "rule"],
      [usable && method.scopes === "convener" && s.pubkey !== convener, "void", "opener"],
      [rule && rule.type === "threshold" && needOf(rule.need, seats.length) > seats.length, "void", "need"],
      [rule && rule.cutoff === "witnessed" && witnesses.length === 0, "void", "witness"],
      [!held.has(item), "undeterminable", "item"],
      [!(event.has(item) && isItem(event.get(item))), "void", "item"],
    ].find(([applies]) => applies);
    if (hindrance) { [, out.result, out.why] = hindrance; continue; }

    // Section 7.4.
    const closing = records.filter((r) => witnesses.includes(r.pubkey) && values(r, "closing").includes(s.id) && lists.get(r.id) && one(r, "cutoff") && decimal(one(r, "cutoff")[1]) >= closes);
    const allListed = witnesses.every((w) => closing.some((r) => r.pubkey === w));
    const anchored = records.filter((r) => recordsOut[r.id].evidenceRoot === "match" && anchors.some((a) => a.evidenceRoot === one(r, "roots")[2] && a.time <= closes));
    const inTime = {
      claimed: (a) => a.at <= closes,
      witnessed: (a) => closing.some((r) => lists.get(r.id).includes(a.id)) || (allListed ? false : null),
      anchored: (a) => anchored.some((r) => lists.get(r.id).includes(a.id)) || null,
    }[rule.cutoff];

    // Section 7.5.
    const naming = answers.filter((a) => a.type === "stance" && a.scope === s.id);
    const belongs = (a) => a.target === item && (a.record === "" || a.record === evidence);
    const positions = naming.filter(belongs), states = {};
    for (const k of seats) {
      const given = positions.filter((a) => a.by === k && (rule.revisable || a.value !== "withdraw")).map((a) => ({ ...a, inTime: inTime(a) }));
      let left = given.filter((a) => a.inTime !== false);
      if (left.length === 0) { states[k] = given.length ? "late" : "unseen"; continue; }
      if (rule.revisable) left = unreplaced(left);
      if (new Set(left.map((a) => a.value)).size > 1) states[k] = "conflict";
      else states[k] = left.some((a) => a.inTime) ? left[0].value : "untimed";
    }
    const cut = closed && rule.cutoff === "witnessed" && allListed && closing.every((r) => lists.get(r.id).every((i) => held.has(i)));
    const tally = { for: 0, against: 0, settled: 0, open: 0 };
    for (const v of Object.values(states)) {
      const isPosition = POSITIONS.includes(v) && (cut || !rule.revisable);
      if (isPosition && rule.counts.includes(v)) tally.for++;
      else if (isPosition && v === "oppose") tally.against++;
      else if (isPosition || (cut && ["late", "unseen", "withdraw"].includes(v))) tally.settled++;
      else tally.open++;
    }
    const need = needOf(rule.need, seats.length), block = rule.blockedBy || Infinity;
    if (tally.for >= need && tally.against + tally.open < block) out.result = "satisfied";
    else if (tally.for + tally.open < need || tally.against >= block) out.result = "not-satisfied";
    else out.result = closed ? "undeterminable" : "collecting";
    Object.assign(out, { need, ...tally, seats: states, withoutSeat: group(positions.filter((a) => !seats.includes(a.by))),
      notApplied: sorted(naming.filter((a) => !belongs(a)).map((a) => a.id)),
      knownToOpener: responses.filter((e) => back(s).has(e.id) && answersOf(e).some((a) => a.type === "stance" && a.target === item)).map((e) => e.id) });
    if (byName(s, "ext").some((t) => t[1] === SEALED)) out.sealed = sealedRound(s, seats, states, statements, records, lists, event);
  }

  return {
    meeting, asOf,
    notice: notice && { convener, method: notice.tags[0][2], title: one(notice, "title")[1], closes: decimal(one(notice, "closes")[1]),
      relations: sorted(byName(notice, "e").filter((t) => isId(t[1]) && t[3]).map((t) => t[1] + t[3])).map((x) => [x.slice(0, 64), x.slice(64)]) },
    method: usable ? "known" : atHand ? "invalid" : "unknown", unsupported, forming, speakers, gaps, malformed, notAdmitted,
    claims: sorted(admitted.flatMap((e) => byName(e, "as").filter((t) => t[1]).map((t) => e.pubkey + t[1]))).map((x) => [x.slice(0, 64), x.slice(64)]),
    items, scopes: scopesOut, records: recordsOut, minutes: minutesOut,
  };
}

/** Extension sealed-first-round/1: one result for each list of commitments. */
function sealedRound(s, seats, states, statements, records, lists, event) {
  const out = {};
  const ofScope = (name) => statements.filter((e) => act(e) === name && values(e, "scope").includes(s.id) && seats.includes(e.pubkey));
  const commits = ofScope("commit").filter((e) => one(e, "x") && isId(one(e, "x")[1])), reveals = ofScope("reveal");
  for (const r of records.filter((x) => values(x, "commits").includes(s.id) && lists.get(x.id))) {
    const listed = commits.filter((c) => lists.get(r.id).includes(c.id)), first = {}, rejected = [];
    for (const e of reveals.filter((x) => values(x, "commits").includes(r.id))) {
      const [value, salt] = ["value", "salt"].map((n) => (one(e, n) || [])[1]), c = event.get((one(e, "commit") || [])[1]);
      const ok = listed.includes(c) && listed.filter((x) => x.pubkey === e.pubkey).length === 1 && c.pubkey === e.pubkey && POSITIONS.includes(value) && isId(salt)
        && hex(sha256(unhex(s.id), unhex(e.pubkey), unhex(salt), Buffer.from(value))) === one(c, "x")[1];
      if (ok) first[e.pubkey] = value; else rejected.push(e.id);
    }
    const committed = sorted(listed.map((c) => c.pubkey));
    out[r.id] = {
      committed, first, rejected: sorted(rejected), undisclosed: committed.filter((k) => !(k in first)),
      unlisted: sorted(commits.filter((c) => !listed.includes(c)).map((c) => c.id)),
      both: Object.fromEntries(seats.filter((k) => k in first && POSITIONS.includes(states[k])).map((k) => [k, [first[k], states[k]]])),
    };
  }
  return out;
}

if (require.main === module) { // node swarm-meeting.cjs <bundle.json> <asOf>
  const bundle = JSON.parse(require("node:fs").readFileSync(process.argv[2], "utf8"));
  console.log(JSON.stringify(read({ ...bundle, asOf: Number(process.argv[3]) }), null, 2));
}

module.exports = { KIND, VERSION, SEALED, POSITIONS, sha256, hex, unhex, verifySchnorr, signSchnorr, publicKeyOf, serialize, eventId, isValidEvent, signEvent,
  treeHash, inclusionProof, contentLeaves, evidenceLeaves, contentRoot, evidenceRoot, canonical, methodIdOf, isValidMethod, needOf, answersOf, minutesOf, namesOf, listOf, classify, read };
