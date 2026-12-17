# SPDX-License-Identifier: CC0-1.0
# Negative checks for the verifier binding in check_lean_sphincs.mjs: each tampered results file must fail the run.
# Run from this directory: python3 -I oracle_binding_negatives.py
import copy, json, subprocess, sys
VEC, ORA = 'lean_sphincs.v1.vectors.json', 'lean_sphincs.v1.verify-results.json'
base = json.load(open(ORA))
V0 = next(iter(base['verifiers']))
def run(doc, *extra):
    open('_ora.json', 'w').write(json.dumps(doc))
    r = subprocess.run(['node', 'check_lean_sphincs.mjs', VEC, '--oracle', '_ora.json', *extra], capture_output=True, text=True)
    return r.returncode, r.stdout + r.stderr
cases = []
d = copy.deepcopy(base); del d['entries'][0]['verifiers'];                      cases.append(('a result with no verifier', d, (), 'BAD-ORACLE'))
d = copy.deepcopy(base); d['entries'][0]['verifiers'] = ['unknown@0'];           cases.append(('a result naming an unknown verifier', d, (), 'BAD-ORACLE'))
d = copy.deepcopy(base); e = copy.deepcopy(d['entries'][0]); e['result'] = 'false' if e['result'] == 'true' else 'true'
e['verifiers'] = [V0]; d['entries'].append(e);                                    cases.append(('two results for the same inputs disagree', d, (), 'verifiers disagree'))
d = copy.deepcopy(base); d['verifiers']['other@1'] = {'implementation': 'x', 'commit': 'y'}
cases.append(('a required verifier with no results', d, ('--require-verifier', 'other@1'), 'NOT RUN: no result from other@1'))
d = copy.deepcopy(base); k0 = {x: d['entries'][0][x] for x in ('pk', 'msg', 'sig_sha256')}
for e in d['entries']:
    if all(e[x] == k0[x] for x in k0): e['sig_len'] = 7739   # every copy of those inputs (B2 verify and B sign self-verify)
cases.append(('a result recorded for another signature length', d, (), 'NOT RUN'))
fail = 0
for name, doc, extra, marker in cases:
    rc, out = run(doc, *extra)
    ok = rc != 0 and marker in out
    fail += not ok
    print(f"{'killed ' if ok else 'SURVIVED'} {name}  (exit {rc})")
rc, out = run(base)
print(f"{'ok     ' if rc == 0 else 'BROKEN '} unmodified results file (exit {rc})")
import os; os.remove('_ora.json')
sys.exit(1 if fail or rc else 0)
