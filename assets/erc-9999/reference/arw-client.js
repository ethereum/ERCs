"use strict";
// Agent Random Walk reading client, JavaScript implementation.
//
// Reads the onchain entry of an environment, checks the descriptor document
// against it, and reads entries and places over the "https-json" transport,
// version 1. It returns normalized results whose meaning does not depend on
// the client. It holds no walker logic: it never decides where to go.
//
// Dependencies: Node.js 18 or later, nothing else.

const crypto = require("crypto");

const SELECTOR_RESOLVE = "5c23bdf5"; // resolve(bytes32)
const RESPONSE_STATUS = ["OK", "ADMISSION_REQUIRED", "NOT_FOUND", "UNAVAILABLE", "STALE_VIEW"];
const COVERAGE = ["complete", "page", "sample", "truncated"];
const VISIBILITY = ["full", "summary", "none"];
const MAX_BYTES = 1 << 20;

// ------------------------------------------------------------ references

const HEX40 = /^0x[0-9a-fA-F]{40}$/;
const HEX64 = /^0x[0-9a-fA-F]{64}$/;
const DEC = /^(0|[1-9][0-9]*)$/;

function normalizeEnv(env) {
  if (env === null || typeof env !== "object" || Array.isArray(env)) return null;
  let chainId = env.chainId;
  if (typeof chainId === "number" && Number.isSafeInteger(chainId) && chainId >= 0) chainId = String(chainId);
  if (typeof chainId !== "string" || !DEC.test(chainId)) return null;
  if (typeof env.resolver !== "string" || !HEX40.test(env.resolver)) return null;
  if (typeof env.environmentId !== "string" || !HEX64.test(env.environmentId)) return null;
  return { chainId, resolver: env.resolver.toLowerCase(), environmentId: env.environmentId.toLowerCase() };
}

function normalizePlace(ref, baseEnv) {
  if (ref === null || typeof ref !== "object" || Array.isArray(ref)) return null;
  const id = ref.localId;
  if (typeof id !== "string" || id.length === 0 || Buffer.byteLength(id, "utf8") > 256) return null;
  const env = ref.env === undefined ? baseEnv : normalizeEnv(ref.env);
  if (!env) return null;
  return { env, localId: id };
}

function envKey(env) {
  return env.chainId + ":" + env.resolver + ":" + env.environmentId;
}

function placeKey(p) {
  return envKey(p.env) + ":" + p.localId;
}

function compareKeys(a, b) {
  return Buffer.compare(Buffer.from(a, "utf8"), Buffer.from(b, "utf8"));
}

// ------------------------------------------------------------------- ABI

// Decodes the return data of resolve(bytes32):
// (uint8 status, uint64 version, bytes32 descriptorDigest, string descriptorURI)
function decodeResolve(hex) {
  if (typeof hex !== "string" || !/^0x([0-9a-fA-F]{2})*$/.test(hex)) throw new Error("not hex");
  const b = Buffer.from(hex.slice(2), "hex");
  if (b.length < 160) throw new Error("short return data");
  const word = (i) => b.subarray(i * 32, i * 32 + 32);
  const uint = (w) => BigInt("0x" + w.toString("hex"));
  const status = uint(word(0));
  const version = uint(word(1));
  if (status > 255n) throw new Error("status out of range");
  if (version > 0xffffffffffffffffn) throw new Error("version out of range");
  const offset = uint(word(3));
  if (offset !== 128n) throw new Error("unexpected string offset");
  const len = uint(word(4));
  if (len > BigInt(b.length - 160)) throw new Error("string exceeds return data");
  const raw = b.subarray(160, 160 + Number(len));
  const descriptorURI = new TextDecoder("utf-8", { fatal: true }).decode(raw);
  return {
    status: Number(status),
    version: version.toString(),
    descriptorDigest: "0x" + word(2).toString("hex"),
    descriptorURI,
  };
}

// ------------------------------------------------------------- transport

function expandPlaceTemplate(template, localId) {
  let out = "";
  for (const byte of Buffer.from(localId, "utf8")) {
    const c = String.fromCharCode(byte);
    out += /[A-Za-z0-9\-._~]/.test(c) ? c : "%" + byte.toString(16).toUpperCase().padStart(2, "0");
  }
  return template.split("{localId}").join(out);
}

