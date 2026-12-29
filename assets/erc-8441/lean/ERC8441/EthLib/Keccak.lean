module

/-!
# Keccak-f[1600] and Keccak-256, from EthLib

Copied from [EthLib](https://github.com/ethereum/EthLib), which is dedicated to the public domain
under CC0 1.0, at commit `d766ac56`:

* [`EthLib/Base/Bytes.lean`](https://github.com/ethereum/EthLib/blob/d766ac560d9ea2925b201ca852f39807015711eb/EthLib/Base/Bytes.lean)
* [`EthLib/Cryptography/Hash/Keccak.lean`](https://github.com/ethereum/EthLib/blob/d766ac560d9ea2925b201ca852f39807015711eb/EthLib/Cryptography/Hash/Keccak.lean)

Authors, from the history of these files: Thomas Coratger, with changes by Alexander Hicks
and saeta.eth.

An excerpt: the declarations that Keccak-256 needs, joined, with their namespaces under `ERC8441`.
The declarations left out are the other digest sizes, the incremental hasher, the derivations of the
constants and the interfaces on lanes. Nothing else is changed.
-/

@[expose] public section

namespace ERC8441.EthLib.Base

/-- The byte at index `i` of the buffer, or `0` past its end.

Use it only where the specification reads zeros past the end, and cite that rule at the call.

A decoder checks the length first, then reads with a proof that the byte exists.

It reads the byte in place, since the array of all the bytes would cost a copy of the buffer. -/
@[inline] def byteAtOrZero (data : ByteArray) (i : Nat) : UInt8 :=
  if h : i < data.size then data[i] else 0

end ERC8441.EthLib.Base

namespace ERC8441.EthLib.Cryptography.Hash.Keccak

/-! ## The state

FIPS 202 §3.1.2 views the 1600-bit state as a 5 x 5 array of lanes, each of `w = 64` bits.

Lane `(x, y)` has the index `x + 5 * y`, so the 25 lanes run row by row.
-/

/-- Lanes in the state: the 5-by-5 lanes `(x, y)` of FIPS 202 §3.1.2, each `w = 64` bits wide. -/
def LANES : Nat := 25

/-- The parameter `l` of FIPS 202 §3.1, Table 1, with lane width `w = 2^l = 64`. -/
def L : Nat := 6

/-- The lane width `w = 2^l` of FIPS 202 §3.1, Table 1, in bits. -/
def W : Nat := 2 ^ L

/-- Rounds in Keccak-f[1600]: 24 rounds over a 1600-bit state.

FIPS 202 §3.4 sets `n_r = 12 + 2l`, with `l = 6` because `w = 2^6`. -/
def ROUNDS : Nat := 24

/-- The Keccak-f[1600] state: 25 lanes of 64 bits.

The field with the number `x + 5y` holds lane `(x, y)`.

So each step mapping names its lanes.

Each step mapping is written out lane by lane, so compiled code keeps the lanes in machine words.

It also allocates at most one state per round. -/
structure State where
  -- Bit `z` of a lane is bit `z` of its 64-bit word.
  --
  -- That is the standard's own order: bit `64 * (x + 5y) + z` of the state string is `A[x, y, z]`.
  --
  -- So byte `k` of the state string is byte `k mod 8` of lane `k / 8`, least significant first.
  --
  -- FIPS 202 §3.1.3 and Appendix B.1 give that byte order.
  (a0 a1 a2 a3 a4 a5 a6 a7 a8 a9 a10 a11 a12 a13 a14 a15 a16 a17 a18 a19 a20 a21 a22 a23 a24 :
    UInt64)
  deriving DecidableEq

/-- The all-zero state, where every sponge starts (FIPS 202 §4, Algorithm 8, step 5). -/
def State.zero : State :=
  ⟨0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0⟩

/-- XOR a word into lane `i` of the state, the lane with the field number `i`.

An index of 25 or more names no lane, and leaves the state unchanged.

Absorbing a block XORs one such word into each lane of the rate. -/
def State.xorLane (A : State) (i : Nat) (v : UInt64) : State :=
  match i with
  | 0 => { A with a0 := A.a0 ^^^ v }
  | 1 => { A with a1 := A.a1 ^^^ v }
  | 2 => { A with a2 := A.a2 ^^^ v }
  | 3 => { A with a3 := A.a3 ^^^ v }
  | 4 => { A with a4 := A.a4 ^^^ v }
  | 5 => { A with a5 := A.a5 ^^^ v }
  | 6 => { A with a6 := A.a6 ^^^ v }
  | 7 => { A with a7 := A.a7 ^^^ v }
  | 8 => { A with a8 := A.a8 ^^^ v }
  | 9 => { A with a9 := A.a9 ^^^ v }
  | 10 => { A with a10 := A.a10 ^^^ v }
  | 11 => { A with a11 := A.a11 ^^^ v }
  | 12 => { A with a12 := A.a12 ^^^ v }
  | 13 => { A with a13 := A.a13 ^^^ v }
  | 14 => { A with a14 := A.a14 ^^^ v }
  | 15 => { A with a15 := A.a15 ^^^ v }
  | 16 => { A with a16 := A.a16 ^^^ v }
  | 17 => { A with a17 := A.a17 ^^^ v }
  | 18 => { A with a18 := A.a18 ^^^ v }
  | 19 => { A with a19 := A.a19 ^^^ v }
  | 20 => { A with a20 := A.a20 ^^^ v }
  | 21 => { A with a21 := A.a21 ^^^ v }
  | 22 => { A with a22 := A.a22 ^^^ v }
  | 23 => { A with a23 := A.a23 ^^^ v }
  | 24 => { A with a24 := A.a24 ^^^ v }
  | _ => A

/-- Rotate a lane towards its high bits by `n` positions, `n < 64`.

Bit `z` moves to bit `(z + n) mod 64`, which is what `rho` and `theta` ask of the bit index. -/
@[inline] def rotl (v : UInt64) (n : UInt64) : UInt64 :=
  -- The two shifts are disjoint and together move every bit once.
  -- At `n = 0` the right shift is by 64, which wraps to 0, and the result is still `v`.
  (v <<< n) ||| (v >>> (64 - n))

/-! ## The constants

FIPS 202 defines the round constants and the rotation offsets by two algorithms, transcribed here.

Its Table 2 lists the offsets before their reduction mod 64, and it lists no round constants. -/

/-- The 24 round constants `RC[i_r]` of iota.

Each equals the constant FIPS 202 §3.2.5, Algorithm 6 derives for its round. -/
def RC : Vector UInt64 ROUNDS := #v[
  0x0000000000000001, 0x0000000000008082, 0x800000000000808A, 0x8000000080008000,
  0x000000000000808B, 0x0000000080000001, 0x8000000080008081, 0x8000000000008009,
  0x000000000000008A, 0x0000000000000088, 0x0000000080008009, 0x000000008000000A,
  0x000000008000808B, 0x800000000000008B, 0x8000000000008089, 0x8000000000008003,
  0x8000000000008002, 0x8000000000000080, 0x000000000000800A, 0x800000008000000A,
  0x8000000080008081, 0x8000000000008080, 0x0000000080000001, 0x8000000080008008]

/-- The rotation offset of each lane in rho, indexed like the state.

Each equals the offset FIPS 202 §3.2.2, Algorithm 2 assigns to its lane.

```text
            x = 0   1   2   3   4
    y = 0       0   1  62  28  27
    y = 1      36  44   6  55  20
    y = 2       3  10  43  25  39
    y = 3      41  45  15  21   8
    y = 4      18   2  61  56  14
```
-/
def RHO : Vector UInt64 LANES := #v[
   0,  1, 62, 28, 27,
  36, 44,  6, 55, 20,
   3, 10, 43, 25, 39,
  41, 45, 15, 21,  8,
  18,  2, 61, 56, 14]

/-! ## The step mappings

The five step mappings of FIPS 202 §3.2, each written out for the 25 lanes.

`A[x, y]` is lane `(x, y)` of the input, and the coordinates are taken mod 5 (§3.1.4).

`Proofs/Hash/Keccak/Basic.lean` proves that each mapping is the formula of the standard. -/

/-- Theta, FIPS 202 §3.2.1, Algorithm 1, for all `x, y < 5` and `z < w`.

A lane holds its `w` bits `z` in one word, so each step runs on whole lanes. -/
@[inline] def theta (A : State) : State :=
  -- Step 1: let C[x, z] = A[x, 0, z] ^ A[x, 1, z] ^ A[x, 2, z] ^ A[x, 3, z] ^ A[x, 4, z].
  --
  -- On lanes: C[x] = A[x, 0] ^ A[x, 1] ^ A[x, 2] ^ A[x, 3] ^ A[x, 4], lane (x, y) at x + 5y.
  let c0 := A.a0 ^^^ A.a5 ^^^ A.a10 ^^^ A.a15 ^^^ A.a20
  let c1 := A.a1 ^^^ A.a6 ^^^ A.a11 ^^^ A.a16 ^^^ A.a21
  let c2 := A.a2 ^^^ A.a7 ^^^ A.a12 ^^^ A.a17 ^^^ A.a22
  let c3 := A.a3 ^^^ A.a8 ^^^ A.a13 ^^^ A.a18 ^^^ A.a23
  let c4 := A.a4 ^^^ A.a9 ^^^ A.a14 ^^^ A.a19 ^^^ A.a24
  -- Step 2: let D[x, z] = C[(x - 1) mod 5, z] ^ C[(x + 1) mod 5, (z - 1) mod w].
  --
  -- Reading bit (z - 1) mod w for bit z is a rotation by 1 towards the high bits.
  --
  -- On lanes: D[x] = C[(x - 1) mod 5] ^ rotl(C[(x + 1) mod 5], 1).
  let d0 := c4 ^^^ rotl c1 1
  let d1 := c0 ^^^ rotl c2 1
  let d2 := c1 ^^^ rotl c3 1
  let d3 := c2 ^^^ rotl c4 1
  let d4 := c3 ^^^ rotl c0 1
  -- Step 3: let A'[x, y, z] = A[x, y, z] ^ D[x, z].
  --
  -- Step 4: return A'.
  --
  -- On lanes, the output is A', where A'[x, y] = A[x, y] ^ D[x].
  ⟨A.a0 ^^^ d0, A.a1 ^^^ d1, A.a2 ^^^ d2, A.a3 ^^^ d3, A.a4 ^^^ d4,
   A.a5 ^^^ d0, A.a6 ^^^ d1, A.a7 ^^^ d2, A.a8 ^^^ d3, A.a9 ^^^ d4,
   A.a10 ^^^ d0, A.a11 ^^^ d1, A.a12 ^^^ d2, A.a13 ^^^ d3, A.a14 ^^^ d4,
   A.a15 ^^^ d0, A.a16 ^^^ d1, A.a17 ^^^ d2, A.a18 ^^^ d3, A.a19 ^^^ d4,
   A.a20 ^^^ d0, A.a21 ^^^ d1, A.a22 ^^^ d2, A.a23 ^^^ d3, A.a24 ^^^ d4⟩

/-- Rho, FIPS 202 §3.2.2, Algorithm 2, for all `z < w`:

1. Let `A'[0, 0, z] = A[0, 0, z]`.
2. Let `(x, y) = (1, 0)`.
3. For `t` from 0 to 23:
   - let `A'[x, y, z] = A[x, y, (z - (t + 1)(t + 2)/2) mod w]`;
   - let `(x, y) = (y, (2x + 3y) mod 5)`.
4. Return `A'`.

The offsets are written as numbers, so that each rotation is by a constant.

The kernel checks that these numbers are the offset table, lane by lane. -/
@[inline] def rho (A : State) : State :=
  -- Reading bit (z - d) mod w for bit z is a rotation of the lane by d towards the high bits.
  --
  -- A'[x, y] = rotl(A[x, y], d), with d = (t + 1)(t + 2)/2 mod w for the step t reaching (x, y).
  -- y = 0
  ⟨rotl A.a0 0,     -- A'[0, 0]: step 1, d = 0
   rotl A.a1 1,     -- A'[1, 0]: t = 0, d = (1 * 2)/2 mod 64 = 1 mod 64 = 1
   rotl A.a2 62,    -- A'[2, 0]: t = 18, d = (19 * 20)/2 mod 64 = 190 mod 64 = 62
   rotl A.a3 28,    -- A'[3, 0]: t = 6, d = (7 * 8)/2 mod 64 = 28 mod 64 = 28
   rotl A.a4 27,    -- A'[4, 0]: t = 12, d = (13 * 14)/2 mod 64 = 91 mod 64 = 27
   -- y = 1
   rotl A.a5 36,    -- A'[0, 1]: t = 7, d = (8 * 9)/2 mod 64 = 36 mod 64 = 36
   rotl A.a6 44,    -- A'[1, 1]: t = 23, d = (24 * 25)/2 mod 64 = 300 mod 64 = 44
   rotl A.a7 6,     -- A'[2, 1]: t = 2, d = (3 * 4)/2 mod 64 = 6 mod 64 = 6
   rotl A.a8 55,    -- A'[3, 1]: t = 9, d = (10 * 11)/2 mod 64 = 55 mod 64 = 55
   rotl A.a9 20,    -- A'[4, 1]: t = 22, d = (23 * 24)/2 mod 64 = 276 mod 64 = 20
   -- y = 2
   rotl A.a10 3,    -- A'[0, 2]: t = 1, d = (2 * 3)/2 mod 64 = 3 mod 64 = 3
   rotl A.a11 10,   -- A'[1, 2]: t = 3, d = (4 * 5)/2 mod 64 = 10 mod 64 = 10
   rotl A.a12 43,   -- A'[2, 2]: t = 17, d = (18 * 19)/2 mod 64 = 171 mod 64 = 43
   rotl A.a13 25,   -- A'[3, 2]: t = 16, d = (17 * 18)/2 mod 64 = 153 mod 64 = 25
   rotl A.a14 39,   -- A'[4, 2]: t = 20, d = (21 * 22)/2 mod 64 = 231 mod 64 = 39
   -- y = 3
   rotl A.a15 41,   -- A'[0, 3]: t = 13, d = (14 * 15)/2 mod 64 = 105 mod 64 = 41
   rotl A.a16 45,   -- A'[1, 3]: t = 8, d = (9 * 10)/2 mod 64 = 45 mod 64 = 45
   rotl A.a17 15,   -- A'[2, 3]: t = 4, d = (5 * 6)/2 mod 64 = 15 mod 64 = 15
   rotl A.a18 21,   -- A'[3, 3]: t = 5, d = (6 * 7)/2 mod 64 = 21 mod 64 = 21
   rotl A.a19 8,    -- A'[4, 3]: t = 15, d = (16 * 17)/2 mod 64 = 136 mod 64 = 8
   -- y = 4
   rotl A.a20 18,   -- A'[0, 4]: t = 19, d = (20 * 21)/2 mod 64 = 210 mod 64 = 18
   rotl A.a21 2,    -- A'[1, 4]: t = 10, d = (11 * 12)/2 mod 64 = 66 mod 64 = 2
   rotl A.a22 61,   -- A'[2, 4]: t = 21, d = (22 * 23)/2 mod 64 = 253 mod 64 = 61
   rotl A.a23 56,   -- A'[3, 4]: t = 14, d = (15 * 16)/2 mod 64 = 120 mod 64 = 56
   rotl A.a24 14⟩   -- A'[4, 4]: t = 11, d = (12 * 13)/2 mod 64 = 78 mod 64 = 14

/-- Pi, FIPS 202 §3.2.3, Algorithm 3, for all `x, y < 5` and `z < w`:

1. Let `A'[x, y, z] = A[(x + 3y) mod 5, x, z]`.
2. Return `A'`.

The formula moves whole lanes, so `A'[x, y] = A[(x + 3y) mod 5, x]`. -/
@[inline] def pi (A : State) : State :=
  -- A'[x, y] = A[(x + 3y) mod 5, x], and lane (x, y) is at index x + 5y.
  -- y = 0
  ⟨A.a0,    -- A'[0, 0] = A[(0 + 0) mod 5, 0] = A[0, 0], index 0 + 5 * 0
   A.a6,    -- A'[1, 0] = A[(1 + 0) mod 5, 1] = A[1, 1], index 1 + 5 * 1
   A.a12,   -- A'[2, 0] = A[(2 + 0) mod 5, 2] = A[2, 2], index 2 + 5 * 2
   A.a18,   -- A'[3, 0] = A[(3 + 0) mod 5, 3] = A[3, 3], index 3 + 5 * 3
   A.a24,   -- A'[4, 0] = A[(4 + 0) mod 5, 4] = A[4, 4], index 4 + 5 * 4
   -- y = 1
   A.a3,    -- A'[0, 1] = A[(0 + 3) mod 5, 0] = A[3, 0], index 3 + 5 * 0
   A.a9,    -- A'[1, 1] = A[(1 + 3) mod 5, 1] = A[4, 1], index 4 + 5 * 1
   A.a10,   -- A'[2, 1] = A[(2 + 3) mod 5, 2] = A[0, 2], index 0 + 5 * 2
   A.a16,   -- A'[3, 1] = A[(3 + 3) mod 5, 3] = A[1, 3], index 1 + 5 * 3
   A.a22,   -- A'[4, 1] = A[(4 + 3) mod 5, 4] = A[2, 4], index 2 + 5 * 4
   -- y = 2
   A.a1,    -- A'[0, 2] = A[(0 + 6) mod 5, 0] = A[1, 0], index 1 + 5 * 0
   A.a7,    -- A'[1, 2] = A[(1 + 6) mod 5, 1] = A[2, 1], index 2 + 5 * 1
   A.a13,   -- A'[2, 2] = A[(2 + 6) mod 5, 2] = A[3, 2], index 3 + 5 * 2
   A.a19,   -- A'[3, 2] = A[(3 + 6) mod 5, 3] = A[4, 3], index 4 + 5 * 3
   A.a20,   -- A'[4, 2] = A[(4 + 6) mod 5, 4] = A[0, 4], index 0 + 5 * 4
   -- y = 3
   A.a4,    -- A'[0, 3] = A[(0 + 9) mod 5, 0] = A[4, 0], index 4 + 5 * 0
   A.a5,    -- A'[1, 3] = A[(1 + 9) mod 5, 1] = A[0, 1], index 0 + 5 * 1
   A.a11,   -- A'[2, 3] = A[(2 + 9) mod 5, 2] = A[1, 2], index 1 + 5 * 2
   A.a17,   -- A'[3, 3] = A[(3 + 9) mod 5, 3] = A[2, 3], index 2 + 5 * 3
   A.a23,   -- A'[4, 3] = A[(4 + 9) mod 5, 4] = A[3, 4], index 3 + 5 * 4
   -- y = 4
   A.a2,    -- A'[0, 4] = A[(0 + 12) mod 5, 0] = A[2, 0], index 2 + 5 * 0
   A.a8,    -- A'[1, 4] = A[(1 + 12) mod 5, 1] = A[3, 1], index 3 + 5 * 1
   A.a14,   -- A'[2, 4] = A[(2 + 12) mod 5, 2] = A[4, 2], index 4 + 5 * 2
   A.a15,   -- A'[3, 4] = A[(3 + 12) mod 5, 3] = A[0, 3], index 0 + 5 * 3
   A.a21⟩   -- A'[4, 4] = A[(4 + 12) mod 5, 4] = A[1, 4], index 1 + 5 * 4

/-- Chi, FIPS 202 §3.2.4, Algorithm 4, for all `x, y < 5` and `z < w`.

Here `&` is the product of bits, the AND, and makes chi the only nonlinear step. -/
@[inline] def chi (A : State) : State :=
  -- Step 1: A'[x, y, z] = A[x, y, z] ^ ((A[(x + 1) mod 5, y, z] ^ 1) & A[(x + 2) mod 5, y, z]).
  --
  -- Step 2: return A'.
  --
  -- The formula uses the same z on all sides, so it runs on whole lanes, with ^ 1 the complement.
  --
  -- On lanes, within row y: A'[x, y] = A[x, y] ^ (~A[(x + 1) mod 5, y] & A[(x + 2) mod 5, y]).
  --
  -- y = 0
  ⟨A.a0 ^^^ (~~~A.a1 &&& A.a2), A.a1 ^^^ (~~~A.a2 &&& A.a3), A.a2 ^^^ (~~~A.a3 &&& A.a4),
   A.a3 ^^^ (~~~A.a4 &&& A.a0), A.a4 ^^^ (~~~A.a0 &&& A.a1),
   -- y = 1
   A.a5 ^^^ (~~~A.a6 &&& A.a7), A.a6 ^^^ (~~~A.a7 &&& A.a8), A.a7 ^^^ (~~~A.a8 &&& A.a9),
   A.a8 ^^^ (~~~A.a9 &&& A.a5), A.a9 ^^^ (~~~A.a5 &&& A.a6),
   -- y = 2
   A.a10 ^^^ (~~~A.a11 &&& A.a12), A.a11 ^^^ (~~~A.a12 &&& A.a13),
   A.a12 ^^^ (~~~A.a13 &&& A.a14), A.a13 ^^^ (~~~A.a14 &&& A.a10),
   A.a14 ^^^ (~~~A.a10 &&& A.a11),
   -- y = 3
   A.a15 ^^^ (~~~A.a16 &&& A.a17), A.a16 ^^^ (~~~A.a17 &&& A.a18),
   A.a17 ^^^ (~~~A.a18 &&& A.a19), A.a18 ^^^ (~~~A.a19 &&& A.a15),
   A.a19 ^^^ (~~~A.a15 &&& A.a16),
   -- y = 4
   A.a20 ^^^ (~~~A.a21 &&& A.a22), A.a21 ^^^ (~~~A.a22 &&& A.a23),
   A.a22 ^^^ (~~~A.a23 &&& A.a24), A.a23 ^^^ (~~~A.a24 &&& A.a20),
   A.a24 ^^^ (~~~A.a20 &&& A.a21)⟩

/-- Iota, FIPS 202 §3.2.5, Algorithm 6, steps 1, 4 and 5.

The round constant is XORed into lane `(0, 0)`, the only lane it touches. -/
@[inline] def iota (ir : Fin ROUNDS) (A : State) : State :=
  { A with a0 := A.a0 ^^^ RC[ir] }

/-! ## The permutation -/

/-- One round, FIPS 202 §3.3: `Rnd(A, i_r) = iota(chi(pi(rho(theta(A)))), i_r)`. -/
@[inline] def round (ir : Fin ROUNDS) (A : State) : State :=
  iota ir (chi (pi (rho (theta A))))

/-- Keccak-f[1600], FIPS 202 §3.4: Keccak-p[1600, 24], rounds 0 to 23 in order.

With `n_r = 24 = 12 + 2l` the rounds run from `12 + 2l - n_r = 0` to `23` (§3.3, Algorithm 7). -/
def keccakF (A : State) : State :=
  -- FIPS 202 §3.4: 24 rounds over a 1600-bit state, from round 0.
  roundsFrom 0 A
where
  /-- Rounds `i` to 23, in order.

  A step runs eight rounds while eight remain, and one round otherwise.

  The compiled code then keeps the lanes in machine words across eight rounds. -/
  roundsFrom (i : Nat) (A : State) : State :=
    if h : i + 8 ≤ ROUNDS then
      -- Rounds i to i + 7, the first one innermost.
      roundsFrom (i + 8) (round ⟨i + 7, by omega⟩ (round ⟨i + 6, by omega⟩
        (round ⟨i + 5, by omega⟩ (round ⟨i + 4, by omega⟩ (round ⟨i + 3, by omega⟩
          (round ⟨i + 2, by omega⟩ (round ⟨i + 1, by omega⟩ (round ⟨i, by omega⟩ A))))))))
    else if h : i < ROUNDS then roundsFrom (i + 1) (round ⟨i, h⟩ A)
    else A
  termination_by ROUNDS - i

/-! ## The sponge

FIPS 202 §5.2 defines the Keccak family on bit strings `N` and output lengths `d`:

```text
    Keccak[c](N, d) = SPONGE[Keccak-p[1600, 24], pad10*1, 1600 - c](N, d)
```

- Keccak-256 is `Keccak[512](N, 256)`.
- Keccak-512 is `Keccak[1024](N, 512)`.

The padding and the absorbing below take the rate `r` in bytes. -/

/-- The rate of Keccak-256 in bytes: `r = 1600 - c = 1088` bits, with capacity `c = 512` bits.

The rate `1600 - c` is that of Keccak[c] in FIPS 202 §5.2.

Each permutation absorbs this many message bytes.

The Keccak reference, version 3.0, calls Keccak-256 Keccak[r = 1088, c = 512]. -/
def RATE_256 : Nat := 136

/-- The digest length of Keccak-256 in bytes: `d = 256` bits.

FIPS 202 §5.2 defines Keccak[512](N, d); Keccak-256 takes `d = 256`. -/
def DIGEST_LEN_256 : Nat := 32

/-! ## Values as lanes

FIPS 202 §3.1.2 holds the state as lanes, and Appendix B.1 orders the bytes within a lane.

Byte `k` of a value is byte `k mod 8` of its lane `k / 8`, least significant first.

So a value of `8k` bytes is `k` lanes, read and written without moving a byte. -/

/-- A 32-byte value as four lanes: a Keccak-256 digest. -/
@[ext] structure Lanes4 where
  /-- Bytes 0 to 7. -/
  w0 : UInt64
  /-- Bytes 8 to 15. -/
  w1 : UInt64
  /-- Bytes 16 to 23. -/
  w2 : UInt64
  /-- Bytes 24 to 31. -/
  w3 : UInt64
  deriving DecidableEq, Inhabited

/-- The 32 bytes of four lanes, least significant first. -/
def Lanes4.bytes (w : Lanes4) : Vector UInt8 32 :=
  -- Byte j of a lane is its bits 8j to 8j + 7, so the lane shifted down by 8j.
  let b (v : UInt64) (j : UInt64) : UInt8 := (v >>> (8 * j)).toUInt8
  #v[-- Bytes 0 to 7: the first lane
    b w.w0 0, b w.w0 1, b w.w0 2, b w.w0 3, b w.w0 4, b w.w0 5, b w.w0 6, b w.w0 7,
    -- Bytes 8 to 15: the second lane
    b w.w1 0, b w.w1 1, b w.w1 2, b w.w1 3, b w.w1 4, b w.w1 5, b w.w1 6, b w.w1 7,
    -- Bytes 16 to 23: the third lane
    b w.w2 0, b w.w2 1, b w.w2 2, b w.w2 3, b w.w2 4, b w.w2 5, b w.w2 6, b w.w2 7,
    -- Bytes 24 to 31: the fourth lane
    b w.w3 0, b w.w3 1, b w.w3 2, b w.w3 3, b w.w3 4, b w.w3 5, b w.w3 6, b w.w3 7]

