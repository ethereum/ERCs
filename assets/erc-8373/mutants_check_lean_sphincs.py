# SPDX-License-Identifier: CC0-1.0
# Mutation check for check_lean_sphincs.mjs. Each mutant breaks one rule of the profile (§4.1-§4.3),
# and the vectors must catch it. A kill is classified by what caught it:
#   VERDICT  a case flipped between accepted and refused, on a real verifier result (noble or the oracle)
#   REASON   still refused, only for another reason (defence in depth: another check also refuses)
#   NOT-RUN  caught only because the mutant asked for a leanSPHINCS result the oracle does not hold
#   SURVIVED nothing caught it
# Only VERDICT counts as a kill. NOT-RUN checks are written to mutant-requests.txt, for a real verifier.
# Run from this directory: python3 -I mutants_check_lean_sphincs.py
import subprocess, sys, os, re
SRC = open('check_lean_sphincs.mjs').read()
VEC, ORA = 'lean_sphincs.v1.vectors.json', 'lean_sphincs.v1.verify-results.json'
LSV = "if (alg === 'leanSPHINCS-v1') return lsVerify(lsKey(pk), lsMsg(m), sig, label, expect);"
M = {
 'forgot the tag': (LSV, "if (alg === 'leanSPHINCS-v1') return lsVerify(lsKey(pk), m, sig, label, expect);"),
 'tag without the 0x00 separator': (LSV, "if (alg === 'leanSPHINCS-v1') return lsVerify(lsKey(pk), H(utf8(LS_TAG), m), sig, label, expect);"),
 'tries tagged and untagged': (LSV, "if (alg === 'leanSPHINCS-v1') { const t = lsVerify(lsKey(pk), lsMsg(m), sig, label, expect); return t === 'valid' ? t : lsVerify(lsKey(pk), m, sig, label, expect); }"),
 # Section 8's message negatives that cannot exist as signatures (leanSPHINCS signs exactly 32 bytes, no context):
 # they are verifier-side derivations of the 32-byte message, so each is a mutant here.
 'msg as 64-character hex text': (LSV, "if (alg === 'leanSPHINCS-v1') return lsVerify(lsKey(pk), H(utf8(LS_TAG), Buffer.from([0]), utf8(hx(m))), sig, label, expect);"),
 'FIPS 205 framing prepended': (LSV, "if (alg === 'leanSPHINCS-v1') return lsVerify(lsKey(pk), H(utf8(LS_TAG), Buffer.from([0]), Buffer.from([0, 0]), m), sig, label, expect);"),
 'a context string': (LSV, "if (alg === 'leanSPHINCS-v1') return lsVerify(lsKey(pk), H(utf8(LS_TAG), Buffer.from([0]), Buffer.from([7]), utf8('erc8373'), m), sig, label, expect);"),
 'PK.root || PK.seed': ("const lsKey = (k) => k;", "const lsKey = (k) => Buffer.concat([k.subarray(16), k.subarray(0, 16)]);"),
 'continuity under the new binding': ("return p ? { binding: p, m: CA(subj) }", "return p ? { binding: subj, m: CA(subj) }"),
 "continuity under the new statement's algorithm": ("return p ? { binding: p, m: CA(subj) }", "return p ? { binding: { ...p, algorithm: subj.algorithm }, m: CA(subj) }"),
 'tries every family': (LSV, "if (alg === 'leanSPHINCS-v1') { try { if (slh_dsa_sha2_128s.verify(sig, m, pk) || ml_dsa65.verify(sig, m, pk)) return 'valid'; } catch {} return lsVerify(lsKey(pk), lsMsg(m), sig, label, expect); }"),
 'companion ignores issued_at': ("s.secp256k1_pubkey === subj.subject && s.bound_at <= subj.issued_at", "s.secp256k1_pubkey === subj.subject"),
 "terminal under the identity's latest binding": ("const t = BY_CA.get(subj.authority_binding);", "const t0 = BY_CA.get(subj.authority_binding); const t = t0 && [...BY_CA.values()].filter((s) => isBinding(s) && s.secp256k1_pubkey === t0.secp256k1_pubkey).sort((a, b) => a.bound_at - b.bound_at).pop();"),
 'terminal route without the terminal message': ("return t ? { binding: t, m: termMsg(CA(subj)) }", "return t ? { binding: t, m: CA(subj) }"),
 'revocation under the revoking statement': ("return r ? { binding: r, m: CA(subj) }", "return r ? { binding: { ...r, pq_pubkey: V.keys.leanSPHINCS['ls-other'] }, m: CA(subj) }"),
 'no member-format check': ("const memberFormatOk = (s) => ", "const memberFormatOk = (s) => true || "),
 'family name or unknown tag read as leanSPHINCS-v1': [
   ("const memberFormatOk = (s) => s.algorithm in ROWS && new RegExp(`^[0-9a-f]{${ROWS[s.algorithm]}}$`)", "const memberFormatOk = (s) => (s.algorithm in ROWS || String(s.algorithm).startsWith('leanSPHINCS')) && new RegExp(`^[0-9a-f]{${ROWS[s.algorithm] ?? 64}}$`)"),
   (LSV, LSV.replace("alg === 'leanSPHINCS-v1'", "String(alg).startsWith('leanSPHINCS')"))],
 'no signature-length check': ("  if (sig.length !== 7740) return 'refuted: signature length ' + sig.length;\n", ""),
}
REQ, rows, ok, EMITTED, NRALL = [], [], True, {}, []
for name, pairs in M.items():
    pairs = pairs if isinstance(pairs, list) else [pairs]
    if any(SRC.count(a) != 1 for a, _ in pairs): print('ANCHOR MISSING', name); ok = False; continue
    mut = SRC
    for a, b in pairs: mut = mut.replace(a, b)
    open('_mut.mjs', 'w').write(mut)
    r = subprocess.run(['node', '_mut.mjs', VEC, '--oracle', ORA, '--emit-requests', '_req.txt'], capture_output=True, text=True)
    EMITTED[name] = [l.split() for l in open('_req.txt') if l.startswith('verify-expect ')]
    lines = r.stdout.splitlines()
    bad = [l for l in lines if l.startswith('BAD')]
    nr = [l for l in lines if l.startswith('NOT RUN')]
    accepted = lambda t: t.split('  ')[2].startswith('valid')
    flips = [l for l in bad if accepted(l) != l.endswith('(expected valid)')]
    kind = 'VERDICT' if flips else 'REASON' if bad else 'NOT-RUN' if nr else 'SURVIVED'
    if r.returncode == 0 and kind != 'SURVIVED': kind += '?exit0'
    ids = [l.split('  ')[1] for l in (flips or bad or nr)][:4]
    print(f"{kind:9} {name:48} {ids}" + (f"  NOT RUN {len(nr)}" if nr else ""))
    NRALL.extend((name, l) for l in nr)
    rows.append((name, kind))
    for l in nr:
        m = re.search(r'pk (\w+) msg (\w+) sig (\w+)', l)
        REQ.append(f"{name}: {l.split('  ')[1]} ({m.group(0) if m else ''})")
