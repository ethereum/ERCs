// SPDX-License-Identifier: CC0-1.0
// Writes vectors.json. All names, numbers and identifiers are invented.
import { writeFileSync } from "node:fs";
import { p256_oprf } from "@noble/curves/nist.js";
import * as K from "./keys.mjs";

const seller = { country: "DE", national: "DE 111 111 111" };
const sellerLei = { lei: "0000 00EX AMPL ESEL LR00" };
const buyer = { country: "FR", national: "FR AB 222222222" };
const keeper = { country: "GR", national: "EL 333333333" };
const ship = "IMO 0000000";
const year = 2026;

const documents = [
  ["contract: one string for the buyer, one for the seller", "contract", { companies: [buyer, seller], number: "PO 7781/26-B", year }],
  ["invoice: one string for each identifier of the seller", "invoice", { companies: [seller, sellerLei], number: "INV-2026/0417", year }],
  ["invoice: label, other punctuation, Arabic digits", "invoice", { companies: [seller], number: "No. \u0662\u0660\u0662\u0666-\u0660\u0664\u0661\u0667", year }],
  ["annex: number and year of its contract", "contract", { companies: [buyer, seller], number: "SC-2026/88", year }],
  ["invoice: a revision mark, first reading", "invoice", { companies: [seller], number: "INV-2026/0417 Rev. 1", year }],
  ["invoice: a revision mark, second reading", "invoice", { companies: [seller], number: "INV-2026/0417", year }],
  ["invoice: Cyrillic letter that looks like a Latin one", "invoice", { companies: [seller], number: "417-\u0410", year }],
  ["invoice: letter with an accent", "invoice", { companies: [seller], number: "417-\u00c9", year }],
  ["invoice: seller number that begins with letters", "invoice", { companies: [{ country: "IN", national: "ABCDE 1234 F" }], number: "417", year }],
  ["invoice: seller number with initials, a date and a suffix of letters", "invoice", { companies: [{ country: "MX", national: "EMP010101ABA" }], number: "417", year }],
  ["invoice: seller number that begins with the letters of the country code", "invoice", { companies: [{ country: "MX", national: "MXA010101AB1" }], number: "417", year }],
  ["invoice: the same number printed with the country code", "invoice", { companies: [{ country: "MX", national: "MX MXA010101AB1" }], number: "417", year }],
  ["pro forma invoice", "invoice", { companies: [seller], number: "PI 2026-031", year }],
  ["invoice: leading zeros lost in a spreadsheet", "invoice", { companies: [seller], number: "417", year }],
  ["invoice: leading zeros printed", "invoice", { companies: [seller], number: "000417", year }],
  ["invoice: letters after the first digit count", "invoice", { companies: [seller], number: "INV-417/B", year }],
  ["warehouse receipt, Swiss number with a tax suffix", "warehouseReceipt", { companies: [{ country: "CH", national: "CHE-444.444.444 MWST" }], number: "WR 000951", year }],
  ["warehouse receipt, Greek VAT prefix", "warehouseReceipt", { companies: [keeper], number: "WR 000951", year }],
  ["bill of lading, printed with a carrier code", "transportDocument", { number: "XXXX 123456789", year }],
  ["bill of lading, printed without it", "transportDocument", { number: "123456789", year }],
  ["bill of lading, seven digits after letters", "transportDocument", { companies: [seller], number: "XYZ0123456", year }],
  ["bill of lading, the same without letters", "transportDocument", { companies: [seller], number: "0123456", year }],
  ["bill of lading, the same, carrier number unknown", "transportDocument", { number: "XYZ0123456", year }],
  ["bill of lading under a charter party", "transportDocument", { number: "1", ship, issued: "2026-03-12", year }],
  ["bill of lading dated 03/04/2026, read both ways", "transportDocument", { number: "1", ship, issued: ["2026-04-03", "2026-03-04"], year }],
  ["bill of lading that shows only the name of the ship, number of the ship found", "transportDocument", { companies: [seller], number: "12345", shipFound: ship, issued: "2026-03-12", year }],
  ["road consignment note with a short number", "transportDocument", { companies: [seller], number: "CMR 5512", year }],
];
const indicators = [
  ["all receivables or stock of a company", "facility", { companies: [seller, sellerLei] }],
  ["invoice terms", "invoiceTerms", { sellers: [seller], buyers: [buyer], year, currency: "EUR", minorUnits: "48731255" }],
  ["container", "container", { number: "XXXU 123456-7", year }],
  ["voyage", "voyage", { ship, shipped: "2026-03-11" }],
];

// A fixed, public key pair. For tests only.
const keyInfo = new TextEncoder().encode("TDE1 test key");
const { secretKey, publicKey } = p256_oprf.voprf.deriveKeyPair(new Uint8Array(32).fill(7), keyInfo);

function protect(documentString) {
  const { blind, blinded } = K.blind(documentString);
  const { evaluated, proof } = K.evaluate(secretKey, publicKey, blinded);
  return K.protectedKey(documentString, blind, evaluated, blinded, publicKey, proof);
}

const row = ([name, kind, input]) => ({ name, kind, input, strings: K[kind](input) });
const vectors = {
  schemes: { open: K.OPEN, voprfP256Sha256: K.VOPRF_P256_SHA256 },
  testKey: { secretKey: K.toHex(secretKey), publicKey: K.toHex(publicKey) },
  documents: documents.map(row),
  indicators: indicators.map(row),
};
const keysOf = (rows) => [...new Set(rows.flatMap((r) => r.strings))];
vectors.keys = [
  ...keysOf(vectors.documents).map((s) => ({ string: s, open: K.openKey(s), protected: protect(s) })),
  ...keysOf(vectors.indicators).map((s) => ({ string: s, open: null, protected: protect(s) })),
];
writeFileSync(new URL("./vectors.json", import.meta.url), JSON.stringify(vectors, null, 2) + "\n");
