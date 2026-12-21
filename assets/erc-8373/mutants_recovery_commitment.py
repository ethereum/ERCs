# SPDX-License-Identifier: CC0-1.0
"""Mutation check for recovery_commitment.py: each mutant weakens one rule of the encoding; the
vectors must make every mutant fail (a crash does not count as a kill)."""
import json, pathlib, types, sys
SRC = pathlib.Path(__file__).with_name("recovery_commitment.py").read_text()
VEC = json.load(open(pathlib.Path(__file__).with_name("recovery-commitment-vectors.json")))
MUTANTS = {
    "no_leaf_prefix":      ('sha(b"\\x00" + leaf_bytes)', 'sha(leaf_bytes)'),
    "no_node_prefix":      ('sha(b"\\x01" + l + r)', 'sha(l + r)'),
    "schema_unchecked":    ('leaf["schema"] == SCHEMA', 'True'),
    "extra_members_ok":    ('set(leaf) == MEMBERS', 'MEMBERS <= set(leaf)'),
    "agent_id_any_type":   ('isinstance(leaf["agent_id"], str) and DEC.fullmatch(leaf["agent_id"])', 'True'),
    "registry_any_case":   ('ADDR.fullmatch(leaf["registry"])', 'ADDR.fullmatch(leaf["registry"].lower())'),
    "registry_trailing_newline": ('ADDR.fullmatch(leaf["registry"])', 're.match(r"^0x[0-9a-f]{40}$", leaf["registry"])'),
    "epoch_unchecked":     ('if leaf["seed_epoch"] != record["seed_epoch"]: return F, "leaf_epoch", None', 'pass'),
    "not_canonical_ok":    ('jcs(leaf) != raw', 'False'),
    "duplicates_ok":       ('if len(ids) != len(set(ids)): return F, "duplicate_identity", None', 'pass'),
    "list_root_unchecked": ('if root != record["recovery_root"] or len(ids) != record["leaf_count"]: return F, "root_mismatch", None', 'pass'),
    "root_format_any":     ('if not (isinstance(record.get("recovery_root"), str) and HEX64.fullmatch(record["recovery_root"])): return F, "root_format", None', 'record = dict(record, recovery_root=record["recovery_root"].lower())'),
    "index_unbounded":     ('if index >= size: return False', 'pass'),
    "size_unchecked":      ('return sn == 0 and r == root', 'return r == root'),
    "missing_is_refuted":  ('return U, "proof_unavailable", None', 'return F, "proof_unavailable", None'),
    "pubkey_unchecked":    ('and leaf["pq_pubkey"] == b["pq_pubkey"])', ')'),
    "algorithm_unchecked": ('and leaf["algorithm"] == b["algorithm"] and', 'and'),
    "predecessor_unchecked": ('and leaf["predecessor_content_address"] == b["predecessor_content_address"]', ''),
    "identity_unchecked":  ('return (leaf["registry"] == identity["registry"] and leaf["agent_id"] == identity["agent_id"]', 'return (True'),
    "pubkey_length_unchecked": ('and len(leaf["pq_pubkey"]) == 2 * ALGORITHMS[leaf["algorithm"]])', ')'),
    "algorithm_unlisted_ok": ('and isinstance(leaf["algorithm"], str) and leaf["algorithm"] in ALGORITHMS', 'and isinstance(leaf["algorithm"], str)\n            and (ALGORITHMS.setdefault(leaf["algorithm"], len(leaf["pq_pubkey"]) // 2) or True)'),
    "pubkey_any_case":     ('LOWHEX.fullmatch(leaf["pq_pubkey"])', 'LOWHEX.fullmatch(leaf["pq_pubkey"].lower())'),
    "unsorted_leaves":     ('sorted((jcs(l) for l in leaves), key=leaf_hash)', '[jcs(l) for l in leaves]'),
}
def run(src):
    m = types.ModuleType("rc"); exec(compile(src, "rc", "exec"), m.__dict__)
    killed, crash = None, None
    for c in VEC["cases"]:
        try: got = m.run_case(c)
        except Exception as e: crash = crash or (c["case_id"], type(e).__name__); continue
        if got != (c["expected_evidence"], c["expected_reason"]): return c["case_id"], None
    return None, crash
assert run(SRC) == (None, None), "unmutated checker must pass every case"
survived = 0
for name, (a, b) in MUTANTS.items():
    assert SRC.count(a) == 1, f"{name}: anchor not unique"
    killer, crash = run(SRC.replace(a, b))
    tag = "KILLED  " if killer else ("CRASHED " if crash else "SURVIVED")
    survived += killer is None
    print(f"{tag} {name:22} {killer or (crash[0] if crash else '')}")
print(f"{len(MUTANTS) - survived}/{len(MUTANTS)} mutants killed by a wrong result")
sys.exit(1 if survived else 0)