function isLoopback(hostname) {
  return hostname === "127.0.0.1" || hostname === "localhost" || hostname === "[::1]" || hostname === "::1";
}

async function defaultFetch(url, opts = {}) {
  const ctl = new AbortController();
  const timer = setTimeout(() => ctl.abort(), opts.timeoutMs || 15000);
  try {
    const res = await fetch(url, {
      method: opts.method || "GET",
      headers: opts.headers || {},
      body: opts.body,
      redirect: "manual",
      signal: ctl.signal,
    });
    const bytes = Buffer.from(await res.arrayBuffer());
    return { status: res.status, bytes };
  } finally {
    clearTimeout(timer);
  }
}

class ArwClient {
  // opts.rpc                { "<chainId>": "<JSON-RPC URL>" }
  // opts.resolveFn          optional replacement for the JSON-RPC read:
  //                         async (env) => { status, version, descriptorDigest, descriptorURI }
  // opts.fetchFn            optional replacement for HTTP: async (url, opts) => { status, bytes }
  // opts.allowLoopbackHttp  accept http:// on loopback addresses (local testing)
  // opts.headersByEnv       { "<envKey>": { header: value } } sent only to that environment
  // opts.maxPages           how many pages of one list to read at most
  constructor(opts = {}) {
    this.rpc = opts.rpc || {};
    this.resolveFn = opts.resolveFn || null;
    this.fetchFn = opts.fetchFn || defaultFetch;
    this.allowLoopbackHttp = !!opts.allowLoopbackHttp;
    this.headersByEnv = opts.headersByEnv || {};
    this.maxPages = opts.maxPages || 16;
    this._descriptors = new Map();
    this._rpcId = 0;
  }

  // ------------------------------------------------------------- E1

  async _readResolver(env) {
    if (this.resolveFn) return this.resolveFn(env);
    const url = this.rpc[env.chainId];
    if (!url) throw new Error("no RPC endpoint for chain " + env.chainId);
    const call = async (method, params) => {
      const body = JSON.stringify({ jsonrpc: "2.0", id: ++this._rpcId, method, params });
      const res = await this.fetchFn(url, { method: "POST", headers: { "content-type": "application/json" }, body });
      if (res.status !== 200) throw new Error("rpc http " + res.status);
      const j = JSON.parse(res.bytes.toString("utf8"));
      if (j.error || typeof j.result !== "string") throw new Error("rpc error");
      return j.result;
    };
    const chain = await call("eth_chainId", []);
    if (BigInt(chain).toString() !== env.chainId) throw new Error("wrong chain");
    const data = "0x" + SELECTOR_RESOLVE + env.environmentId.slice(2);
    return decodeResolve(await call("eth_call", [{ to: env.resolver, data }, "latest"]));
  }

  // Resolves the onchain entry. request is OK only for an ACTIVE entry.
  async resolve(envRef) {
    const env = normalizeEnv(envRef);
    if (!env) return { request: "NOT_FOUND", detail: "invalid-reference", environment: null };
    let r;
    try {
      r = await this._readResolver(env);
    } catch (e) {
      return { request: "UNAVAILABLE", detail: "rpc-failure", environment: env };
    }
    const base = { environment: env, status: r.status, version: String(r.version) };
    if (r.status === 0) return { request: "NOT_FOUND", detail: "resolver-unset", ...base };
    if (r.status === 2) return { request: "UNAVAILABLE", detail: "resolver-suspended", ...base };
    if (r.status === 3) return { request: "RETIRED", detail: "resolver-retired", ...base };
    if (r.status !== 1) return { request: "UNAVAILABLE", detail: "resolver-unknown-status", ...base };
    return {
      request: "OK",
      detail: null,
      ...base,
      descriptorDigest: String(r.descriptorDigest).toLowerCase(),
      descriptorURI: r.descriptorURI,
    };
  }