namespace Internal

open EthLib.Base (byteAtOrZero)

/-- The lane read from the 8 bytes at index `i`, least significant byte first:

`lane = B[i] + B[i + 1] * 2^8 + B[i + 2] * 2^16 + ... + B[i + 7] * 2^56`

So bit `z` of the lane is bit `z mod 8` of byte `i + z / 8`, by FIPS 202 §3.1.2 and Appendix B.1.

Bytes past the end of the string read as zero. -/
@[inline] def laneAt (bytes : ByteArray) (i : Nat) : UInt64 :=
  -- Byte i + j goes to bits 8j to 8j + 7, so it is shifted by 8j.
  -- The bit ranges are disjoint, so OR adds them without carries.
  (byteAtOrZero bytes i).toUInt64 |||                -- bits  0 to  7
  (byteAtOrZero bytes (i + 1)).toUInt64 <<< 8 |||    -- bits  8 to 15
  (byteAtOrZero bytes (i + 2)).toUInt64 <<< 16 |||   -- bits 16 to 23
  (byteAtOrZero bytes (i + 3)).toUInt64 <<< 24 |||   -- bits 24 to 31
  (byteAtOrZero bytes (i + 4)).toUInt64 <<< 32 |||   -- bits 32 to 39
  (byteAtOrZero bytes (i + 5)).toUInt64 <<< 40 |||   -- bits 40 to 47
  (byteAtOrZero bytes (i + 6)).toUInt64 <<< 48 |||   -- bits 48 to 55
  (byteAtOrZero bytes (i + 7)).toUInt64 <<< 56       -- bits 56 to 63

