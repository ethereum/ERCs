// Serves this folder on 127.0.0.1, opens index.html in headless Chrome or Brave over the DevTools
// protocol, waits for the page verdict and prints it. Exit 0 only on PASS. Local only, no deps.
// BROWSER=/path/to/binary overrides the browser. Needs Node 22 (global WebSocket and fetch).
import { createServer } from "node:http";
import { readFile, mkdtemp } from "node:fs/promises";
import { existsSync } from "node:fs";
import { spawn } from "node:child_process";
import { tmpdir } from "node:os";
import { join, extname, normalize, sep } from "node:path";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL(".", import.meta.url));
const types = { ".html": "text/html", ".mjs": "text/javascript", ".js": "text/javascript", ".json": "application/json" };
const server = createServer(async (req, res) => {
  const raw = decodeURIComponent(new URL(req.url, "http://x").pathname);
  const p = normalize(raw).replace(/^(\.\.[/\\])+/, "");
  if (raw.startsWith("/node_modules/")) {
    const deps = join(root, "..", "node_modules");
    const file = normalize(join(deps, raw.slice("/node_modules/".length)));
    try {
      if (!file.startsWith(deps + sep)) throw new Error("outside node_modules");
      const b = await readFile(file);
      res.writeHead(200, { "content-type": types[extname(file)] ?? "application/octet-stream" }); res.end(b);
    } catch { res.writeHead(404); res.end(); }
    return;
  }
  try { const b = await readFile(join(root, p === "/" ? "index.html" : p)); res.writeHead(200, { "content-type": types[extname(p)] ?? "application/octet-stream" }); res.end(b); }
  catch { res.writeHead(404); res.end(); }
});
await new Promise((r) => server.listen(0, "127.0.0.1", r));
const url = `http://127.0.0.1:${server.address().port}/index.html`;

const candidates = [process.env.BROWSER, "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
  "/Applications/Brave Browser.app/Contents/MacOS/Brave Browser", "/usr/bin/chromium", "/usr/bin/google-chrome"].filter(Boolean);
const bin = candidates.find((c) => existsSync(c));
if (!bin) { console.error("no Chrome or Brave found; set BROWSER"); process.exit(2); }

const dbgPort = 19000 + Math.floor(Math.random() * 1000);
const proc = spawn(bin, ["--headless=new", "--disable-gpu", `--remote-debugging-port=${dbgPort}`,
  `--user-data-dir=${await mkdtemp(join(tmpdir(), "c259-"))}`, "--no-first-run", "about:blank"], { stdio: "ignore" });
const done = (code) => { try { proc.kill(); } catch {} server.close(); process.exit(code); };
setTimeout(() => { console.error("timeout"); done(3); }, 90000);

let targets;
for (let i = 0; i < 100; i++) {
  try { targets = await (await fetch(`http://127.0.0.1:${dbgPort}/json`)).json(); if (targets.some((t) => t.type === "page")) break; } catch {}
  await new Promise((r) => setTimeout(r, 200));
}
const page = targets?.find((t) => t.type === "page");
if (!page) { console.error("browser did not start"); done(2); }
const ws = new WebSocket(page.webSocketDebuggerUrl);
await new Promise((r) => (ws.onopen = r));
let id = 0; const pending = new Map();
ws.onmessage = (m) => { const d = JSON.parse(m.data); if (d.id && pending.has(d.id)) { pending.get(d.id)(d); pending.delete(d.id); } };
const call = (method, params = {}) => new Promise((r) => { const n = ++id; pending.set(n, r); ws.send(JSON.stringify({ id: n, method, params })); });
await call("Page.enable");
await call("Page.navigate", { url });
for (let i = 0; i < 400; i++) {
  await new Promise((r) => setTimeout(r, 200));
  const r = await call("Runtime.evaluate", { expression: "JSON.stringify({s: document.getElementById('status')?.textContent, o: document.getElementById('out')?.textContent})", returnByValue: true });
  const v = r.result?.result?.value ? JSON.parse(r.result.result.value) : null;
  if (v && v.s && v.s !== "running") { console.log(v.o); console.log(`browser verdict: ${v.s} (${bin.split("/").pop()})`); done(v.s === "PASS" ? 0 : 1); }
}
console.error("page never finished"); done(3);
