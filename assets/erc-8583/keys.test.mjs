// SPDX-License-Identifier: CC0-1.0
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { p256, p256_oprf } from "@noble/curves/nist.js";
import * as K from "./keys.mjs";

const vectors = JSON.parse(readFileSync(new URL("./vectors.json", import.meta.url)));
const secretKey = K.fromHex(vectors.testKey.secretKey);
const publicKey = K.fromHex(vectors.testKey.publicKey);

function protect(documentString, sk = secretKey, pk = publicKey, expected = publicKey) {
  const { blind, blinded } = K.blind(documentString);
  const { evaluated, proof } = K.evaluate(sk, pk, blinded);
  return { key: K.protectedKey(documentString, blind, evaluated, blinded, expected, proof), blinded };
}

const seller = { country: "DE", national: "111111111" };
const invs = (number, year = 2026, ...companies) => K.invoice({ companies: companies.length ? companies : [seller], number, year });
const inv = (...args) => invs(...args)[0];
const meet = (a, b) => a.some((s) => b.includes(s));

// --- The same document gives the same key ---

test("vectors.json is reproduced", () => {
  assert.equal(vectors.schemes.open, K.OPEN);
  assert.equal(vectors.schemes.voprfP256Sha256, K.VOPRF_P256_SHA256);
  for (const v of [...vectors.documents, ...vectors.indicators]) assert.deepEqual(K[v.kind](v.input), v.strings, v.name);
  for (const k of vectors.keys) {
    assert.equal(protect(k.string).key, k.protected, k.string);
    if (k.open) assert.equal(K.openKey(k.string), k.open, k.string);
  }
});

test("labels, prefixes, punctuation, case, scripts and leading zeros do not matter", () => {
  for (const s of [
    "2026/0417", "INV-2026/0417", "inv 2026 0417", "Invoice No. 2026-0417", "\u2116 2026/0417", "n\u00ba 2026.0417",
    "\u0421\u0427-2026/0417", "INV-\uFF12\uFF10\uFF12\uFF16/0417", "\u0662\u0660\u0662\u0666/\u0660\u0664\u0661\u0667",
  ]) {
    assert.equal(inv(s), "TDE1:INV:NAT:DE111111111:2026:20260417", s);
  }
  assert.equal(inv("INV-0417"), inv("417"));
  assert.equal(K.core("0C80-B"), "80B");
});

test("a national number is the same with or without the code in front and the label after", () => {
  const same = (country, ...forms) => {
    const ids = forms.map((national) => K.company({ country, national }));
    assert.equal(new Set(ids).size, 1, ids.join(" "));
  };
  same("DE", "DE 111 111 111", "111111111");
  same("GR", "EL999999999", "999 999 999");
  same("CH", "CHE-123.456.789", "CHE-123.456.789 MWST", "CHE-123.456.789 TVA", "CHE-123.456.789 HR/MWST", "CH 123456789", "123456789");
  same("GB", "GB 999 9999 73", "XI999999973");
  same("BE", "BE 0123.456.789", "123456789");
  same("NO", "NO 999 999 999 MVA", "999 999 999 MVA Foretaksregisteret", "999999999");
  same("JP", "T1234567890123", "1234567890123");
  same("IM", "GB 001 2345 67", "001234567");
  same("AT", "ATU99999999", "U 99999999");
  same("FR", "FR AB 222222222", "AB222222222");
});

test("a national number that begins with the letters of the code is the same with or without the code", () => {
  const same = (country, ...forms) => {
    const ids = forms.map((national) => K.company({ country, national }));
    assert.equal(new Set(ids).size, 1, ids.join(" "));
  };
  same("MX", "MXA010101AB1", "MX MXA010101AB1", "MX-MXA010101AB1");
  same("IN", "INABC1234F", "IN INABC1234F");
  same("CH", "CH CHE-123.456.789 MWST", "CHE-123.456.789", "123456789");
  same("GR", "GR EL 999999999", "999999999");
  assert.equal(K.company({ country: "MX", national: "MX MXA010101AB1" }), "NAT:MXA010101AB1");
  // Other companies stay apart.
  assert.notEqual(K.company({ country: "MX", national: "MXA010101AB1" }), K.company({ country: "MX", national: "MXB010101AB1" }));
});

