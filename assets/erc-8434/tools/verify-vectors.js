#!/usr/bin/env node
// Recomputes every value in vectors/aid-vectors.json from its inputs and reports mismatches.
//   node tools/verify-vectors.js [path/to/aid-vectors.json]
// Needs only `ethers` (v6). The IAIDRegistry interface id is derived from the function signatures in
// contracts/interfaces/IAIDRegistry.sol, so no compiler or build artefact is required.
const fs = require("fs");
const path = require("path");
const { ethers } = require("ethers");
const { canonicalize } = require("./jcs");

const here = __dirname;
// assets layout: <assets>/tools, <assets>/vectors, <assets>/contracts; source repository: tools/, assets/erc-aid/{vectors,contracts}
const base = fs.existsSync(path.join(here, "..", "vectors")) ? path.join(here, "..") : path.join(here, "..", "assets", "erc-aid");
const vecPath = process.argv[2] || path.join(base, "vectors", "aid-vectors.json");
const V = JSON.parse(fs.readFileSync(vecPath, "utf8"));
const abi = ethers.AbiCoder.defaultAbiCoder();
let fails = 0;
function check(name, expected, actual) {
  const ok = String(expected).toLowerCase() === String(actual).toLowerCase();
  if (!ok) fails++;
  console.log(`${ok ? "ok  " : "FAIL"} ${name}${ok ? "" : `\n     expected ${expected}\n     computed ${actual}`}`);
}

// 1. facetType keys: keccak256(utf8(facetType))
for (const [t, k] of Object.entries(V.facetTypeKeys)) check(`facetTypeKey ${t}`, k, ethers.keccak256(ethers.toUtf8Bytes(t)));

// 2. AID Document: JCS serialisation and keccak256 digest
const jcs = canonicalize(V.aidDocument.document);
check("aidDocument.jcs", V.aidDocument.jcs, jcs);
check("aidDocument.digest", V.aidDocument.digest, ethers.keccak256(ethers.toUtf8Bytes(jcs)));

// 3. EIP-712 Bind digest, domain separator, type hash
const e = V.eip712Bind;
check("eip712Bind.bindTypehash", e.bindTypehash, ethers.keccak256(ethers.toUtf8Bytes("Bind(address anchor,address registry,uint256 agentId,uint256 nonce,uint256 deadline)")));
check("eip712Bind.domainSeparator", e.domainSeparator, ethers.TypedDataEncoder.hashDomain(e.domain));
check("eip712Bind.digest", e.digest, ethers.TypedDataEncoder.hash(e.domain, e.types, e.message));

// 4. ERC-8419 `account` subject for the anchor
const s = V.erc8419Subject;
const subjectTypeHash = ethers.keccak256(ethers.toUtf8Bytes(s.subjectType));
const subjectData = abi.encode(["uint256", "address"], [V.inputs.chainId, V.inputs.anchor]);
check("erc8419Subject.subjectTypeHash", s.subjectTypeHash, subjectTypeHash);
check("erc8419Subject.subjectData", s.subjectData, subjectData);
check("erc8419Subject.subjectKey", s.subjectKey, ethers.keccak256(abi.encode(["bytes32", "bytes"], [subjectTypeHash, subjectData])));

// 5. IAIDRegistry interface id: XOR of the selectors of every external function in the interface source
const src = fs.readFileSync(path.join(base, "contracts", "interfaces", "IAIDRegistry.sol"), "utf8");
const body = src.slice(src.indexOf("interface IAIDRegistry"));
const sigs = [];
for (const m of body.matchAll(/function\s+(\w+)\s*\(([^)]*)\)/g)) {
  const params = m[2].split(",").map((p) => p.trim()).filter(Boolean).map((p) => p.replace(/\s+(calldata|memory|storage)\s+/, " ").split(/\s+/)[0]);
  sigs.push(`${m[1]}(${params.join(",")})`);
}
let id = 0n;
for (const sig of sigs) id ^= BigInt(ethers.id(sig).slice(0, 10));
check(`interfaceId.IAIDRegistry (${sigs.length} functions)`, V.interfaceId.IAIDRegistry, "0x" + id.toString(16).padStart(8, "0"));

// 6. Commitment-log profile (section 7): tag, entryHash and head for every entry under each hash function listed
if (V.commitmentLog) {
  const c = V.commitmentLog;
  const t = c.tagInputs;
  const tag = ethers.keccak256(abi.encode(["string", "string", "uint64", "uint64"], [t.subject, t.facetType, t.from, t.until]));
  const H = { keccak256: ethers.keccak256, sha256: ethers.sha256 };
  for (const e of c.entries) check(`commitmentLog.tag position ${e.position}`, e.tag, tag);
  for (const [alg, rows] of Object.entries(c.heads)) {
    let head = ethers.ZeroHash;
    c.entries.forEach((e, i) => {
      const entryHash = H[alg](ethers.concat([e.tag, e.content, e.supersedes]));
      head = H[alg](ethers.concat([head, entryHash]));
      check(`commitmentLog.${alg} entryHash position ${e.position}`, rows[i].entryHash, entryHash);
      check(`commitmentLog.${alg} head position ${e.position}`, rows[i].head, head);
    });
  }
  // the heads anchored when the log was recorded follow its own earlier one-step rule; recomputed here so the note stays checkable
  let v1 = ethers.ZeroHash;
  c.entries.forEach((e, i) => {
    v1 = ethers.keccak256(ethers.concat([e.tag, e.content, e.supersedes, v1]));
    check(`commitmentLog.anchoredHead position ${e.position} (pre-profile one-step rule)`, c.anchoredHeads[i].head, v1);
  });
}

console.log(fails ? `\n${fails} mismatch(es)` : "\nALL PASS");
process.exit(fails ? 1 : 0);
