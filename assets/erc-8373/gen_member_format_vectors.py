# SPDX-License-Identifier: CC0-1.0
# Regenerates pq-key-binding-v1.member-format-vectors.json from the published statements in
# pq-key-binding-v1.canonicalization-vectors.json (deterministic). Run from this directory.
import json, copy
canon = json.load(open('pq-key-binding-v1.canonicalization-vectors.json'))
pub = {c['id']: json.loads(bytes.fromhex(c['statement_hex'])) for c in canon['cases'] if c['id'].startswith('published_')}
slh = pub['published_kya-l4-pq-key-binding-v0-slh-dsa']; ml = pub['published_invinoveritas-pq-key-binding-v1-live']
rot = pub['published_kya-l4-pq-key-binding-v0-rotation-1-slh-dsa']; rev = pub['published_kya-key-revocation-v0-of-example']
agent = pub['published_kya-per-agent-binding-v0-nested-subject']
cases = []
def add(id_, base, change, expect, note):
    st = copy.deepcopy(base)
    for k, v in change.items():
        if v is None: st.pop(k, None)
        else: st[k] = v
    cases.append({"id": id_, "note": note, "statement": st, "expect": expect})
for k, st in pub.items(): add(k, st, {}, "admit", "published statement, unchanged")
R = lambda m: f"reject:malformed_member:{m}"
addr = slh['secp256k1_pubkey']
add("address_lowercase_admit", slh, {"secp256k1_pubkey": addr.lower()}, "admit", "an address in lowercase is admitted: EIP-55 mixed case is not required (the live per-agent binding is lowercase)")
add("unknown_member_admit", slh, {"x_note": "not read"}, "admit", "members the profile does not define are not read by this check")
add("address_0X_prefix", slh, {"secp256k1_pubkey": "0X" + addr[2:]}, R("secp256k1_pubkey"), "the address prefix is 0x")
add("address_no_prefix", slh, {"secp256k1_pubkey": addr[2:]}, R("secp256k1_pubkey"), "40 hex digits without 0x is neither form")
add("address_39_digits", slh, {"secp256k1_pubkey": addr[:-1]}, R("secp256k1_pubkey"), "an address is 20 bytes")
add("xonly_uppercase", ml, {"secp256k1_pubkey": ml['secp256k1_pubkey'].upper()}, R("secp256k1_pubkey"), "an x-only key is lowercase hex")
add("xonly_0x_prefix", ml, {"secp256k1_pubkey": "0x" + ml['secp256k1_pubkey']}, R("secp256k1_pubkey"), "an x-only key has no prefix")
add("compressed_sec1_key", ml, {"secp256k1_pubkey": "02" + ml['secp256k1_pubkey']}, R("secp256k1_pubkey"), "a 33-byte compressed key is not an admitted form")
add("pq_pubkey_uppercase", slh, {"pq_pubkey": slh['pq_pubkey'].upper()}, R("pq_pubkey"), "pq_pubkey is lowercase hex")
add("pq_pubkey_0x_prefix", slh, {"pq_pubkey": "0x" + slh['pq_pubkey']}, R("pq_pubkey"), "pq_pubkey has no prefix")
add("pq_pubkey_0x_prefix_same_length", slh, {"pq_pubkey": "0x" + slh['pq_pubkey'][:-2]}, R("pq_pubkey"), "a prefixed value of the right total length is still refused: the prefix is the fault, not the length")
add("pq_pubkey_length_of_other_algorithm", slh, {"algorithm": "ML-DSA-65"}, R("pq_pubkey"), "a 48-byte SLH-DSA key labelled ML-DSA-65 (1952 bytes)")
add("pq_pubkey_odd_length", slh, {"pq_pubkey": slh['pq_pubkey'][:-1]}, R("pq_pubkey"), "half a byte short")
add("algorithm_unknown", slh, {"algorithm": "SPHINCS+-192s"}, R("algorithm"), "a pre-standard name is not an admitted identifier")
add("algorithm_missing", slh, {"algorithm": None}, R("algorithm"), "a binding statement requires algorithm")
add("bound_at_string", slh, {"bound_at": str(slh['bound_at'])}, R("bound_at"), "bound_at is an integer, not a decimal string")
add("activated_at_string", slh, {"activated_at": "1785500000"}, R("activated_at"), "activated_at is an integer")
add("rotation_index_negative", rot, {"rotation_index": -1}, R("rotation_index"), "rotation_index is non-negative")
add("predecessor_uppercase", rot, {"predecessor_content_address": rot['predecessor_content_address'].upper()}, R("predecessor_content_address"), "content addresses are lowercase hex")
add("predecessor_0x_prefix", rot, {"predecessor_content_address": "0x" + rot['predecessor_content_address']}, R("predecessor_content_address"), "content addresses have no prefix")
add("revokes_0x_prefix", rev, {"revokes_content_address": "0x" + rev['revokes_content_address']}, R("revokes_content_address"), "content addresses have no prefix")
add("revocation_missing_classical", rev, {"secp256k1_pubkey": None}, R("secp256k1_pubkey"), "a revocation requires the classical identity")
out = {"facet": "pq_key_binding.v1/member-formats", "description": "Member forms a binding or revocation statement must use (decision D3). Published statements come from pq-key-binding-v1.canonicalization-vectors.json; every other case changes one member of one of them.", "checker": "member_format_check.py", "cases": cases}
json.dump(out, open('pq-key-binding-v1.member-format-vectors.json', 'w'), indent=2); open('pq-key-binding-v1.member-format-vectors.json','a').write('\n')
print(len(cases))