os.remove('_mut.mjs'); os.remove('_req.txt')
# A mutant killed on a verdict can still ask for leanSPHINCS results nobody recorded. They do not change its kill, but
# they are reported, never hidden (found by pipavlo82's replay at 827feb89).
_key = lambda l: (lambda m: m.group(0) if m else l)(re.search(r'pk (\w+) msg (\w+) sig (\w+)', l))
print(f"NOT RUN results inside killed mutants: {len(NRALL)} across {len({_key(l) for _, l in NRALL})} distinct inputs, "
      f"in {len({n for n, _ in NRALL})} mutants (the kills above do not depend on them)")
# For every NOT-RUN mutant: the leanSPHINCS checks it asked for that have no recorded result, as verify-expect lines
# for a real verifier. A wrongly derived message must not verify, so each is expected false.
import json, hashlib
O = json.load(open(ORA))['entries']
have = {(e['pk'], e['msg'], e['sig_sha256']) for e in O}
out, seen = [], set()
for name, kind in rows:
    if not kind.startswith('NOT-RUN'): continue
    slug = re.sub(r'[^a-z0-9]+', '-', name.lower()).strip('-')
    for _, label, pk, msg, sig, _want in EMITTED[name]:
        k = (pk, msg, hashlib.sha256(bytes.fromhex(sig)).hexdigest())
        if k in have or k in seen: continue
        seen.add(k); out.append(f'verify-expect mut-{slug}-{label} {pk} {msg} {sig} false')
if out:   # only when some mutant still needs a real verifier's result
    open('mutant-requests.txt', 'w').write(f'count {len(out)}\n' + '\n'.join(out) + '\n')
    print(f'mutant-requests.txt: {len(out)} verify-expect lines (expected false) for a real verifier')
killed = sum(k == 'VERDICT' for _, k in rows)
print(f"{killed}/{len(rows)} killed on a verdict; {sum(k=='REASON' for _,k in rows)} reason-only; {sum(k=='NOT-RUN' for _,k in rows)} need a leanSPHINCS result; {sum(k=='SURVIVED' for _,k in rows)} survived")
open('mutant-not-run.txt', 'w').write('\n'.join(REQ) + ('\n' if REQ else ''))
# Declared defence in depth: removing our length check leaves the case refused by the leanSPHINCS decoder
# (wrong_length on Forge, B2 and B3). It must stay REASON; anything weaker fails the run.
DEPTH = {'no signature-length check'}
good = all(k == 'VERDICT' or (n in DEPTH and k == 'REASON') for n, k in rows)
print('defence in depth (refused by the decoder too):', sorted(DEPTH))
sys.exit(0 if ok and good else 1)