  async _fetchBytes(url, env) {
    let u;
    try {
      u = new URL(url);
    } catch (e) {
      return { request: "UNAVAILABLE", detail: "invalid-url" };
    }
    if (u.protocol === "data:") {
      try {
        const m = /^data:([^,]*),(.*)$/s.exec(url);
        const bytes = /;base64$/i.test(m[1]) ? Buffer.from(m[2], "base64") : Buffer.from(decodeURIComponent(m[2]), "utf8");
        return { request: "OK", bytes };
      } catch (e) {
        return { request: "UNAVAILABLE", detail: "invalid-url" };
      }
    }
    if (!(u.protocol === "https:" || (u.protocol === "http:" && this.allowLoopbackHttp && isLoopback(u.hostname)))) {
      return { request: "UNAVAILABLE", detail: "unsupported-scheme" };
    }
    const headers = { accept: "application/json", ...(env ? this.headersByEnv[envKey(env)] || {} : {}) };
    let res;
    try {
      res = await this.fetchFn(url, { method: "GET", headers });
    } catch (e) {
      return { request: "UNAVAILABLE", detail: "network" };
    }
    if (res.status === 200) {
      if (res.bytes.length > MAX_BYTES) return { request: "UNAVAILABLE", detail: "too-large" };
      return { request: "OK", bytes: res.bytes };
    }
    if (res.status === 401 || res.status === 403) return { request: "ADMISSION_REQUIRED", detail: "http-status" };
    if (res.status === 404 || res.status === 410) return { request: "NOT_FOUND", detail: "http-status" };
    return { request: "UNAVAILABLE", detail: "http-status" };
  }