test("the letters of a national number tell companies apart", () => {
  const differ = (country, a, b) => assert.notEqual(K.company({ country, national: a }), K.company({ country, national: b }));
  differ("IN", "27VWXYZ0939F1ZV", "27ABCDE0939K1ZQ");
  differ("IN", "ABCDE1234F", "VWXYZ1234K");
  assert.equal(K.company({ country: "IN", national: "abcde 1234 f" }), "NAT:INABCDE1234F");
  // Initials in front of a date, and a suffix that can be all letters.
  differ("MX", "EMP010101ABA", "XYZ010101CDA");
  differ("MX", "CLIX850101AB1", "CLIY850101AB1");
  assert.equal(K.company({ country: "MX", national: "emp-010101-aba" }), "NAT:MXEMP010101ABA");
  // The register in front of the number.
  differ("GB", "SC123456", "00123456");
  differ("GB", "SC123456", "NI123456");
  differ("DE", "HRA 12345", "HRB 12345");
  assert.equal(K.company({ country: "GB", national: "00123456" }), "NAT:GB123456");
});

test("a country is written with its ISO code", () => {
  for (const country of ["EL", "UK", "Greece"]) assert.throws(() => K.company({ country, national: "333333333" }), /ISO 3166/);
});

test("look-alike letters and accents after the first digit do not matter", () => {
  assert.equal(inv("417-\u0410"), inv("417-A")); // Cyrillic
  assert.equal(inv("417-\u0430\u0441"), inv("417-AC")); // Cyrillic small letters
  assert.equal(inv("417-\u0392"), inv("417-B")); // Greek
  assert.equal(inv("417-\u00C9"), inv("417-E\u0301")); // one character, or a letter and an accent
  assert.equal(inv("417-\uFF21"), inv("417-A")); // full-width
});

test("each string is given once", () => {
  const twice = [seller, { country: "DE", national: "DE 111 111 111" }];
  assert.equal(K.invoice({ companies: twice, number: "417", year: 2026 }).length, 1);
  assert.equal(K.facility({ companies: twice }).length, 1);
});

test("a placeholder instead of a tax number is refused", () => {
  assert.throws(() => K.company({ country: "DE", national: "000000000" }), /no number/);
  assert.throws(() => K.company({ country: "DE", national: "N/A" }), /no number/);
  assert.throws(() => K.company({ country: "DE", national: "DE" }), /no number/);
});

test("lenders that know different numbers of one seller meet if they share one of them", () => {
  const lei = { lei: "000000EXAMPLESELLR00" };
  const register = { country: "DE", national: "HRB 12345" };
  assert.ok(meet(invs("417", 2026, seller, register), invs("417", 2026, lei, seller)));
  assert.ok(!meet(invs("417", 2026, register), invs("417", 2026, lei))); // known limit
});

test("a transport document with a long number needs no carrier", () => {
  const t = (number) => K.transportDocument({ number, year: 2026 });
  assert.ok(meet(t("XXXX123456789"), t("123456789")));
  assert.ok(meet(t("XXXX 12-345 6789"), t("0123456789")));
  assert.ok(meet(t("XXXXAB123456"), t("AB123456")));
  assert.ok(meet(t("XXXX00001234567"), t("00001234567")));
  // A label taken for a part of the number does no harm.
  for (const s of ["BL XYZ0123456", "XXXX XYZ0123456", "B/L No. XYZ0123456"]) assert.deepEqual(t(s), t("XYZ0123456"), s);
  assert.throws(() => t("0000000001")); // number 1 with leading zeros is a short number
  assert.ok(!meet(t("XXXX123456789"), t("XXXX123456780")));
  // Short numbers repeat among carriers, so they need the carrier or the ship.
  assert.throws(() => t("1234"));
  assert.match(K.transportDocument({ companies: [seller], number: "B/L No. 1234", year: 2026 })[0], /:NAT:DE111111111:2026:1234$/);
});