/-- Lane `i` of `P_i || 0^c`, FIPS 202 §4, Algorithm 8, step 6, with block `P_i` at `start`.

The message is read a lane at a time: `read p` is the lane of its bytes `p` to `p + 7`. -/
@[inline] def blockLane (rate : Nat) (read : Nat → UInt64) (start i : Nat) : UInt64 :=
  -- If 8i + 8 <= rate, the lane is bytes 8i to 8i + 7 of P_i.
  --
  -- A lane is read only when all 8 of its bytes lie in the block, so it never reads past the block.
  --
  -- Bytes 8i to 8i + 7 of P_i are at index start + 8i of the string.
  if 8 * i + 8 ≤ rate then read (start + 8 * i)
  -- Otherwise the lane is zero: past the rate, the lane is in the capacity 0^c.
  --
  -- When the rate is a multiple of 8 bytes, no lane straddles P_i and 0^c.
  --
  -- So every lane past the rate lies wholly in 0^c.
  else 0

/-- The XOR inside FIPS 202 §4, Algorithm 8, step 6, with block `P_i` of `rate` bytes at `start`.

This function returns `S ^ (P_i || 0^c)`, and the permutation `f` follows it.

All 25 lanes are XORed, so every positive rate below 200 bytes that is a multiple of 8 works. -/
@[specialize] def absorbBlock (rate : Nat) (S : State) (read : Nat → UInt64) (start : Nat) :
    State :=
  -- Step 6: for i from 0 to n - 1, let S = f(S ^ (P_i || 0^c)).
  --
  -- lane i is lane i of P_i || 0^c: bytes 8i to 8i + 7 of P_i, or 0 past the rate.
  let lane := blockLane rate read start
  -- Lane i of S, for i < 25, is XORed with lane i of P_i || 0^c.
  --
  -- A rate of 136 bytes fills lanes 0 to 16 with P_i, and lanes 17 to 24 are zero.
  --
  -- A rate of 72 bytes fills lanes 0 to 8, and lanes 9 to 24 are zero.
  --
  -- y = 0
  ⟨S.a0 ^^^ lane 0,     -- S[0, 0] ^ bytes 0 to 7 of P_i
   S.a1 ^^^ lane 1,     -- S[1, 0] ^ bytes 8 to 15 of P_i
   S.a2 ^^^ lane 2,     -- S[2, 0] ^ bytes 16 to 23 of P_i
   S.a3 ^^^ lane 3,     -- S[3, 0] ^ bytes 24 to 31 of P_i
   S.a4 ^^^ lane 4,     -- S[4, 0] ^ bytes 32 to 39 of P_i
   -- y = 1
   S.a5 ^^^ lane 5,     -- S[0, 1] ^ bytes 40 to 47 of P_i
   S.a6 ^^^ lane 6,     -- S[1, 1] ^ bytes 48 to 55 of P_i
   S.a7 ^^^ lane 7,     -- S[2, 1] ^ bytes 56 to 63 of P_i
   S.a8 ^^^ lane 8,     -- S[3, 1] ^ bytes 64 to 71 of P_i
   S.a9 ^^^ lane 9,     -- S[4, 1] ^ bytes 72 to 79 of P_i, or 0 at rate 72
   -- y = 2
   S.a10 ^^^ lane 10,   -- S[0, 2] ^ bytes 80 to 87 of P_i, or 0 at rate 72
   S.a11 ^^^ lane 11,   -- S[1, 2] ^ bytes 88 to 95 of P_i, or 0 at rate 72
   S.a12 ^^^ lane 12,   -- S[2, 2] ^ bytes 96 to 103 of P_i, or 0 at rate 72
   S.a13 ^^^ lane 13,   -- S[3, 2] ^ bytes 104 to 111 of P_i, or 0 at rate 72
   S.a14 ^^^ lane 14,   -- S[4, 2] ^ bytes 112 to 119 of P_i, or 0 at rate 72
   -- y = 3
   S.a15 ^^^ lane 15,   -- S[0, 3] ^ bytes 120 to 127 of P_i, or 0 at rate 72
   S.a16 ^^^ lane 16,   -- S[1, 3] ^ bytes 128 to 135 of P_i, or 0 at rate 72
   S.a17 ^^^ lane 17,   -- S[2, 3] ^ bytes 136 to 143 of P_i, or 0 at rates 72 and 136
   S.a18 ^^^ lane 18,   -- S[3, 3] ^ bytes 144 to 151 of P_i, or 0 at rates 72 and 136
   S.a19 ^^^ lane 19,   -- S[4, 3] ^ bytes 152 to 159 of P_i, or 0 at rates 72 and 136
   -- y = 4
   S.a20 ^^^ lane 20,   -- S[0, 4] ^ bytes 160 to 167 of P_i, or 0 at rates 72 and 136
   S.a21 ^^^ lane 21,   -- S[1, 4] ^ bytes 168 to 175 of P_i, or 0 at rates 72 and 136
   S.a22 ^^^ lane 22,   -- S[2, 4] ^ bytes 176 to 183 of P_i, or 0 at rates 72 and 136
   S.a23 ^^^ lane 23,   -- S[3, 4] ^ bytes 184 to 191 of P_i, or 0 at rates 72 and 136
   S.a24 ^^^ lane 24⟩   -- S[4, 4] ^ bytes 192 to 199 of P_i, or 0 at rates 72 and 136

