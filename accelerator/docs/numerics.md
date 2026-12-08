# Numerics contract

v0, 2026-12-07. Drafted by Michael (with Claude) from Matthew's "Maia-3 Integer FPGA Model
Specifications", section 2 (recurrent plain20-s17 W8A16). **Owner: Hoang** (review and sign
every row, with Matthew). Values come from `rtl/common/accel_pkg.sv` v2.

This file is the integer arithmetic contract for the whole accelerator. The Python reference
(`scripts/ref/`) and the RTL must both follow it **bit for bit**. If a rule you need is not
here, stop and ask Hoang; do not pick one yourself or copy one from a library.
It wins over the summary table in `CLAUDE.md` section 5.

Status words: **Spec** = in Matthew's document. **Open, Hoang to figure out** = not in the
document; Hoang gets it from Matthew's handoff bundle (width ledger, packed manifest,
`OPERATOR_MAP.json`, golden NPZ) or from Matthew.
**Signed** = Hoang (and Matthew where it is a model choice) agreed. Nothing is Signed yet.

Notation: `>>` is an arithmetic (sign-filling) right shift, which rounds toward minus
infinity. `//` is floor division on non-negative numbers. `INTn` signed, `UINTn` unsigned.

---

## N1. Number formats

| | |
| --- | --- |
| Rule | Two's complement. No floats anywhere in the inference compute path (offline export may use floats) |
| Weights | INT8, symmetric, codes in [-127, 127] (never -128). One scale per output row, chosen offline from the row's max absolute weight |
| Activations | INT16 containers, saturated to [-32768, 32767] (W8A16). Each tensor boundary has a static calibrated scale |
| Status | Spec |

## N2. Rounding: two different rules

There are two rounding rules, used in different places. Using the wrong one changes results.

**Requant rounding: ties go toward plus infinity.**
`rnd_up(x, s) = (x + (1 << (s-1))) >> s`, and `rnd_up(x, 0) = x`.

**`round_divide(n, d)`: ties go away from zero** (d > 0).
`round_divide(n, d) = sign(n) * ((abs(n) + d // 2) // d)`

| Input | Requant, M = 1, sh = 1 | `round_divide(n, 2)` |
| --- | --- | --- |
| 3 (1.5) | 2 | 2 |
| -3 (-1.5) | **-1** | **-2** |
| 5 (2.5) | 3 | 3 |
| -5 (-2.5) | **-2** | **-3** |

More `round_divide` checks: `(5, 4) = 1`, `(-6, 4) = -2`, `(6, 4) = 2`, `(-31, 64) = 0`,
`(-32, 64) = -1`, `(32, 64) = 1`.

Where each is used:

- `rnd_up`: requant (N4), the softmax normalization (N7).
- `round_divide`: Elo interpolation (N15), pooling (N14), norm input conversion and
  normalization (N13).

Status: Spec.

## N3. Saturation

`sat_n(x)` clamps to [-2^(n-1), 2^(n-1) - 1]. `usat_n(x)` clamps to [0, 2^n - 1].
Saturation happens only where a rule says so. Never clip an intermediate early (see N12).
Status: Spec.

## N4. Requant

```
x = acc >> pre                        # arithmetic, no rounding
p = x * M                             # M unsigned
r = 0 if sh == 0 else 1 << (sh - 1)
y = sat_dest((p + r) >> sh)
```

| Item | Width |
| --- | --- |
| `acc >> pre` | must fit 27 signed bits (the exporter picks `pre` so it does) |
| `M` | 17 bits, unsigned |
| `x * M` | 44 signed bits |
| `p + r` scratch | 64 bits |
| destination | 16 (activations), 32 (residual branches, N12), as each plan says |

Packed requant word, 32 bits, little-endian in the image, upper bits zero:
`pre = word[5:0]`, `M = word[22:6]`, `sh = word[28:23]`.

One coefficient per output row (per `mme` column) for ordinary layers. Some boundaries use
a vector of coefficients (one per lane or per row); the image holds 62 scalar words and
152 vector descriptors pointing at 48 unique vector tables.

The coefficient is chosen per **logical** block (0 to 15), not per weight bank: the same
weights see different grids on different passes. `OPERATOR_MAP.json` gives the mapping.

Examples (destination INT16): `acc = -7, pre = 1` gives `x = -4` (floor, not -3).
`acc = 2^30, pre = 0, M = 1, sh = 0` saturates to 32767; `-2^30` to -32768.

Status: Spec. **Open, Hoang to figure out:** the operator map and per-tensor values (bundle).

## N5. Bias

Biased layers add an exported integer bias code **in accumulator units**, before requant:
`bias_code = round_to_even(bias / (input_scale * row_weight_scale))`, computed offline.
In `mme` it is added in the drain.
Status: Spec. **Open, Hoang to figure out:** bias code width (32 assumed in `accel_pkg`, check the width ledger).

## N6. Accumulator widths (never wrap)

