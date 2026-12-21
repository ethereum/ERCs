// SPDX-License-Identifier: CC0-1.0
// Generates the `bindings`, `by` labels and `negative_cases` of pq-key-binding-v1.signature-vectors.json.
// Synthetic signatures use TEST KEYS derived from a public seed; they are not deployment keys.
//   node gen_signature_negatives.mjs pq-key-binding-v1.signature-vectors.json pq-key-binding-v0.revocation.json
import fs from 'node:fs';
import { createHash } from 'node:crypto';
import { slh_dsa_sha2_192s } from '@noble/post-quantum/slh-dsa.js';
import { ml_dsa65 } from '@noble/post-quantum/ml-dsa.js';
import { sha512 } from '@noble/hashes/sha2.js';

const [vecPath, revPath] = process.argv.slice(2);
const fx = JSON.parse(fs.readFileSync(vecPath, 'utf8'));
const rev = JSON.parse(fs.readFileSync(revPath, 'utf8'));
const toHex = (b) => Buffer.from(b).toString('hex');
const seed = (label, n) => Buffer.concat([0, 1].map((i) => createHash('sha512').update(`ERC-8373 TEST KEY ${i}: ${label}`).digest())).subarray(0, n);

// Roles, as the published records label them.
const BY = { 'slh-genesis-possession': null, 'slh-rotation-continuity': 'predecessor_pq_key', 'slh-rotation-possession': 'self',
  'slh-revocation-authorization': 'revoked_binding_pq_key', 'ml-binding-carrier-nostr': null };
for (const c of fx.cases) { if (!(c.id in BY)) throw new Error('no role for ' + c.id); if (BY[c.id]) c.by = BY[c.id]; else delete c.by; }
fx.bindings = [{ note: 'the binding revoked by slh-revocation-authorization (pq-key-binding-v0.revocation.json)', statement: rev.binding.statement }];

const msg = createHash('sha256').update('ERC-8373 synthetic negative message').digest();
const neg = [];
for (const [name, alg, seedLen] of [['ML-DSA-65', ml_dsa65, 32], ['SLH-DSA-SHA2-192s', slh_dsa_sha2_192s, 72]]) {
  const { publicKey, secretKey } = alg.keygen(seed(name, seedLen));
  const control = alg.sign(msg, secretKey);
  const variants = {
    prehash_sha512: alg.prehash(sha512).sign(msg, secretKey),
    context: alg.sign(msg, secretKey, { context: new TextEncoder().encode('ERC-8373') }),
    hex_message: alg.sign(new TextEncoder().encode(toHex(msg)), secretKey),
    internal: alg.internal.sign(msg, secretKey),
  };
  for (const [variant, sig] of Object.entries(variants))
    neg.push({ id: `synthetic-${name}-${variant}`, kind: 'synthetic_signature', algorithm: name, variant,
      note: `A signature validly made with a TEST KEY under the forbidden ${variant} variant; pure verification with an empty context must refuse it. The control signature by the same key must verify.`,
      public_key_hex: toHex(publicKey), message_hex: toHex(msg), control_signature_hex: toHex(control), signature_hex: toHex(sig), expect: 'invalid' });
}
const cont = fx.cases.find((c) => c.id === 'slh-rotation-continuity');
const poss = fx.cases.find((c) => c.id === 'slh-rotation-possession');
neg.push(
  { id: 'envelope-key-is-not-the-role-key', base: 'slh-rotation-continuity',
    note: "The envelope names the new key for the continuity role. The role's key is the predecessor's; the envelope's key is never used.",
    override: { public_key_hex: poss.public_key_hex }, expect: "refuted: envelope key is not the role's key" },
  { id: 'role-swap-continuity-signature-as-possession', base: 'slh-rotation-continuity',
    note: "The continuity signature presented under the possession role. The role's key is then the new key, and the predecessor's signature does not verify under it.",
    override: { by: 'self', public_key_hex: poss.public_key_hex }, expect: 'invalid' },
  { id: 'unknown-role-label', base: 'slh-rotation-continuity',
    note: 'A `by` label outside the profile is refused; the verifier does not try the known roles in turn.',
    override: { by: 'owner_key' }, expect: 'refuted: unknown role owner_key' },
  { id: 'revoked-binding-not-available', base: 'slh-revocation-authorization',
    note: 'The revoked binding cannot be resolved, so its key cannot be authenticated.',
    override: { statement: { ...fx.cases.find((c) => c.id === 'slh-revocation-authorization').statement, revokes_content_address: '00'.repeat(32) } },
    expect: 'unverifiable: revoked binding not available' },
  { id: 'declared-message-is-informative', base: 'slh-genesis-possession',
    note: 'The declared message disagrees with the statement. The verifier recomputes the message and ignores the declaration.',
    override: { message_hex: 'ff'.repeat(32) }, expect: 'valid (declaration ignored)' },
  { id: 'supplied-event-id-is-not-read', base: 'ml-binding-carrier-nostr',
    note: 'The carrier supplies an `id` member that is wrong. The id is recomputed from the preimage; the supplied one is never read.',
    override: { carrier: { id: 'ee'.repeat(32) } }, expect: 'valid' },
  { id: 'detached-digest-does-not-replace-content', base: 'ml-binding-carrier-nostr',
    note: "The carrier's content is altered and a detached digest equal to the statement's content-address is supplied. The content relation fails; the digest does not replace it.",
    override: { carrier: { content: '{}', binding_digest: 'from-statement' } }, expect: 'refuted: carrier content is not JCS(statement)' },
  { id: 'carrier-bip340-signature-invalid', base: 'ml-binding-carrier-nostr',
    note: "The carrier's key is the statement's classical identity, but its BIP-340 signature is altered.",
    override: { carrier: { sig: 'MUTATED' } }, expect: 'refuted: carrier BIP-340 signature' },
  { id: 'carrier-signed-by-another-classical-key', base: 'ml-binding-carrier-nostr',
    note: "The carrier names a classical key other than the statement's classical identity.",
    override: { carrier: { pubkey: '11'.repeat(32) } }, expect: "refuted: carrier key is not the statement's classical identity" },
);
// The detached digest placeholder is the real statement's content-address.
const ml = fx.cases.find((c) => c.id === 'ml-binding-carrier-nostr');
const jcs = (o) => '{' + Object.keys(o).sort().map((k) => JSON.stringify(k) + ':' + JSON.stringify(o[k])).join(',') + '}';
neg.find((n) => n.id === 'detached-digest-does-not-replace-content').override.carrier.binding_digest = createHash('sha256').update(jcs(ml.statement)).digest('hex');
const sigCase = neg.find((n) => n.id === 'carrier-bip340-signature-invalid');
sigCase.override.carrier.sig = (ml.carrier.sig[0] === '0' ? '1' : '0') + ml.carrier.sig.slice(1);
fx.negative_cases = neg;
fs.writeFileSync(vecPath, JSON.stringify(fx, null, 2) + '\n');
console.log(`wrote ${neg.length} negative cases, ${fx.bindings.length} binding(s), by labels on ${fx.cases.filter((c) => c.by).length} cases`);