/-- XOR the byte `b` into the state, at byte `p` of the block, if its lane is in the rate.

Byte `p` is byte `p mod 8` of lane `p / 8`, so `b` is shifted up by `8 * (p mod 8)` bits.

A byte whose lane is not wholly in the rate is not absorbed, as in a block.

At a rate that is a multiple of 8 bytes, every byte below the rate is absorbed. -/
def xorBlockByte (rate : Nat) (S : State) (p : Nat) (b : UInt8) : State :=
  if 8 * (p / 8) + 8 ≤ rate then S.xorLane (p / 8) (b.toUInt64 <<< (8 * (p % 8)).toUInt64)
  else S

/-- The output of FIPS 202 §4, Algorithm 8, steps 7 to 9, for `d = 256` bits.

The digest is `Trunc_256(S)`, lanes 0 to 3 of the state. -/
@[inline] def squeezeLanes256 (S : State) : Lanes4 :=
  -- Step 7: let Z be the empty string.
  --
  -- Step 8: let Z = Z || Trunc_r(S).
  --
  -- Step 9: if d ≤ |Z|, then return Trunc_d(Z); else continue.
  --
  -- Here d = 256 ≤ r = 1088, so step 9 returns at once, and step 10 never runs.
  --
  -- By FIPS 202 §3.1.2, lane (x, 0) holds bits 64x to 64x + 63 of S.
  --
  -- So lanes 0 to 3 hold bits 0 to 255.
  --
  -- Lanes S[0, 0], S[1, 0], S[2, 0] and S[3, 0]: bits 0 to 255 of S.
  ⟨S.a0, S.a1, S.a2, S.a3⟩