| Sum | Bits |
| --- | --- |
| Dense W8 x A16 dot, up to 384 terms, before bias | 32 signed |
| QK, 48 terms, full-range INT16 x INT16 | 37 signed |
| Policy from.to, 192 terms | 39 signed |
| Fused softmax numerator `sum(e * V)`, 64 terms | 38 signed |
| Softmax denominator `sum(e)` | 22 unsigned |
| Softmax reciprocal `R` | 21 unsigned |
| MAC accumulator (`MAC_ACC_W`) | 40 signed, covers every row |
| Requant product / wide scratch | 44 / 64 signed |

Status: Spec.

## N7. Attention scores and softmax (fused normalized reciprocal)

**Scores.** QK (37 bits) and GAB (N16) are requantized **separately** to signed Q6
(1/64 nat per code), then added in wide scratch:
`score = align_Q6(QK) + align_Q6(GAB)`.
The QK coefficient includes 1/sqrt(48).

**Delta.** `row_max` is the max of `score` over all 64 keys of the query row, computed
**after** alignment (not on the raw accumulator).
`delta = clamp(row_max - score, 0, 1023)` (UINT10). At least one key has delta 0.

**Exponent.** `e = EXP_ROM[delta]`, UINT16, with
`EXP_ROM[k] = floor(65535 * exp(-k / 64) + 0.5)`.

| k | 0 | 1 | 2 | 3 | 64 | 512 | 754 | 755 to 1023 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| EXP_ROM | 65535 | 64519 | 63519 | 62534 | 24109 | 22 | 1 | 0 |

The full table has 1,024 entries. A compact ROM may store 0 to 754 and return 0 from 755
up; both give the same results. `rtl/sfu/exp_lut.mem` matches this formula at every entry.

**Sums.** Per query row: `D = sum(e)` over 64 keys (UINT22, range 65,535 to 4,194,240) and,
per value channel c, `N[c] = sum(e * V[c])` (38 bits). No probability tensor is formed.

**Normalization** (the release uses this variant only):
```
shift = 20 + floor_log2(D)                     # 35 to 41
R     = ((1 << shift) + D // 2) // D           # UINT21, one per query row, shared by its 48 channels
out   = (N[c] * R + (1 << (shift - 1))) >> shift
```
then requant `out` from V's grid to the attention-output grid (N4).

Worked examples:

| Row | D | shift | R | Result |
| --- | --- | --- | --- | --- |
| All 64 scores equal, every V = 100 | 4,194,240 | 41 | 524,296 | 100 (also exact for V = -100, 32767, -32768) |
| One key at delta 0, the rest at delta >= 755, V = -100 | 65,535 | 35 | 524,296 | -100 |
| Two keys at delta 0, the rest zero, V = 1 and 2 (true mean 1.5) | 131,070 | 36 | 524,296 | **1** |
| Same with V = -1 and -2 | 131,070 | 36 | 524,296 | **-1** |

The last two rows are the point of this rule: exact division would round 1.5 to 2 and
-1.5 to -2. The reciprocal gives 1 and -1, and that is what the golden data contains.
Implement exactly this formula, not exact division and not the probability-code variant.

`N[c] * R` needs about 59 bits: more than one DSP48E2 multiply.

**Ordering.** Compute the full 64-key row maximum before any exponent. A running maximum
that rescales already-rounded exponents changes the result.

Status: Spec. **Open, Hoang to figure out:** the bit width of the aligned Q6 score (bundle).

## N8. ROM files

A committed ROM file (`.mem`) is the definition. Its generator script must reproduce it byte
for byte, a test checks that, and the table must equal Matthew's exported table.
Status: Proposed. **Open, Hoang to figure out:** compare `exp_lut.mem` and the GELU table against the export.

## N9. Activations: ReLU and GELU

**ReLU** (value and ponder hidden layers): `max(x, 0)` on the existing grid. No requant.

**GELU** (MLP and GAB generator):

1. Convert the INT16 input to Q10 with the N13 conversion: `z = round_divide(q * mult_Q30, 2^20)`.
2. Look up the erf-based GELU table (Q12 output, signed):
   - `z < -4105`: 0
   - `-4105 <= z <= 4105`: `GELU_ROM[z + 4105]`, 8,211 signed INT16 entries
   - `z > 4105`: `4 * z` (Q10 to Q12), kept wide until requant
3. Requant the Q12 result to A16 (N4).

The compact ROM reconstructs Matthew's full 32,769-entry INT32 table and its tails exactly.
Status: Spec. **Open, Hoang to figure out:** the table contents (from the export).

## N10. Norm input

The norm input is the INT16 saturated residual sum from N12, so it can be stored as INT16.
No wide second pass is needed.
Status: Spec.

## N11. Activation storage

Every activation bank stores INT16. Wide values (accumulators, scores, sums) exist only on
the `mme` drain stream, in the score bank, and inside special-function units.
Status: Spec.

## N12. Residual add

```
a = requant(attn_or_mlp_branch, to the residual grid, dest 32 bits)
b = requant(residual_input,     to the same grid,     dest 32 bits)
s = sat_16(a + b)          # added in wide scratch, saturated ONCE
```

