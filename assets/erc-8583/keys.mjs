// SPDX-License-Identifier: CC0-1.0
// Document strings and document keys, as defined in the Specification section.
import { keccak_256 } from "@noble/hashes/sha3.js";
import { p256_oprf } from "@noble/curves/nist.js";

const utf8 = (s) => new TextEncoder().encode(s);
export const toHex = (b) => "0x" + Buffer.from(b).toString("hex");
export const fromHex = (h) => new Uint8Array(Buffer.from(h.replace(/^0x/, ""), "hex"));

// Every decimal digit of every script. Unicode lists each set of ten in order, without gaps.
const DIGITS = new Map();
for (let c = 0x30, n = 0; c <= 0x1ffff; c++) {
  const character = String.fromCodePoint(c);
  if (/\p{Decimal_Number}/u.test(character)) DIGITS.set(character, String(n++ % 10));
}

// Cyrillic and Greek capitals that look like Latin ones, and the small letters that belong to them.
const LOOKALIKES = new Map();
for (const [letters, latin] of [
  ["\u0410\u0412\u0415\u0406\u041A\u041C\u041D\u041E\u0420\u0421\u0422\u0423\u0425", "ABEIKMHOPCTYX"],
  ["\u0391\u0392\u0395\u0396\u0397\u0399\u039A\u039C\u039D\u039F\u03A1\u03A4\u03A5\u03A7", "ABEZHIKMNOPTYX"],
]) {
  [...letters].forEach((c, i) => LOOKALIKES.set(c, latin[i]).set(c.toLowerCase(), latin[i]));
}

/** Accents off, digits of any script and look-alike letters to ASCII, upper case, then only A-Z and 0-9. */
export const clean = (text) =>
  text
    .normalize("NFKD")
    .replace(/\p{Decimal_Number}/gu, (c) => DIGITS.get(c))
    .replace(/[\u0370-\u04FF]/g, (c) => LOOKALIKES.get(c) ?? c)
    .replace(/[a-z]/g, (c) => c.toUpperCase())
    .replace(/[^A-Z0-9]/g, "");

/** The cleaned number from its first digit other than zero. */
export function core(text) {
  const out = clean(text).replace(/^[A-Z0]+/, "");
  if (out === "") throw new Error(`no number in ${JSON.stringify(text)}`);
  return out;
}

// Codes printed in front of a national number besides the ISO code of its country, and the
// countries whose numbers are followed by a label in letters. Both lists are in the Specification.
const CODES_IN_FRONT = { CH: ["CHE"], GB: ["XI"], GR: ["EL"], IM: ["GB"], JP: ["T"] };
const LABEL_AFTER = ["CH", "NO"];

/** { country, national } or { lei } to `form:identifier`. */
export function company(id) {
  if (id.lei !== undefined) return `LEI:${shaped(id.lei, /^[A-Z0-9]{18}[0-9]{2}$/, "an LEI has 20 characters")}`;
  const country = shaped(id.country, /^(?!EL|UK)[A-Z]{2}$/, "country is an ISO 3166-1 alpha-2 code");
  let number = clean(id.national);
  // The codes in front, the longest first and as often as one stands there, a label after, leading zeros.
  // Every other character stays. A number can begin with the letters of a code, so one pass is not enough:
  // MXA010101AB1 and MX MXA010101AB1 are one number.
  const codes = [...(CODES_IN_FRONT[country] ?? []), country].sort((a, b) => b.length - a.length);
  for (let code; (code = codes.find((c) => number.startsWith(c))); ) number = number.slice(code.length);
  if (LABEL_AFTER.includes(country)) number = number.replace(/[A-Z]+$/, "");
  number = number.replace(/^0+/, "");
  if (!/[1-9]/.test(number)) throw new Error(`no number in ${JSON.stringify(id.national)}`);
  return `NAT:${country}${number}`;
}

// Each function returns every string for one number of one document, each string once.
// `companies` lists every known identifier. `ship` and the dates may be lists too.
// `ship` is an IMO number that the document shows, `shipFound` one taken from a ship register.
// Not done here: finding the numbers. A document with several numbers, a mark such as "Rev. 1",
// or a contract or an invoice behind it needs one call for each.

