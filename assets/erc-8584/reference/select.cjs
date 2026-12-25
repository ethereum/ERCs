"use strict";
// Local selection: which destination a walker takes once it has decided to
// make a local move. This is a reference, not the required algorithm. What
// the specification requires is the property it demonstrates: every distinct
// destination that is genuinely selectable keeps a non-zero probability.

const { Fraction } = require("./fraction.cjs");
const { compareKeys } = require("./refs.cjs");

// links:    destination keys as received (duplicates allowed)
// excluded: destination keys removed by hard constraints of the walker
// Returns the candidate set C in canonical order plus what was removed.
function candidateSet(links, excluded = []) {
  const ex = new Set(excluded);
  const seen = new Set();
  const candidates = [];
  let duplicates = 0;
  const removed = [];
  for (const key of links) {
    if (seen.has(key)) {
      duplicates += 1;
      continue;
    }
    seen.add(key);
    if (ex.has(key)) removed.push(key);
    else candidates.push(key);
  }
  candidates.sort(compareKeys);
  removed.sort(compareKeys);
  return { candidates, duplicates, removed };
}

// P(y) = epsilon * q(y) + (1 - epsilon) * p(y), with q uniform on C and p the
// normalized interest. An empty or all-zero interest means p is uniform.
// Exact arithmetic. Requires 0 < epsilon <= 1.
function distribution(candidates, { epsilon = "1", interest = {} } = {}) {
  const eps = Fraction.of(epsilon);
  if (!(Fraction.ZERO.lt(eps)) || Fraction.ONE.lt(eps)) throw new Error("epsilon must satisfy 0 < epsilon <= 1");
  const n = candidates.length;
  if (n === 0) return [];
  const q = new Fraction(1n, BigInt(n));
  let total = Fraction.ZERO;
  const w = candidates.map((k) => {
    const v = Object.prototype.hasOwnProperty.call(interest, k) ? Fraction.of(interest[k]) : Fraction.ZERO;
    if (v.lt(Fraction.ZERO)) throw new Error("negative interest");
    total = total.add(v);
    return v;
  });
  return candidates.map((key, i) => {
    const p = total.isZero() ? q : w[i].div(total);
    return { key, p: eps.mul(q).add(Fraction.ONE.sub(eps).mul(p)) };
  });
}

// Maps a draw u in [0, 1) to a candidate. Bins follow the canonical order,
// include their left edge and exclude their right edge.
function pick(dist, draw) {
  const u = Fraction.of(draw);
  if (u.lt(Fraction.ZERO) || !u.lt(Fraction.ONE)) throw new Error("draw must lie in [0, 1)");
  let acc = Fraction.ZERO;
  for (const { key, p } of dist) {
    acc = acc.add(p);
    if (u.lt(acc)) return key;
  }
  return dist.length ? dist[dist.length - 1].key : null;
}

// The same rule in floating point, for running walkers. `weights` maps a
// candidate key to a non-negative number; `u` is a number in [0, 1).
function distributionFloat(candidates, epsilon, weights) {
  const n = candidates.length;
  if (n === 0) return [];
  if (!(epsilon > 0 && epsilon <= 1)) throw new Error("epsilon must satisfy 0 < epsilon <= 1");
  let total = 0;
  const w = candidates.map((k) => {
    const v = weights && Number.isFinite(weights[k]) && weights[k] > 0 ? weights[k] : 0;
    total += v;
    return v;
  });
  return candidates.map((key, i) => ({ key, p: epsilon / n + (1 - epsilon) * (total > 0 ? w[i] / total : 1 / n) }));
}

function pickFloat(dist, u) {
  let acc = 0;
  for (const { key, p } of dist) {
    acc += p;
    if (u < acc) return key;
  }
  return dist.length ? dist[dist.length - 1].key : null;
}

module.exports = { candidateSet, distribution, pick, distributionFloat, pickFloat };
