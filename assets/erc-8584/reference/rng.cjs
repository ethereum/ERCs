"use strict";
// Sources of draws in [0, 1) for the reference walker.

// A small seeded generator, so that a run can be repeated exactly.
function seeded(seed) {
  let a = seed >>> 0;
  return {
    next() {
      a = (a + 0x6d2b79f5) | 0;
      let t = Math.imul(a ^ (a >>> 15), 1 | a);
      t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
      return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
    },
  };
}

// Draws taken from the operating system. Not repeatable.
function system() {
  const crypto = require("crypto");
  return { next: () => crypto.randomBytes(6).readUIntBE(0, 6) / 281474976710656 };
}

// Draws handed in by a test, in order.
function sequence(values) {
  let i = 0;
  return {
    next() {
      if (i >= values.length) throw new Error("no draws left");
      return values[i++];
    },
    used: () => i,
  };
}

module.exports = { seeded, system, sequence };
