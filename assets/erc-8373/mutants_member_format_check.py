# SPDX-License-Identifier: CC0-1.0
# Mutation check for member_format_check.py: each mutant weakens one member-format rule (decision D3),
# and the vectors must fail for every one. Run from this directory: python3 mutants_member_format_check.py
import subprocess, sys, os
src = open('member_format_check.py').read()
M = {
  'address requires EIP-55 checksum case': ('ADDRESS = re.compile(r"0x[0-9a-fA-F]{40}")', 'ADDRESS = re.compile(r"0x(?=[0-9a-f]*[A-F])[0-9a-fA-F]{40}")'),
  'address prefix case-insensitive': ('ADDRESS = re.compile(r"0x[0-9a-fA-F]{40}")', 'ADDRESS = re.compile(r"0[xX][0-9a-fA-F]{40}")'),
  'address prefix optional': ('ADDRESS = re.compile(r"0x[0-9a-fA-F]{40}")', 'ADDRESS = re.compile(r"(?:0x)?[0-9a-fA-F]{40}")'),
  'x-only any case': ('XONLY = re.compile(r"[0-9a-f]{64}")', 'XONLY = re.compile(r"[0-9a-fA-F]{64}")'),
  'x-only prefix allowed': ('XONLY = re.compile(r"[0-9a-f]{64}")', 'XONLY = re.compile(r"(?:0x)?[0-9a-f]{64}")'),
  'compressed key accepted': ('XONLY = re.compile(r"[0-9a-f]{64}")', 'XONLY = re.compile(r"(?:0[23])?[0-9a-f]{64}")'),
  'pq_pubkey any case': ('LOWHEX = re.compile(r"(?:[0-9a-f]{2})+")', 'LOWHEX = re.compile(r"(?:[0-9a-fA-F]{2})+")'),
  'pq_pubkey prefix allowed': ('LOWHEX = re.compile(r"(?:[0-9a-f]{2})+")', 'LOWHEX = re.compile(r"(?:0x)?(?:[0-9a-f]{2})+")'),
  'pq_pubkey length not checked': ('and len(p) == 2 * ALGORITHMS[st["algorithm"]]', ''),
  'algorithm not checked': ('        if st["algorithm"] not in ALGORITHMS:\n            return bad("algorithm")\n', '        ALGORITHMS.setdefault(st["algorithm"], len(st["pq_pubkey"]) // 2)\n'),
  'algorithm not required': ('("secp256k1_pubkey", "pq_pubkey", "algorithm")', '("secp256k1_pubkey", "pq_pubkey")'),
  'times may be strings': ('        if m in st and not _int(st[m]):', '        if m in st and not (_int(st[m]) or isinstance(st[m], str)):'),
  'activated_at not checked': ('for m in ("bound_at", "activated_at"):', 'for m in ("bound_at",):'),
  'rotation_index sign not checked': ('and st["rotation_index"] >= 0', ''),
  'content addresses any case': ('DIGEST = re.compile(r"[0-9a-f]{64}")', 'DIGEST = re.compile(r"[0-9a-fA-F]{64}")'),
  'content addresses prefix allowed': ('DIGEST = re.compile(r"[0-9a-f]{64}")', 'DIGEST = re.compile(r"(?:0x)?[0-9a-f]{64}")'),
  'revocation classical key not required': ('("secp256k1_pubkey", "revokes_content_address") if kind', '("revokes_content_address",) if kind'),
  'unknown members refused': ('    return "admit"\n\ndef statements', '    if set(st) - {"schema","profile","secp256k1_pubkey","pq_pubkey","algorithm","bound_at","activated_at","rotation_index","predecessor_content_address","revokes_content_address","reason","subject"}:\n        return bad("unknown")\n    return "admit"\n\ndef statements'),
}
ok = True
for name, (a, b) in M.items():
    if src.count(a) != 1: print('ANCHOR MISSING', name); ok = False; continue
    open('_mut.py', 'w').write(src.replace(a, b))
    r = subprocess.run([sys.executable, '-I', '_mut.py', 'pq-key-binding-v1.member-format-vectors.json'], capture_output=True, text=True)
    killed = r.returncode != 0
    ok &= killed
    fails = [l.split(' -> ')[0][5:] for l in r.stdout.splitlines() if l.startswith('FAIL')]
    print(f"{'KILLED ' if killed else 'SURVIVED'} {name:42} {fails[:2]}")
os.remove('_mut.py')
sys.exit(0 if ok else 1)