  // Resolves, fetches and checks the descriptor document.
  async describe(envRef) {
    const r = await this.resolve(envRef);
    if (r.request !== "OK") return r;
    const env = r.environment;
    const cacheKey = envKey(env) + "@" + r.version;
    if (this._descriptors.has(cacheKey)) return this._descriptors.get(cacheKey);
    const fail = (request, detail) => ({ request, detail, environment: env, status: r.status, version: r.version });

    const got = await this._fetchBytes(r.descriptorURI, null);
    if (got.request !== "OK") return fail("UNAVAILABLE", "descriptor-unreachable");
    const digest = "0x" + crypto.createHash("sha256").update(got.bytes).digest("hex");
    if (digest !== r.descriptorDigest) return fail("INVALID_DESCRIPTION", "descriptor-digest-mismatch");
    if (got.bytes.length >= 3 && got.bytes[0] === 0xef && got.bytes[1] === 0xbb && got.bytes[2] === 0xbf) {
      return fail("INVALID_DESCRIPTION", "descriptor-not-json");
    }
    let d;
    try {
      d = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(got.bytes));
    } catch (e) {
      return fail("INVALID_DESCRIPTION", "descriptor-not-json");
    }
    if (d === null || typeof d !== "object" || Array.isArray(d)) return fail("INVALID_DESCRIPTION", "descriptor-not-json");
    if (d.arw !== "1") return fail("UNAVAILABLE", "unsupported-version");
    const self = normalizeEnv(d.environment);
    if (!self || envKey(self) !== envKey(env)) return fail("INVALID_DESCRIPTION", "descriptor-self-reference-mismatch");
    const t = (Array.isArray(d.transports) ? d.transports : []).find(
      (x) =>
        x && x.type === "https-json" && x.version === "1" && typeof x.entry === "string" &&
        typeof x.place === "string" && x.place.includes("{localId}")
    );
    if (!t) return fail("UNAVAILABLE", "no-supported-transport");
    const out = {
      request: "OK",
      detail: null,
      environment: env,
      status: r.status,
      version: r.version,
      name: typeof d.name === "string" ? d.name : null,
      transport: { type: "https-json", version: "1", entry: t.entry, place: t.place },
    };
    this._descriptors.set(cacheKey, out);
    return out;
  }

  // One document of the transport: checks version, status and environment.
  async _document(url, env) {
    const got = await this._fetchBytes(url, env);
    if (got.request !== "OK") return { request: got.request, detail: got.detail };
    let j;
    try {
      j = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(got.bytes));
    } catch (e) {
      return { request: "UNAVAILABLE", detail: "not-json" };
    }
    if (j === null || typeof j !== "object" || Array.isArray(j)) return { request: "UNAVAILABLE", detail: "not-json" };
    if (j.arw !== "1") return { request: "UNAVAILABLE", detail: "unsupported-version" };
    if (!RESPONSE_STATUS.includes(j.status)) return { request: "UNAVAILABLE", detail: "unknown-status" };
    const self = normalizeEnv(j.environment);
    if (!self || envKey(self) !== envKey(env)) return { request: "UNAVAILABLE", detail: "invalid-response" };
    if (j.status !== "OK") return { request: j.status, detail: "response-status" };
    return { request: "OK", detail: null, body: j, url };
  }

  // ------------------------------------------------------------- E2

  // Query-free entry: a batch of places, with how it was selected and what
  // part of the visible set it covers.
  async entry(envRef) {
    const d = await this.describe(envRef);
    if (d.request !== "OK") return { request: d.request, detail: d.detail, environment: d.environment || null };
    const env = d.environment;
    const pages = [];
    let url = d.transport.entry;
    let pageError = null;
    let first = null;
    while (url && pages.length < this.maxPages) {
      const doc = await this._document(url, env);
      if (doc.request !== "OK") {
        if (pages.length === 0) return { request: doc.request, detail: doc.detail, environment: env };
        pageError = doc.request;
        break;
      }
      const view = viewOf(doc.body.view);
      if (!view || !Array.isArray(doc.body.places)) {
        if (pages.length === 0) return { request: "UNAVAILABLE", detail: "invalid-response", environment: env };
        pageError = "UNAVAILABLE";
        break;
      }
      if (!first) first = doc.body.view;
      pages.push({ view, items: doc.body.places });
      url = view.coverage === "page" && view.next ? new URL(view.next, doc.url).href : null;
    }
    const stale = pageError === "STALE_VIEW" || pages.some((p) => p.view.id !== pages[0].view.id || p.view.coverage !== pages[0].view.coverage);
    let skipped = 0;
    const places = [];
    if (!stale) {
      for (const p of pages) {
        for (const item of p.items) {
          const ref = normalizePlace(item, env);
          if (ref) places.push(ref);
          else skipped += 1;
        }
      }
    }
    const v0 = pages[0].view;
    const last = pages[pages.length - 1].view;
    const complete = !stale && !pageError && (v0.coverage === "complete" ? pages.length === 1 : v0.coverage === "page" ? v0.fromStart === true && last.next === null : false);
    return {
      request: stale ? "STALE_VIEW" : "OK",
      detail: stale ? "stale-view" : null,
      environment: env,
      view: { id: v0.id, selection: typeof first.selection === "string" ? first.selection : null, coverage: v0.coverage },
      pages: pages.length,
      pageError,
      complete,
      places,
      skipped,
    };
  }

  // -------------------------------------------------------- E3 to E6

  // Reads one place: what can be observed there and where one can go on.
  async place(placeRef) {
    const env0 = placeRef && placeRef.env ? normalizeEnv(placeRef.env) : null;
    const ref = normalizePlace(placeRef, env0);
    if (!ref) return { request: "NOT_FOUND", detail: "invalid-reference", place: null };
    const d = await this.describe(ref.env);
    if (d.request !== "OK") return { request: d.request, detail: d.detail, place: ref };
    const env = d.environment;
    const url = expandPlaceTemplate(d.transport.place, ref.localId);
    const doc = await this._document(url, env);
    if (doc.request !== "OK") return { request: doc.request, detail: doc.detail, place: ref };
    const b = doc.body;
    if (!b.place || b.place.localId !== ref.localId) return { request: "UNAVAILABLE", detail: "invalid-response", place: ref };

    // exits, possibly over several pages of one view
    const rawPages = [];
    let pageError = null;
    let v = b.exits ? viewOf(b.exits.view) : null;
    if (v && Array.isArray(b.exits.links)) {
      rawPages.push({ view: v, links: b.exits.links });
      let next = v.coverage === "page" && v.next ? new URL(v.next, doc.url).href : null;
      while (next && rawPages.length < this.maxPages) {
        const pd = await this._document(next, env);
        if (pd.request !== "OK") {
          pageError = pd.request;
          break;
        }
        const pv = pd.body.exits ? viewOf(pd.body.exits.view) : null;
        if (!pv || !Array.isArray(pd.body.exits.links) || !pd.body.place || pd.body.place.localId !== ref.localId) {
          pageError = "UNAVAILABLE";
          break;
        }
        rawPages.push({ view: pv, links: pd.body.exits.links });
        next = pv.coverage === "page" && pv.next ? new URL(pv.next, pd.url).href : null;
      }
    }

    const here = placeKey(ref);
    const skipped = { foreign: 0, invalid: 0, inactive: 0 };
    const links = [];
    const pages = rawPages.map((p) => {
      const usable = [];
      for (const l of p.links) {
        const to = l && typeof l === "object" ? normalizePlace(l.to, env) : null;
        if (!to || typeof l.rel !== "string" || l.rel.length === 0) {
          skipped.invalid += 1;
          continue;
        }
        if (l.from !== undefined) {
          const from = normalizePlace(l.from, env);
          if (!from) {
            skipped.invalid += 1;
            continue;
          }
          if (placeKey(from) !== here) {
            skipped.foreign += 1;
            continue;
          }
        }
        const state = typeof l.state === "string" ? l.state : "active";
        const link = { rel: l.rel, to, origin: typeof l.origin === "string" ? l.origin : null, state };
        links.push(link);
        if (state !== "active") {
          skipped.inactive += 1;
          continue;
        }
        usable.push(link);
      }
      return { view: p.view, links: usable };
    });

    const c = pageError === "STALE_VIEW" ? { conclusion: "STALE_VIEW", complete: false, links: [] } : concludeExits(pages);
    if (pageError && pageError !== "STALE_VIEW") c.complete = false;
    if (pageError && pageError !== "STALE_VIEW" && c.conclusion === "NO_VISIBLE_EXITS") c.conclusion = "UNKNOWN";
    const destinations = [...new Set(c.links.map((l) => placeKey(l.to)))].sort(compareKeys);

    const o = b.observation && typeof b.observation === "object" ? b.observation : {};
    const visibility = VISIBILITY.includes(o.visibility) ? o.visibility : "none";
    const content = [];
    for (const item of Array.isArray(o.content) ? o.content : []) {
      if (!item || typeof item.mediaType !== "string") continue;
      content.push({
        mediaType: item.mediaType,
        uri: typeof item.uri === "string" ? item.uri : null,
        data: typeof item.data === "string" ? item.data : null,
        digest: typeof item.digest === "string" ? item.digest : null,
      });
    }
    const interaction = [];
    for (const h of Array.isArray(b.interaction) ? b.interaction : []) {
      const at = h && typeof h === "object" ? normalizePlace(h.at, env) : null;
      if (!at || typeof h.action !== "string") continue;
      interaction.push({ action: h.action, at, ask: typeof h.ask === "string" ? h.ask : null });
    }

    return {
      request: "OK",
      detail: null,
      place: { env: ref.env, localId: ref.localId, version: typeof b.place.version === "string" ? b.place.version : null },
      observation: {
        visibility,
        navigationOnly: o.navigationOnly === true,
        body: typeof o.body === "string" ? o.body : null,
        summary: typeof o.summary === "string" ? o.summary : null,
        content,
      },
      exits: {
        view: rawPages.length ? { id: rawPages[0].view.id, coverage: rawPages[0].view.coverage } : null,
        pages: rawPages.length,
        pageError,
        conclusion: c.conclusion,
        complete: c.complete,
        links: c.conclusion === "STALE_VIEW" ? [] : links,
        destinations,
        skipped,
      },
      interaction,
    };
  }
}