const all = (values) => [values].flat();
const unique = (strings) => [...new Set(strings)];
const numbered = (kind, d) =>
  unique(d.companies.map((id) => `TDE1:${kind}:${company(id)}:${year(d.year)}:${core(d.number)}`));

export const contract = (d) => numbered("CON", d); // of the buyer and of the seller; an annex uses its contract
export const invoice = (d) => numbered("INV", d); // of the seller, also for a pro forma
export const warehouseReceipt = (d) => numbered("WHR", d); // of the warehouse keeper

export function transportDocument(d) {
  let number = clean(d.number);
  const short = core(d.number);
  const strings = [];
  const ships = all(d.ship ?? d.shipFound ?? []);
  if (number.length >= 8 && short.replace(/[A-Z]/g, "").length >= 6) {
    // Labels, carrier codes and leading zeros go, but at least eight characters stay.
    while (number.length > 8 && /^[A-Z0]/.test(number)) number = number.slice(1);
    strings.push(`TDE1:TRN:ANY:${year(d.year)}:${number}`);
    // With fewer than eight, a copy may lack what stands before the core.
    if (short.length >= 8 || (!ships.length && !d.companies?.length)) return strings;
  }
  // Of the carrier, unless the document shows the ship's number: another lender may not find it.
  if (d.ship === undefined && (!ships.length || d.companies?.length)) strings.push(...numbered("TRN", d));
  for (const s of ships) for (const i of all(d.issued)) strings.push(`TDE1:TRN:IMO:${imo(s)}:${date(i)}:${short}`);
  return unique(strings);
}

// Indicators. They do not identify a document.

export const facility = (d) => unique(d.companies.map((id) => `TDE1:ALL:${company(id)}`));
export function invoiceTerms(d) {
  const currency = shaped(d.currency, /^[A-Z]{3}$/, "currency is an ISO 4217 code");
  if (!/^[1-9][0-9]*$/.test(String(d.minorUnits))) throw new Error("amount is a whole number of minor units");
  return unique(
    d.sellers.flatMap((s) =>
      d.buyers.map((b) => `TDE1:TERMS:${company(s)}:${company(b)}:${year(d.year)}:${currency}:${d.minorUnits}`),
    ),
  );
}
export const container = (d) => [
  `TDE1:CTR:${shaped(d.number, /^[A-Z]{4}[0-9]{7}$/, "a container number has 4 letters and 7 digits")}:${year(d.year)}`,
];
export const voyage = (d) => unique(all(d.shipped).map((s) => `TDE1:VOY:${imo(d.ship)}:${date(s)}`));

function shaped(text, pattern, message) {
  const value = clean(String(text));
  if (!pattern.test(value)) throw new Error(message);
  return value;
}
const imo = (n) => shaped(String(n).replace(/^\s*IMO/i, ""), /^[0-9]{7}$/, "an IMO number has 7 digits");
const year = (y) => shaped(y, /^[0-9]{4}$/, "a year has four digits");
const date = (d) => shaped(d, /^[0-9]{4}(0[1-9]|1[0-2])([0-2][0-9]|3[01])$/, "a date is written YYYY-MM-DD");

// --- Open scheme ---

export const OPEN = toHex(keccak_256(utf8("TDE1:OPEN")));
export const openKey = (documentString) => toHex(keccak_256(utf8(documentString)));

// --- Protected scheme: RFC 9497, VOPRF mode, P256-SHA256 ---

export const VOPRF_P256_SHA256 = toHex(keccak_256(utf8("TDE1:VOPRF-P256-SHA256")));

/** Participant, step 1. Send `blinded` to the key service and keep `blind`. */
export const blind = (documentString, rng) => p256_oprf.voprf.blind(utf8(documentString), rng);

/** Key service. Sees a random-looking point, never the document string. */
export const evaluate = (secretKey, publicKey, blinded, rng) =>
  p256_oprf.voprf.blindEvaluate(secretKey, publicKey, blinded, rng);

/** Participant, step 2. Throws unless the answer was made with the key behind `publicKey`. */
export const protectedKey = (documentString, blindScalar, evaluated, blinded, publicKey, proof) =>
  toHex(p256_oprf.voprf.finalize(utf8(documentString), blindScalar, evaluated, blinded, publicKey, proof));