/-- The output of FIPS 202 §4, Algorithm 8, steps 7 to 9, for `d = 256` bits, as bytes.

It is the 32 bytes of lanes 0 to 3, least significant byte first. -/
def squeeze256 (S : State) : Vector UInt8 DIGEST_LEN_256 :=
  (squeezeLanes256 S).bytes

/-- Absorb `n` blocks of `rate` bytes from index `start` on, in order, one permutation each.

This is FIPS 202 §4, Algorithm 8, step 6.

The blocks are read in place, so a long message is never copied block by block.

The permutation is a computation in a monad, called once per block, in block order. -/
@[specialize] def absorbBlocks {m : Type → Type} [Monad m] (f : State → m State) (rate : Nat)
    (read : Nat → UInt64) : Nat → Nat → State → m State
  | 0, _, S => pure S
  | n + 1, start, S => do
    absorbBlocks f rate read n (start + rate) (← f (absorbBlock rate S read start))

end Internal

/-- The absorbing phase of FIPS 202 §4, Algorithm 8, up to its last permutation.

It is steps 1 to 6, except that the last block is XORed into the state but not permuted:

- every block `P_i` with `i < n - 1` goes through `S = f(S ^ (P_i || 0^c))`;
- the last block gives `S ^ (P_{n-1} || 0^c)`.