test("a transport document with six or seven digits is met with and without a code", () => {
  const t = (number) => K.transportDocument({ companies: [seller], number, year: 2026 });
  for (const digits of ["123456", "1234567"]) {
    const forms = [digits, `0${digits}`, `00${digits}`, `YY${digits}`, `XXXX${digits}`, `XXXX0${digits}`, `B/L No. ${digits}`, `CMR ${digits}`];
    for (const a of forms) for (const b of forms) assert.ok(meet(t(a), t(b)), `${a} and ${b}`);
  }
  assert.equal(t("XXXX12345678").length, 1); // long enough without the code
  const bill = (number) => K.transportDocument({ number, ship: "0000000", issued: "2026-03-12", year: 2026 });
  assert.ok(meet(bill("XYZ0123456"), bill("0123456")));
});

test("bill number 1 of one ship differs between voyages", () => {
  const bill = (issued) => K.transportDocument({ number: "B/L No. 1", ship: "0000000", issued, year: 2026 });
  assert.ok(meet(bill("2026-03-12"), bill("2026-03-12")));
  assert.ok(!meet(bill("2026-03-12"), bill("2026-06-02")));
  assert.ok(meet(bill(["2026-04-03", "2026-03-04"]), bill("2026-03-04"))); // 03/04/2026
});

test("a short bill that shows only the name of the ship is met with and without its IMO number", () => {
  const bill = (d) => K.transportDocument({ number: "12345", issued: "2026-03-12", year: 2026, ...d });
  const found = bill({ companies: [seller], shipFound: "0000000" });
  assert.equal(found.length, 2);
  assert.ok(meet(found, bill({ companies: [seller] }))); // another lender did not find the number
  assert.ok(meet(found, bill({ shipFound: "0000000" }))); // or does not know the carrier
  assert.ok(!meet(bill({ companies: [seller] }), bill({ shipFound: "0000000" }))); // known limit
  assert.equal(bill({ companies: [seller], ship: "0000000" }).length, 1); // printed, so every lender has it
  // Six or seven digits: the string without carrier and ship as well.
  assert.equal(bill({ companies: [seller], shipFound: "0000000", number: "XYZ0123456" }).length, 3);
});

// --- Different documents, and what still slips through ---

test("a different kind, issuer, year or number gives a different string", () => {
  const base = inv("0417");
  assert.notEqual(inv("0418"), base);
  assert.notEqual(inv("0417", 2025), base);
  assert.notEqual(inv("0417-M4"), base);
  assert.notEqual(inv("0417", 2026, { country: "FR", national: "111111111" }), base);
  assert.notEqual(K.contract({ companies: [seller], number: "0417", year: 2026 })[0], base);
});

test("a corrected copy dated in January is found by looking one year back", () => {
  const filed = invs("417", 2026);
  const lookup = [2026, 2027, 2028].flatMap((y) => invs("417", y));
  assert.ok(meet(filed, lookup));
});

test("known limits: false matches", () => {
  assert.equal(inv("1-23"), inv("12-3")); // a moved separator
  assert.equal(inv("A-417"), inv("B-417")); // two series of one seller
});

test("known limits: missed matches", () => {
  assert.notEqual(inv("12-\u0410\u0411"), inv("12-AB")); // other alphabet after the first digit
  assert.notEqual(inv("F001-417"), inv("F001-00000417")); // zeros inside the number
  assert.notEqual(inv("417 Rev. 1"), inv("417")); // a revision mark: both strings are needed
  assert.notEqual(inv("4I7"), inv("417")); // misread by a machine
});

test("an input without a number is refused, not hashed", () => {
  for (const s of ["INV", "\u2116 \u2014", "000", ""]) assert.throws(() => inv(s), /no number/, s);
  assert.throws(() => inv("0417", 26));
  assert.throws(() => K.container({ number: "ABC123", year: 2026 }));
  assert.throws(() => K.voyage({ ship: "0000000", shipped: "2026-13-01" }));
});

test("fields cannot run into each other", () => {
  for (const k of vectors.keys) assert.match(k.string, /^TDE1(:[A-Z0-9]+)+$/);
  assert.equal(inv("2026:0417").split(":").length, inv("0417").split(":").length);
});

// --- A document issued again under a new number ---

