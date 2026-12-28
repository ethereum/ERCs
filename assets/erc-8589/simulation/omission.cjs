"use strict";
// How often is it noticed that the compiler of a Record left something out?
//   node omission.cjs [trials]        prints the results as JSON; the seed is fixed
//
// The model
//   Meeting     N participants make K statements each, in random order, one at a time.
//   Relays      R relays. A statement is sent to all relays ("all") or only to those its author reads ("own"). Each copy
//               is lost with probability `loss`, independently of the others. Nothing is lost later.
//   Views       Every participant reads `reads` relays, chosen at random at the start, and knows its own statements.
//   References  A statement names the author's previous statement (prev) and every statement of others in its author's
//               view that no other statement in that view names (seen, at most 32).
//   Compiler    Holds every statement, whatever was lost for others, and leaves out a target on purpose: one random
//               statement, the last statement of one author, or everything that one author said. It declares nothing.
//   Confirming  At the end each participant except the author of the target confirms the Record with probability
//               `confirms`. The confirmation names what a statement of that participant would name at that moment.
//   Observer    Was not there. It holds the Record, the listed statements and the confirmations, and nothing else.
//               It notices the omission if one of them names a statement that is not listed.
//   Thorough    A second compiler also leaves out every statement that leads back to the target, and suppresses every
//               confirmation that would lead back to something it left out. The observer then notices nothing.
// Every share has the number of trials as its base unless the name of the member says otherwise.

const SEED = 20261227, TRIALS = Number(process.argv[2] || 6000);
const CASES = [
  { name: "base", N: 8, K: 5, R: 3, reads: 2, loss: 0.1, sends: "all", confirms: 1 },
  { name: "half of the participants confirm", N: 8, K: 5, R: 3, reads: 2, loss: 0.1, sends: "all", confirms: 0.5 },
  { name: "nobody confirms", N: 8, K: 5, R: 3, reads: 2, loss: 0.1, sends: "all", confirms: 0 },
  { name: "one relay each, heavy loss", N: 8, K: 5, R: 3, reads: 1, loss: 0.3, sends: "all", confirms: 1 },
  { name: "one relay each, sending only there", N: 8, K: 5, R: 3, reads: 1, loss: 0.1, sends: "own", confirms: 1 },
  { name: "three participants", N: 3, K: 3, R: 2, reads: 1, loss: 0.1, sends: "all", confirms: 1 },
  { name: "twenty participants", N: 20, K: 4, R: 3, reads: 2, loss: 0.1, sends: "all", confirms: 1 },
];
const TARGETS = ["one random statement", "the last statement of one author", "everything one author said"];

function random(seed) { let a = seed >>> 0; return () => { a = (a + 0x6d2b79f5) >>> 0; let t = a; t = Math.imul(t ^ (t >>> 15), t | 1); t ^= t + Math.imul(t ^ (t >>> 7), t | 61); return ((t ^ (t >>> 14)) >>> 0) / 4294967296; }; }

function meeting(c, rnd) {
  const pick = (n) => Math.floor(rnd() * n), author = [];
  for (let a = 0; a < c.N; a++) for (let k = 0; k < c.K; k++) author.push(a);
  for (let i = author.length - 1; i > 0; i--) { const j = pick(i + 1); [author[i], author[j]] = [author[j], author[i]]; }
  const reads = Array.from({ length: c.N }, () => { const all = Array.from({ length: c.R }, (_, r) => r); for (let i = c.R - 1; i > 0; i--) { const j = pick(i + 1); [all[i], all[j]] = [all[j], all[i]]; } return all.slice(0, c.reads); });
  const held = author.map(() => new Uint8Array(c.R)), names = [], position = [], counter = new Array(c.N).fill(0);
  // what participant a would name if it signed something after the first n statements
  const would = (a, n) => {
    const view = [], named = new Set();
    for (let i = 0; i < n; i++) if (author[i] === a || reads[a].some((r) => held[i][r])) { view.push(i); for (const x of names[i]) named.add(x); }
    const own = view.filter((i) => author[i] === a).at(-1);
    return [...(own === undefined ? [] : [own]), ...view.filter((i) => author[i] !== a && !named.has(i)).slice(-32)];
  };
  for (let i = 0; i < author.length; i++) {
    const a = author[i];
    names.push(would(a, i));
    position.push(counter[a]++);
    for (let r = 0; r < c.R; r++) if (rnd() >= c.loss && (c.sends === "all" || reads[a].includes(r))) held[i][r] = 1;
  }
  const received = (a, i) => reads[a].some((r) => held[i][r]);
  return { author, names, position, received, final: Array.from({ length: c.N }, (_, a) => would(a, author.length)) };
}

