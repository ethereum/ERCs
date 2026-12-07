# SPDX-License-Identifier: CC0-1.0
# Mutation check for check_signatures.mjs: each mutant weakens one rule of the Signature verification
# subsection, and the suite must fail for every one. Run from this directory: python3 mutants_check_signatures.py
import subprocess, sys, os
src = open('check_signatures.mjs').read()
V = "const profileVerify = (alg, sig, msg, pub) => verify(alg, sig, msg, pub);"
M = {
 'search: also accept prehash-sha512': (V, "const profileVerify = (alg, sig, msg, pub) => [verify(alg, sig, msg, pub), verify(alg, sig, msg, pub, { prehash: 'sha512' })].includes('valid') ? 'valid' : 'invalid';"),
 'search: also accept context ERC-8373': (V, "const profileVerify = (alg, sig, msg, pub) => [verify(alg, sig, msg, pub), verify(alg, sig, msg, pub, { context: 'ERC-8373' })].includes('valid') ? 'valid' : 'invalid';"),
 'search: also accept internal op': (V, "const profileVerify = (alg, sig, msg, pub) => { let iv = false; try { iv = alg.internal.verify(sig, msg, pub); } catch {} return iv || verify(alg, sig, msg, pub) === 'valid' ? 'valid' : 'invalid'; };"),
 'search: also accept hex-string message': (V, "const profileVerify = (alg, sig, msg, pub) => [verify(alg, sig, msg, pub), verify(alg, sig, new TextEncoder().encode(Buffer.from(msg).toString('hex')), pub)].includes('valid') ? 'valid' : 'invalid';"),
 'trust the declared message': ("  if (c.route === 'direct') {\n    msgHex = statementCA;", "  if (c.route === 'direct') {\n    msgHex = c.message_hex;"),
 'trust the envelope key': ("  if (rk.key !== c.public_key_hex) return { result: \"refuted: envelope key is not the role's key\", checks };", "  rk.key = c.public_key_hex;"),
 'ignore the by label (always own key)': ("    case 'predecessor_pq_key': {\n      const p = BINDINGS.get(c.statement.predecessor_content_address);", "    case 'predecessor_pq_key': {\n      const p = c.statement;"),
 'unknown role falls back to own key': ("    default: return { fail: `refuted: unknown role ${c.by}` };", "    default: return { key: c.statement.pq_pubkey };"),
 'missing revoked binding treated as refuted': ("      return t ? { key: t.pq_pubkey } : { fail: 'unverifiable: revoked binding not available' };", "      return t ? { key: t.pq_pubkey } : { fail: 'refuted: revoked binding not available' };"),
 'skip BIP-340 carrier signature': ("    if (!schnorrOk) return { result: 'refuted: carrier BIP-340 signature', checks };", ""),
 'skip carrier key = classical identity': ("    if (c.carrier.pubkey !== c.statement.secp256k1_pubkey) return { result: \"refuted: carrier key is not the statement's classical identity\", checks };", ""),
 'accept a detached digest for content': ("    if (sha(c.carrier.content) !== statementCA) return", "    if (sha(c.carrier.content) !== statementCA && c.carrier.binding_digest !== statementCA) return"),
 'read a supplied event id': ("const eventId = (c) => sha(", "const eventId = (c) => c.id ?? sha("),
 'companion: sign the hex text of the id': ("    msgHex = eventId(c.artifact);", "    msgHex = Buffer.from(eventId(c.artifact)).toString('hex');"),
 'companion: trust the declared message': ("    msgHex = eventId(c.artifact);", "    msgHex = c.message_hex;"),
 'companion: envelope key if binding missing': ("      const b = BINDINGS.get(c.in_force_content_address);", "      const b = BINDINGS.get(c.in_force_content_address) || { pq_pubkey: c.public_key_hex };"),
 'companion: missing binding treated as refuted': ("      return b ? { key: b.pq_pubkey } : { fail: 'unverifiable: in-force binding not available' };", "      return b ? { key: b.pq_pubkey } : { fail: 'refuted: in-force binding not available' };"),
}
ok = True
for name, (a, b) in M.items():
    if src.count(a) != 1: print('ANCHOR MISSING', name); ok = False; continue
    open('_mut.mjs', 'w').write(src.replace(a, b))
    r = subprocess.run(['node', '_mut.mjs', 'pq-key-binding-v1.signature-vectors.json'], capture_output=True, text=True)
    last = r.stdout.strip().splitlines()[-1] if r.stdout.strip() else r.stderr.strip().splitlines()[-1]
    killed = r.returncode != 0
    ok &= killed
    bads = [l.split('  ')[0][4:] for l in r.stdout.splitlines() if l.startswith('BAD')]
    print(f"{'KILLED ' if killed else 'SURVIVED'} {name:42} {last}  {bads[:3]}")
os.remove('_mut.mjs')
sys.exit(0 if ok else 1)