function viewOf(v) {
  if (!v || typeof v !== "object" || typeof v.id !== "string" || !COVERAGE.includes(v.coverage)) return null;
  return {
    id: v.id,
    coverage: v.coverage,
    fromStart: v.fromStart === true,
    next: typeof v.next === "string" && v.next.length > 0 ? v.next : null,
  };
}

// Same rule as lib/rules.js, kept here so that this client stands alone.
function concludeExits(pages) {
  if (pages.length === 0) return { conclusion: "UNKNOWN", complete: false, links: [] };
  const first = pages[0].view;
  for (const p of pages) {
    if (p.view.id !== first.id || p.view.coverage !== first.coverage) return { conclusion: "STALE_VIEW", complete: false, links: [] };
  }
  const links = pages.flatMap((p) => p.links);
  let complete = false;
  if (first.coverage === "complete") complete = pages.length === 1;
  else if (first.coverage === "page") complete = first.fromStart === true && pages[pages.length - 1].view.next === null;
  if (links.length > 0) return { conclusion: "HAS_VISIBLE_EXIT", complete, links };
  return { conclusion: complete ? "NO_VISIBLE_EXITS" : "UNKNOWN", complete, links };
}

module.exports = { ArwClient, decodeResolve, expandPlaceTemplate, normalizeEnv, normalizePlace, envKey, placeKey, compareKeys, concludeExits };