The state after the absorbing phase is `f` of this state.

A caller that hashes many messages differing only in their last block can share all the rest.

The rate must be positive, below 200 bytes and a multiple of 8 bytes, as for the absorbing phase.

It assumes the byte `suffix` is at most 6 suffix bits, then the first 1 bit of pad10*1.

The message `N` has `len` bytes, and `read p` is its lane of bytes `p` to `p + 7`, for `8 ∣ p`.

Its bytes from `len` on must read as zero, as `P` holds the padding there. -/
@[specialize] def Internal.stateBeforeLastPermutation {m : Type → Type} [Monad m]
    (f : State → m State) (rate : Nat) (suffix : UInt8) (len : Nat) (read : Nat → UInt64) :
    m State := do
  -- There are n - 1 = len(N) / r blocks before the last one, since n = len(N) / r + 1.
  --
  -- Steps 1 and 2: the k = n - 1 blocks of P = N || pad(r, len(N)) before the last are in N.
  let k := len / rate
  -- Steps 3 to 6 for i < n - 1: from S = 0^b, S = f(S ^ (P_i || 0^c)), with P_i read from N.
  let S ← Internal.absorbBlocks f rate read k 0 State.zero
  -- The last block gives S ^ (P_{n-1} || 0^c), with no permutation after it.
  --
  -- The last block P_{n-1} starts with the rest of N, read in place; bytes past N read as zero.
  let S := Internal.absorbBlock rate S read (rate * k)
  -- The suffix byte is byte len(N) mod r of the last block.
  --
  -- It holds the suffix bits of FIPS 202 §6.2 from bit 0 on, then the first 1 bit of the padding.
  --
  -- Keccak-256 and Keccak-512 have no suffix bits, so their byte is 0x01.
  --
  -- SHAKE has the suffix 1111, so its byte is 0x1F, as in FIPS 202 Appendix B.2, Table 6.
  --
  -- With at most 6 suffix bits, bit 7 stays free for the final 1 bit when both share a byte.
  let S := Internal.xorBlockByte rate S (len % rate) suffix
  -- The final 1 bit is bit 7 of byte r - 1; with one padding byte, both bits share it.
  return Internal.xorBlockByte rate S (rate - 1) 0x80