test("a reissued invoice is met by its terms, its container or its voyage", () => {
  const buyer = { country: "FR", national: "AB222222222" };
  const terms = (minorUnits) => K.invoiceTerms({ sellers: [seller], buyers: [buyer], year: 2026, currency: "EUR", minorUnits });
  assert.notEqual(inv("0417"), inv("0418"));
  assert.deepEqual(terms("48731255"), terms("48731255"));
  assert.notDeepEqual(terms("48731255"), terms("48731254")); // known limit: one cent less
  assert.deepEqual(K.container({ number: "XXXU1234567", year: 2026 }), K.container({ number: "xxxu 123456/7", year: 2026 }));
  assert.deepEqual(K.voyage({ ship: "IMO 0000000", shipped: "2026-03-11" }), K.voyage({ ship: "0000000", shipped: "20260311" }));
});

// --- Guessing ---

test("open scheme: an invoice number is found by trying them all", () => {
  const target = K.openKey(inv("INV-2026/0417"));
  let found;
  for (let n = 0; n < 10000 && !found; n++) {
    const guess = `2026${String(n).padStart(4, "0")}`;
    if (K.openKey(inv(guess)) === target) found = guess;
  }
  assert.equal(found, "20260417");
});

test("protected scheme: hashing guesses without the key service finds nothing", () => {
  const documentString = inv("INV-2026/0417");
  const { key } = protect(documentString);
  assert.notEqual(K.openKey(documentString), key);
  const own = p256_oprf.voprf.generateKeyPair();
  assert.notEqual(protect(documentString, own.secretKey, own.publicKey, own.publicKey).key, key);
});

test("known limit: whoever holds the secret key can test guesses alone", () => {
  const { key } = protect(inv("INV-2026/0417"));
  const guesses = ["20260415", "20260416", "20260417"];
  assert.equal(guesses.find((g) => protect(inv(g)).key === key), "20260417");
});

test("protected scheme: the service sees a different value each time, the key stays the same", () => {
  const a = protect(inv("0417"));
  const b = protect(inv("0417"));
  assert.notDeepEqual(a.blinded, b.blinded);
  assert.equal(a.key, b.key);
});

// --- A dishonest key service ---

test("protected scheme: an answer made with another key is rejected", () => {
  const other = p256_oprf.voprf.generateKeyPair();
  assert.throws(() => protect(inv("0417"), other.secretKey, other.publicKey, publicKey));
  assert.throws(() => protect(inv("0417"), other.secretKey, publicKey, publicKey));
});

test("protected scheme: a changed answer is rejected", () => {
  const s = inv("0417");
  const { blind, blinded } = K.blind(s);
  const good = K.evaluate(secretKey, publicKey, blinded);
  const wrong = K.evaluate(secretKey, publicKey, K.blind(inv("0418")).blinded);
  assert.throws(() => K.protectedKey(s, blind, wrong.evaluated, blinded, publicKey, good.proof));
});

test("protected scheme: two of three holders of a split key give the same answer as the whole key", () => {
  const { Fn } = p256.Point;
  const slope = 123456789n; // must be random and secret in real use
  const share = (i) => Fn.create(BigInt(vectors.testKey.secretKey) + slope * i);
  const { blinded } = K.blind(inv("0417"));
  const answer = (i) => p256.Point.fromBytes(blinded).multiply(share(i));
  // Lagrange coefficients at zero for the holders 1 and 3.
  const l1 = Fn.mul(3n, Fn.inv(Fn.create(3n - 1n)));
  const l3 = Fn.mul(1n, Fn.inv(Fn.create(1n - 3n)));
  const combined = answer(1n).multiply(l1).add(answer(3n).multiply(l3));
  assert.deepEqual(combined.toBytes(), K.evaluate(secretKey, publicKey, blinded).evaluated);
});

