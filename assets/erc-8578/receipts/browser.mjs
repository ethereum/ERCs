import { runCase } from "./core.mjs";
const out = document.getElementById("out");
const status = document.getElementById("status");
try {
  const fx = await (await fetch("./fixtures.json")).json();
  let bad = 0; const lines = [];
  for (const c of fx.cases) {
    const r = await runCase(c, fx);
    if (!r.ok) bad++;
    lines.push(`${r.ok ? "PASS" : "FAIL"} ${c.kind.padEnd(8)} ${c.id}  ${c.expected.verdict}/${c.expected.reason}  ${r.detail}`);
  }
  lines.push(`${fx.cases.length - bad}/${fx.cases.length} as expected`);
  out.textContent = lines.join("\n");
  status.textContent = bad ? "FAIL" : "PASS";
  document.title = status.textContent;
} catch (e) { out.textContent = String(e && e.stack ? e.stack : e); status.textContent = "ERROR"; document.title = "ERROR"; }