/-- The absorbing phase, FIPS 202 §4, Algorithm 8, steps 1 to 6, at a rate of `rate` bytes:

1. Let `P = N || pad(r, len(N))`.
2. Let `n = len(P) / r`.
3. Let `c = b - r`.
4. Let `P_0, ..., P_{n-1}` be the unique strings of length `r` with `P = P_0 || ... || P_{n-1}`.
5. Let `S = 0^b`.
6. For `i` from 0 to `n - 1`, let `S = f(S ^ (P_i || 0^c))`.

Here `N` is the message followed by its suffix bits, `b = 1600`, and `pad` is pad10*1.

It assumes the byte `suffix` is at most 6 suffix bits, then the first 1 bit of pad10*1.

The rate must be positive and below 200 bytes, since FIPS 202 §4 asks `0 < r < b`.

FIPS 202 defines no sponge at other rates.

The rate must also be a multiple of 8 bytes, so that each lane lies wholly in `P_i` or in `0^c`.

FIPS 202 §4 defines the sponge for any permutation `f`, so the permutation is an argument.

The permutation is a computation in a monad, so a proof can pass a query to a random permutation.

The sponge never calls the inverse of the permutation.

The message has `len` bytes before its suffix, read a lane at a time, and zero bytes after. -/
@[specialize] def Internal.spongeAbsorb {m : Type → Type} [Monad m] (f : State → m State)
    (rate : Nat) (suffix : UInt8) (len : Nat) (read : Nat → UInt64) : m State := do
  -- The absorbing phase ends with the last permutation of step 6.
  --
  -- So it is that permutation applied to the state just before it.
  f (← Internal.stateBeforeLastPermutation f rate suffix len read)

