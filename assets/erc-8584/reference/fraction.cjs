"use strict";
// Exact rational numbers on BigInt. Used wherever a test fixes a probability
// or a sampling boundary, so that no result depends on floating point.

function gcd(a, b) {
  if (a < 0n) a = -a;
  if (b < 0n) b = -b;
  while (b !== 0n) [a, b] = [b, a % b];
  return a;
}

class Fraction {
  constructor(n, d = 1n) {
    n = BigInt(n);
    d = BigInt(d);
    if (d === 0n) throw new Error("zero denominator");
    if (d < 0n) {
      n = -n;
      d = -d;
    }
    const g = gcd(n, d) || 1n;
    this.n = n / g;
    this.d = d / g;
  }

  // Accepts "a/b", "a", a Fraction, a BigInt or a safe integer.
  static of(x) {
    if (x instanceof Fraction) return x;
    if (typeof x === "bigint") return new Fraction(x);
    if (typeof x === "number") {
      if (!Number.isSafeInteger(x)) throw new Error("not an exact integer: " + x);
      return new Fraction(BigInt(x));
    }
    if (typeof x === "string") {
      const m = /^\s*(-?\d+)\s*(?:\/\s*(\d+))?\s*$/.exec(x);
      if (!m) throw new Error("not a fraction: " + x);
      return new Fraction(BigInt(m[1]), m[2] === undefined ? 1n : BigInt(m[2]));
    }
    throw new Error("cannot read a fraction from " + typeof x);
  }

  add(o) { o = Fraction.of(o); return new Fraction(this.n * o.d + o.n * this.d, this.d * o.d); }
  sub(o) { o = Fraction.of(o); return new Fraction(this.n * o.d - o.n * this.d, this.d * o.d); }
  mul(o) { o = Fraction.of(o); return new Fraction(this.n * o.n, this.d * o.d); }
  div(o) { o = Fraction.of(o); return new Fraction(this.n * o.d, this.d * o.n); }
  cmp(o) { o = Fraction.of(o); const l = this.n * o.d, r = o.n * this.d; return l < r ? -1 : l > r ? 1 : 0; }
  lt(o) { return this.cmp(o) < 0; }
  eq(o) { return this.cmp(o) === 0; }
  isZero() { return this.n === 0n; }
  toNumber() { return Number(this.n) / Number(this.d); }
  toString() { return this.d === 1n ? this.n.toString() : this.n + "/" + this.d; }
}

Fraction.ZERO = new Fraction(0n);
Fraction.ONE = new Fraction(1n);

module.exports = { Fraction };
