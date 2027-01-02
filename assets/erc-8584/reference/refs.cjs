"use strict";
// Environment and place references.
//
//   EnvRef   = (chainId, resolver, environmentId)
//   PlaceRef = (EnvRef, localId)
//
// In JSON an EnvRef is { "chainId": "<decimal>", "resolver": "0x<40 hex>",
// "environmentId": "0x<64 hex>" }. A PlaceRef is { "env": EnvRef, "localId":
// "<string>" }; inside a response "env" may be left out, meaning the
// environment of that response.

const HEX40 = /^0x[0-9a-fA-F]{40}$/;
const HEX64 = /^0x[0-9a-fA-F]{64}$/;
const DEC = /^(0|[1-9][0-9]*)$/;

function normalizeEnv(env) {
  if (env === null || typeof env !== "object") return null;
  let chainId = env.chainId;
  if (typeof chainId === "number" && Number.isSafeInteger(chainId) && chainId >= 0) chainId = String(chainId);
  if (typeof chainId !== "string" || !DEC.test(chainId)) return null;
  if (typeof env.resolver !== "string" || !HEX40.test(env.resolver)) return null;
  if (typeof env.environmentId !== "string" || !HEX64.test(env.environmentId)) return null;
  return {
    chainId,
    resolver: env.resolver.toLowerCase(),
    environmentId: env.environmentId.toLowerCase(),
  };
}

function isLocalId(s) {
  return typeof s === "string" && s.length > 0 && Buffer.byteLength(s, "utf8") <= 256;
}

// `base` is the environment of the response the reference appeared in.
function normalizePlace(ref, base) {
  if (ref === null || typeof ref !== "object" || !isLocalId(ref.localId)) return null;
  const env = ref.env === undefined ? (base ? normalizeEnv(base) : null) : normalizeEnv(ref.env);
  if (!env) return null;
  return { env, localId: ref.localId };
}

function envKey(env) {
  return env.chainId + ":" + env.resolver + ":" + env.environmentId;
}

function placeKey(place) {
  return envKey(place.env) + ":" + place.localId;
}

function sameEnv(a, b) {
  return !!a && !!b && envKey(a) === envKey(b);
}

function samePlace(a, b) {
  return !!a && !!b && placeKey(a) === placeKey(b);
}

// Byte-wise order on the UTF-8 encoding: the canonical order of candidates.
function compareKeys(a, b) {
  return Buffer.compare(Buffer.from(a, "utf8"), Buffer.from(b, "utf8"));
}

module.exports = { normalizeEnv, normalizePlace, isLocalId, envKey, placeKey, sameEnv, samePlace, compareKeys };