test("protected scheme: three of five holders answer with two gone, and can hand the key to new holders", () => {
  const { Fn, BASE } = p256.Point;
  // The value at x of the polynomial with these coefficients, lowest first.
  const at = (coefficients, x) => coefficients.reduceRight((sum, c) => Fn.add(Fn.mul(sum, x), c), 0n);
  // Lagrange coefficients at zero for a set of holders.
  const lagrange = (holders) =>
    holders.map((i) => holders.filter((j) => j !== i).reduce((l, j) => Fn.mul(l, Fn.mul(j, Fn.inv(Fn.create(j - i)))), 1n));
  const combine = (point, holders, share) =>
    holders
      .map((i, k) => point.multiply(share(i)).multiply(lagrange(holders)[k]))
      .reduce((a, b) => a.add(b))
      .toBytes();

  const { blinded } = K.blind(inv("0417"));
  const blindedPoint = p256.Point.fromBytes(blinded);
  const whole = K.evaluate(secretKey, publicKey, blinded).evaluated;

  // The two higher coefficients must be random and secret in real use.
  const share = (i) => at([Fn.create(BigInt(vectors.testKey.secretKey)), 123456789n, 987654321n], i);
  for (const holders of [[1n, 2n, 3n], [1n, 3n, 5n], [2n, 4n, 5n]]) {
    assert.deepEqual(combine(blindedPoint, holders, share), whole);
  }
  assert.notDeepEqual(combine(blindedPoint, [1n, 3n], share), whole);

  // The holders 1, 3 and 5 hand over: each splits its own share among five new holders.
  const old = [1n, 3n, 5n];
  const parts = old.map((i) => [share(i), 1111n * i, 2222n + i]);
  const newShare = (j) => old.reduce((sum, i, k) => Fn.add(sum, Fn.mul(lagrange(old)[k], at(parts[k], j))), 0n);
  for (const j of [1n, 2n, 3n, 4n, 5n]) assert.notEqual(newShare(j), share(j));
  assert.deepEqual(combine(blindedPoint, [2n, 3n, 4n], newShare), whole);
  assert.notDeepEqual(combine(blindedPoint, [2n, 4n], newShare), whole);
  // The public keys of the new shares still combine to the public key of the registry.
  assert.deepEqual(combine(BASE, [2n, 3n, 4n], newShare), publicKey);
  assert.deepEqual(combine(BASE, [1n, 3n, 5n], share), publicKey);
});

// --- The library against the RFC ---

test("RFC 9497, appendix A.3.2.1 and A.3.2.2", () => {
  const blindHex = "3338fa65ec36e0290022b48eb562889d89dbfa691d1cde91517fa222ed7ad364";
  const sk = K.fromHex("ca5d94c8807817669a51b196c34c1b7f8442fde4334a7121ae4736364312fca6");
  const pk = K.fromHex("03e17e70604bcabe198882c0a1f27a92441e774224ed9c702e51dd17038b102462");
  for (const [input, blinded, evaluated, proof, output] of [
    [
      "00",
      "02dd05901038bb31a6fae01828fd8d0e49e35a486b5c5d4b4994013648c01277da",
      "0209f33cab60cf8fe69239b0afbcfcd261af4c1c5632624f2e9ba29b90ae83e4a2",
      "e7c2b3c5c954c035949f1f74e6bce2ed539a3be267d1481e9ddb178533df4c2664f69d065c604a4fd953e100b856ad83804eb3845189babfa5a702090d6fc5fa",
      "0412e8f78b02c415ab3a288e228978376f99927767ff37c5718d420010a645a1",
    ],
    [
      "5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a",
      "03cd0f033e791c4d79dfa9c6ed750f2ac009ec46cd4195ca6fd3800d1e9b887dbd",
      "030d2985865c693bf7af47ba4d3a3813176576383d19aff003ef7b0784a0d83cf1",
      "2787d729c57e3d9512d3aa9e8708ad226bc48e0f1750b0767aaff73482c44b8d2873d74ec88aebd3504961acea16790a05c542d9fbff4fe269a77510db00abab",
      "771e10dcd6bcd3664e23b8f2a710cfaaa8357747c4a8cbba03133967b5c24f18",
    ],
  ]) {
    const got = p256_oprf.voprf.finalize(
      K.fromHex(input), K.fromHex(blindHex), K.fromHex(evaluated), K.fromHex(blinded), pk, K.fromHex(proof));
    assert.equal(K.toHex(got), "0x" + output);
    const e = p256_oprf.voprf.blindEvaluate(sk, pk, K.fromHex(blinded));
    assert.equal(K.toHex(e.evaluated), "0x" + evaluated);
  }
});
