#!/usr/bin/env node
// Test fixtures only. Run with Node.js 24.14 or later. Use --generate to print the JSON.
const assert = require('node:assert/strict');
const { createHash, createPrivateKey, createPublicKey } = require('node:crypto');

function publicKeyHash(seed) {
  // PKCS#8 header for an ML-DSA-65 private key represented by its 32-byte seed.
  const header = '3034020100300b060960864801650304031204228020';
  assert.match(seed, /^[0-9a-f]{64}$/);
  const key = createPrivateKey({ key: Buffer.from(header + seed, 'hex'), type: 'pkcs8', format: 'der' });
  const { pub } = createPublicKey(key).export({ format: 'jwk' });
  const raw = Buffer.from(pub, 'base64url');
  assert.equal(raw.length, 1952);
  return createHash('sha256').update(raw).digest('hex');
}

const vectors = require('./vectors.json').map(v => ({
  mnemonic: v.mnemonic,
  passphrase: v.passphrase,
  wallet_identifier_display: v.wallet_identifier.slice(0, 8),
  cases: v.keys.filter(k => k.scheme === 'ML-DSA-65').map(k => ({
    path: k.path,
    public_key_sha256: publicKeyHash(k.input_values.seed),
  })),
}));

const output = {
  status: 'Test only. SLIP-XXXX is literal ASCII. Never use these public mnemonics for funds.',
  scheme: 'ML-DSA-65',
  path_format: 'One string per label through the key index. Append the label "seed" for key generation.',
  public_key_encoding: 'SHA-256 of the 1952 raw public key bytes, in lowercase hex.',
  vectors,
};

if (process.argv[2] === '--generate') {
  console.log(JSON.stringify(output, null, 2));
} else {
  assert.deepEqual(output, require('./public-keys.json'));
  console.log(`${vectors.flatMap(v => v.cases).length} ML-DSA-65 public key hashes match`);
}