/-- Keccak-256 of a message read a lane at a time, `KECCAK[512](N, 256)` of FIPS 202 §5.2.

The permutation `f` takes the place of Keccak-f[1600].

It is called once per block of the padded message.

The message has `len` bytes, and `read p` is its lane of bytes `p` to `p + 7`, for `8 ∣ p`.

Its bytes from `len` on must read as zero.

A reader that breaks those conditions gives no Keccak-256 digest, so this is internal. -/
@[inline] def Internal.keccak256Read {m : Type → Type} [Monad m] (f : State → m State)
    (len : Nat) (read : Nat → UInt64) : m Lanes4 :=
  -- KECCAK[c](N, d) = SPONGE[KECCAK-p[1600, 24], pad10*1, 1600 - c](N, d).
  --
  -- So c = 512, d = 256, and r = 1600 - c = 1088 bits, that is 136 bytes.
  --
  -- Unlike SHA3-256 of §6.1, the message N gets no 01 suffix before the padding.
  --
  -- Algorithm 8, steps 1 to 6: absorb N at r = 136 bytes, with f in place of KECCAK-p[1600, 24].
  --
  -- Steps 7 to 9: the digest is Trunc_256(S), as d = 256 ≤ r = 1088, with no further call of f.
  --
  -- The digest is the four lanes of Trunc_256(S): lanes 0 to 3, bits 0 to 255 of the state.
  Internal.squeezeLanes256 <$> Internal.spongeAbsorb f RATE_256 0x01 len read

/-- Keccak-256 of a byte string over a permutation `f` in a monad, with the digest as four lanes.

The bytes are read a lane at a time, and the digest stays as the lanes the sponge squeezes. -/
@[inline] def keccak256ToLanesWith {m : Type → Type} [Monad m] (f : State → m State)
    (msg : ByteArray) : m Lanes4 :=
  Internal.keccak256Read f msg.size (Internal.laneAt msg)

/-- Keccak-256 of a byte string over a permutation `f` in a monad.

The bytes are read a lane at a time, and the digest's lanes are written back as bytes. -/
@[inline] def keccak256With {m : Type → Type} [Monad m] (f : State → m State)
    (msg : ByteArray) : m (Vector UInt8 DIGEST_LEN_256) :=
  Lanes4.bytes <$> keccak256ToLanesWith f msg

/-- Keccak-256 of a byte string, `KECCAK[512](N, 256)` of FIPS 202 §5.2.

The bytes are read a lane at a time, and the digest's lanes are written back as bytes. -/
def keccak256 (msg : ByteArray) : Vector UInt8 DIGEST_LEN_256 :=
  -- The sponge over f = KECCAK-p[1600, 24], in the identity monad.
  Id.run (keccak256With (fun S => pure (keccakF S)) msg)

end ERC8441.EthLib.Cryptography.Hash.Keccak