Clipping either branch to INT16 before the add changes the answer.
After attention: `RMSNorm(s)`. After the MLP: `RMSNorm(s)`. Then on to the next logical block.
Status: Spec.

## N13. RMSNorm and LayerNorm

For a vector of n INT16 codes `q` on scale `s`:

```
z_i  = round_divide(q_i * mult_Q30, 2^20)          # Q10; mult_Q30 = round(s * 2^30), offline
LayerNorm only:  z_i = z_i - round_divide(sum(z), n)
var  = (sum(z_i^2) + n // 2) // n + eps_Q20
std  = max(1, isqrt(var))                          # floor integer square root
y_i  = round_divide(z_i * 4096, std)               # Q12
y_i  = round_divide(y_i * gain_Q16_i, 65536)
LayerNorm with bias:  y_i = y_i + bias_Q12_i
out_i = requant(y_i, to A16)
```

| Norm | n | Where |
| --- | --- | --- |
| Block RMSNorm (2 per block) | 192 | After each residual add, per square |
| GAB LayerNorm 1 | 64 | GAB generator, on the pooled vector |
| GAB LayerNorm 2 | 256 | GAB generator |
| Final LayerNorm | 192 | Per square, after logical block 15 |
| Pooled LayerNorm | 192 | Value and ponder, on the mean-pooled state |

`round_divide(z * 4096, std)` is an exact per-element division by a per-row `std`: a
reciprocal-multiply is only allowed if it is proven bit-identical for every input.
`isqrt(10) = 3`. A zero-variance row gives `std = max(1, isqrt(eps_Q20))`.
Status: Spec. **Open, Hoang to figure out:** `eps_Q20`, `mult_Q30` widths and values, and the width of `sum(z^2)` (bundle).

## N14. Mean pooling

`mean_c = round_divide(sum over 64 squares of x_c, 64)`, on the input grid (no requant).
Used for the GAB generator input (every logical block) and for value and ponder.
Status: Spec.

## N15. Input encoding (PS side, Paul)

- Board bits: 0 or 32767 (INT16).
- Elo: clamp each integer rating `e` to [0, 5000], then per channel
  `round_divide(e * L + (5000 - e) * H, 5000)`, where `L` is the exported tensor `low`
  (multiplied by `e`) and `H` the other endpoint. Endpoint codes were exported with
  `round_to_even(32767 * embedding)`.
- Per square: [96 board, 128 mover Elo, 128 opponent Elo] = 352 features, aligned to the
  input grid, then the biased input projection.

Status: Spec.

## N16. GAB expansion

`bias[h][q][k] = sum over r of coef[h][r] * basis[64*q + k][r]`, r = 0 to 63, with INT8 basis
codes and coefficient codes from the generator (N13 LayerNorm(256) output, requantized).
Each basis row has its own scale, so aligning GAB to Q6 needs a coefficient per
(query, key) pair: in `mme` terms, a per-lane multiplier that changes with the key.
Recomputed at every logical block.
Status: Spec. **Open, Hoang to figure out:** coefficient table layout (bundle).

## N17. Output heads

- **Base policy:** `from.to` over 192 terms (39 bits), requant with 1/sqrt(192) folded into the
  coefficient, to signed 16 bits. Index `64 * from + to`.
- **Promotion:** bias-free [4, 192] projection of the eight rank-8 destination vectors, requant
  (coefficient includes sqrt(192)) to the common policy grid, then added to its rank-7 to
  rank-8 base code **without a final clip**, keeping 17 signed bits. Index
  `4096 + 4 * (8 * from_file + to_file) + piece`, pieces q, r, b, n.
- **WDL** (loss, draw, win) and **ponder**: signed 16 bits.
- The core outputs raw codes. The PS applies the raw output scales, masks illegal moves, and
  runs softmax if it needs probabilities.

Status: Spec. **Open, Hoang to figure out:** which vectors feed the promotion projection (ask Matthew).

---

## Required test vectors (every unit)

From `CLAUDE.md` section 9, plus Matthew's acceptance list:

- Both saturation rails at each output width; rounding ties of both signs (N2 table).
- Largest-magnitude operands; zeros.
- Softmax: row maximum at lane 0 and lane 63, tied maxima, an all-equal row,
  delta 754 / 755 (EXP cutoff), the two-key example above.
- Norm: zero variance.
- At least 10,000 random words per unit; input A, then B, then A again.
- Whole model: black orientation, all four promotion slots, layer-to-layer requant,
  pass boundaries (logical blocks 3 to 4, 7 to 8, 11 to 12), state reset between requests.
  Compare raw policy, WDL and ponder codes against the golden NPZ before masking or softmax.

## Open items: Hoang to figure out

From Matthew's handoff bundle, or by asking Matthew.

1. Bias code width (N5).
2. Aligned Q6 score width (N7).
3. GELU table contents; EXP table byte-for-byte check against the export (N8, N9).
4. `eps_Q20`, `mult_Q30` values and widths; `sum(z^2)` width (N13).
5. Operator map: which coefficient each logical block uses (N4).
6. Promotion input vectors (N17).