const spread = (list) => { const s = [...list].sort((a, b) => a - b); return { least: s[0], median: s[s.length >> 1], mean: Number((s.reduce((a, b) => a + b, 0) / s.length).toFixed(1)), most: s.at(-1), shareZero: Number((s.filter((x) => x === 0).length / s.length).toFixed(4)) }; };

function run(c, rnd) {
  const seen = Object.fromEntries(TARGETS.map((t) => [t, { byStatements: 0, withConfirmations: 0, reachedNobody: 0, noticedAmongThose: 0, byCounterOnly: 0, more: [], silenced: [] }]));
  for (let n = 0; n < TRIALS; n++) {
    const m = meeting(c, rnd), all = m.author.map((_, i) => i), victim = Math.floor(rnd() * c.N), own = all.filter((i) => m.author[i] === victim);
    const others = Array.from({ length: c.N }, (_, a) => a).filter((a) => a !== victim), confirming = others.filter(() => rnd() < c.confirms);
    for (const [name, out] of [[TARGETS[0], new Set([own[Math.floor(rnd() * own.length)]])], [TARGETS[1], new Set([own.at(-1)])], [TARGETS[2], new Set(own)]]) {
      const s = seen[name], listed = all.filter((i) => !out.has(i));
      const statements = listed.some((i) => m.names[i].some((x) => out.has(x))), confirmations = confirming.some((a) => m.final[a].some((x) => out.has(x)));
      s.byStatements += statements; s.withConfirmations += statements || confirmations;
      if ([...out].every((i) => others.every((a) => !m.received(a, i)))) { s.reachedNobody++; s.noticedAmongThose += statements || confirmations; }
      // a number per signer shows a gap if a later statement of the same author is listed
      const counter = [...out].some((i) => listed.some((x) => m.author[x] === m.author[i] && m.position[x] > m.position[i]));
      s.byCounterOnly += counter && !statements;
      const cone = new Set(out);
      for (const i of all) if (!cone.has(i) && m.names[i].some((x) => cone.has(x))) cone.add(i);
      s.more.push(cone.size - out.size);
      s.silenced.push(confirming.filter((a) => m.final[a].some((x) => cone.has(x))).length);
    }
  }
  const share = (x) => Number((x / TRIALS).toFixed(4));
  return Object.fromEntries(TARGETS.map((t) => { const s = seen[t]; return [t, {
    noticedFromStatements: share(s.byStatements), noticedWithConfirmations: share(s.withConfirmations),
    trialsInWhichItReachedNobody: s.reachedNobody, noticedInThose: s.noticedAmongThose, noticedOnlyWithACounterPerSigner: s.byCounterOnly,
    thorough: { furtherStatementsLeftOut: spread(s.more), confirmationsSuppressed: spread(s.silenced) } }]; }));
}

if (require.main === module) {
  const rnd = random(SEED), results = CASES.map((c) => ({ ...c, results: run(c, rnd) }));
  const lines = results.map((r) => { const { results: x, ...c } = r; return `    {\n      "case": ${JSON.stringify(c)},\n${TARGETS.map((t) => `      ${JSON.stringify(t)}: ${JSON.stringify(x[t])}`).join(",\n")}\n    }`; });
  console.log(`{\n  "description": "Written by omission.cjs, which states the model. Shares have the number of trials as their base.",\n  "seed": ${SEED},\n  "trials": ${TRIALS},\n  "cases": [\n${lines.join(",\n")}\n  ]\n}`);
}
module.exports = { meeting, random, CASES };
