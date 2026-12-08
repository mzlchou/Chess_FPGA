# CLAUDE.md: chess accelerator (`accelerator/`)

Instructions for any Claude session working in this folder. Read all of it before writing code.
Maintained by Michael. Last updated 2026-12-07. If this file and the code disagree, report the
difference; do not silently follow either one.

## 1. First, ask who you are working with

If the person has not said, ask: "Which teammate am I working with: Michael, Hoang or Paul?"
Then stay in that person's lane.

| Person | Writes | Folders | Signs off on |
| --- | --- | --- | --- |
| Michael (lead) | Compute core, integration, block design, CPU and DPU baselines | `rtl/common`, `rtl/core`, `bd`, `scripts/*.tcl`, `sw/baselines` | Architecture, `accel_pkg`, register map, this file |
| Hoang | Special-function units, the Python integer reference, `numerics.md`, `export.py` | `rtl/sfu`, `scripts/ref`, `scripts/export.py`, `docs/numerics.md` | Every numerics convention (with Matthew) |
| Paul | Stream adapters, weight loader, PS runtime, board bring-up | `rtl/io`, `sw`, `docs/bringup.md` | Runtime API, blob loading, bring-up |
| Matthew | The model: distillation, quantization choices, training, quality | `model/` | Model structure, scales, golden data |

- Do not edit a file another person owns on your own initiative. Draft the change as a diff or a
  message for them instead, and say why.
- Shared files (`accel_pkg.sv`, `numerics.md`, the register map, this file) change only with the
  owner's approval. Show the diff first.
- Model-side work is Matthew's. Do not do it, and do not present any size, scale or range as his
  unless it is in a file he committed or in section 4 below.
- Before touching any existing file, run `git fetch --all` and `git log --follow <file>`. Older
  work may still sit on a branch (for example `sfu/exponential`), so check every branch.

## 2. What we are building

A custom RTL inference accelerator on an AMD Kria KR260 (K26 SOM, `xck26-sfvc784-2LV-c`,
Vivado 2023.2, one 100 MHz clock) that runs a distilled Maia-3 chess transformer entirely in
fabric: one inference per move, batch 1, no search. It is compared with a CPU-only path and an
AMD DPU path on latency and energy per inference.

Budget: 1,248 DSP48E2 (27 x 18 multiply, 48-bit accumulate), 144 BRAM36 (at most 72 bits
wide), 64 URAM288 (72 bits x 4,096), about 117K LUTs. A 512-bit word costs 8 BRAM36 at any
depth up to 512, so shallow wide memories go in distributed RAM.

## 3. Rules that do not bend

1. **Bit-exact.** RTL must equal the Python integer reference at every unit and every layer
   boundary, with zero differing bits. "It plays reasonable chess" proves nothing.
2. **Reference first.** For each unit write `scripts/ref/<unit>.py` (NumPy, integers only) before
   the RTL. The same file generates the test vectors.
3. **One reference.** There is exactly one implementation of each integer op. Proposed home:
   `scripts/ref/`, imported by Matthew's code in `model/`. Never write a second version of an op
   anywhere. If you find two, stop and report it.
4. **`docs/numerics.md` is the contract.** If a convention you need is not there, stop and ask
   Hoang. Do not pick one yourself, and do not copy one from a library.
5. **Never invent model numbers.** No scale, range, table size or width may come from the 23M,
   79M or 98M teachers. Those ranges do not transfer to the student.
6. **Everything is a parameter.** Modules take parameters that default to `accel_pkg` values.
   Every unit must also build and pass at a small size (for example 4 lanes, 2 columns) and at
   the 3M alternate: d = 192 with 6 heads of 32, 8 blocks x 1 pass.
7. **Honest status.** Report only what you ran: simulator name and version, check count, error
   count. Never write "verified in Vivado" or "synthesizes to N DSPs" unless a person pasted the
   Vivado output into the conversation.

## 4. Model facts (Matthew, Dec 7, 2026)

Source of truth: Matthew's "Maia-3 Integer FPGA Model Specifications" (Dec 2026), section 2, the
recurrent plain20-s17 W8A16 student, 1,782,340 parameters. This is the model we build. Every value
is also in `rtl/common/accel_pkg.sv` (v2). Exact offsets, coefficients and widths come from his
handoff bundle (packed binary, `OPERATOR_MAP.json`, packed manifest, width ledger, golden NPZ),
which we do not have in the repo yet.

| Item | Value | Status |
| --- | --- | --- |
| Width, heads, MLP | d = 192, 4 heads of 48 (channel = 48*head + lane), MLP 192 -> 384 -> 192 with GELU | Final for now |
| Blocks | 4 distinct blocks run 4 times = 16 logical blocks. Weight bank = logical_block % 4. Requant and norm coefficients are chosen per logical block from `OPERATOR_MAP.json`, not per weight bank | Final for now |
| State | Every request starts from the input projection and carries the 64 x 192 state through all 16 logical blocks. Readout once, after logical block 15. Clear all state between requests | Final for now |
| Input | 64 squares x 352 features: 8 frames x 12 planes = 96 board bits (0 or 32767), plus two 128-wide Elo embeddings (mover, opponent). Biased input projection [192, 352] | Confirmed |
| QKV | One bias-free [576, 192] matrix, split Q, K, V in that order, each requantized separately | Confirmed |
| Block | Post-norm: `x = RMSNorm(sat16(align(x) + align(attn(x))))`, then the same for the MLP | Confirmed |
| GAB | Mean-pool the state, then biased [64, 192] -> GELU -> LayerNorm(64) -> biased [256, 64] -> GELU -> LayerNorm(256), reshape [4, 64], dot with one shared [4096, 64] INT8 basis (row = 64*query + key). Recomputed at every logical block | Confirmed |
| After the last block | Per-square LayerNorm(192). Value and ponder mean-pool, then their own LayerNorm(192) | Confirmed |
| Policy | Bias-free [192, 192] from and to projections; 4,096 base codes = from.to over 192, index 64*from + to, INT16. Promotion: bias-free [4, 192] on the to-vectors of rank-8 squares, added to rank-7 -> rank-8 base codes at 17 signed bits, 256 codes at 4096 + 4*(8*from_file + to_file) + piece, pieces q r b n | Confirmed. Which vectors feed promotion: ask Matthew |
| Value / ponder | Biased [192, 192] -> ReLU -> biased [3, 192] (loss, draw, win), and a separate [192, 192] -> ReLU -> [1, 192] | Confirmed |
| Size | INT8 matrices 1,773,056 B (includes the 262,144 B basis); all packed static constants 1,924,838 B | Confirmed |
| Raw output scales | Policy 0.0005399280389416777, WDL 0.0001868481754940139, ponder 0.000015023341893269363 (PS only) | This checkpoint only |
| Alternate | 3M all-int audit model: d = 192, 6 heads x 32, 8 blocks x 1 pass, GAB 192 -> 64 -> 384. ~3.13 MB of INT8 matrices: does not fit on chip, reference only | Parameters, not forks |

The PS keeps the current position and the seven before it. Each frame is canonicalized with that
frame's own side to move (Black: reflect ranks and swap colors). Short history repeats the oldest
available frame. The model has no memory between calls.

## 5. Numerics contract and its status

Hoang owns this table. Short form only: `docs/numerics.md` (v0, Dec 7) is the contract and wins
if they differ. It has the exact formulas, widths, worked examples, required test vectors and open
items, plus N15 (input encoding), N16 (GAB expansion) and N17 (output heads). Rows changed on
Dec 7 to match Matthew's spec are marked.

| # | Convention | Status |
| --- | --- | --- |
| N1 | Two's complement. `INTn` signed, `UINTn` unsigned. No floats in a reference's compute path | Agreed |
| N2 | Two rounding rules (changed Dec 7). Requant ties go toward +infinity: `(x + (1 << (s-1))) >>> s`, identity for s = 0. `round_divide(n, d) = sign(n) * ((abs(n) + floor(d/2)) // d)` rounds ties away from zero. Example: requant -3 with M = 1, sh = 1 gives -1; `round_divide(-3, 2)` gives -2 | Matthew's spec |
| N3 | `sat_n` clamps to [-2^(n-1), 2^(n-1) - 1]; `usat_n` to [0, 2^n - 1] | Agreed |
| N4 | Requant: `y = sat(((acc >>> pre) * M + r) >>> sh)`, `r = sh ? 1 << (sh-1) : 0`. `acc >>> pre` at most 27 signed bits, `M` unsigned 17 bits, product 44 signed bits, 64-bit scratch. One coefficient per output row (per column in `mme`). Packed word: `pre` [5:0], `M` [22:6], `sh` [28:23], upper bits zero | Matthew's spec |
| N5 | Bias is stored at accumulator scale, `round_to_even(bias / (in_scale * row_w_scale))`, and added in the `mme` drain, before requant. Width not in the spec (32 assumed, check the width ledger) | Spec, width open |
| N6 | Accumulators never wrap. Widths from the spec: dense W8 x A16 32 bits before bias, QK 37, policy 39, fused V numerator 38, softmax denominator 22 unsigned, reciprocal 21 unsigned. MAC accumulator 40 bits | Matthew's spec |
| N7 | Softmax, fused normalized reciprocal (changed Dec 7). QK and GAB are each aligned to signed Q6 (1/64 nat), then added. `delta = clamp(row_max - score, 0, 1023)` with the max over all 64 keys of the aligned score. `e = EXP_ROM[delta]`, `EXP_ROM[k] = floor(65535 * exp(-k/64) + 0.5)`, zero from 755 up. `D = sum(e)`, `N[c] = sum(e * V[c])`. `shift = 20 + floor_log2(D)`, `R = ((1 << shift) + floor(D/2)) // D`, `out = (N[c] * R + (1 << (shift-1))) >>> shift`, then requant to the attention-output grid. No probability tensor. A running max that rescales rounded exponents changes the result | Matthew's spec |
| N8 | A committed ROM file is the definition. Its generator must reproduce it byte for byte, and a test checks that. It must also equal Matthew's exported table | Proposed |
| N9 | ReLU is `max(x, 0)` on the existing grid. GELU (changed Dec 7): convert to Q10 as in N13, look up the erf GELU table, Q12 out, requant to A16. Compact ROM: 8,211 INT16 entries for Q10 -4105..4105; below that 0, above it `4 * z` kept wide until requant | Matthew's spec |
| N10 | Norm input is the saturated INT16 residual sum (N12), so it can be stored as INT16; no wide second pass is needed (changed Dec 7) | Matthew's spec |
| N11 | Activations are INT16 containers, saturated to [-32768, 32767] (W8A16) | Matthew's spec |
| N12 | Residual (changed Dec 7): requantize both branches to the same grid with 32-bit outputs, add in wide scratch, then saturate the sum once to INT16. Clipping either branch to INT16 first changes the answer | Matthew's spec |
| N13 | Norm (new). `z = round_divide(q * Q30mult, 2^20)` (Q10). LayerNorm subtracts `round_divide(sum z, n)`; RMSNorm does not. `var = (sum z^2 + floor(n/2)) // n + eps_Q20`, `std = max(1, isqrt(var))` (floor). `y = round_divide(z * 4096, std)` (Q12), `* gain_Q16`, `round_divide(., 65536)`, `+ bias_Q12`, requant to A16. n = 192 (block RMSNorm, final and pooled LayerNorm), 64 and 256 (GAB LayerNorms). The division is exact, per element | Matthew's spec |
| N14 | Pooling (new): sum over the 64 squares, then `round_divide(sum, 64)`, on the input grid | Matthew's spec |

## 6. Architecture in one page

- **One engine.** `mme` is 64 lanes x COLS columns of `pe` (one DSP MAC each), time-multiplexed
  over every matmul. COLS = 8 for now.
- **Feature-major memory.** One word = one feature for all 64 squares; lane i is square i. A
  matmul walks down feature words. Nothing is transposed in hardware.
- **Single vectors live on lane 0** (GAB generator, value head). Other lanes must stay defined.
- **Four operand modes:** `AXW` (activation word x weight word), `AXA_QK` (QK^T over 48 steps
  and the policy from.to dot over 192), `AXA_AV` (fused e.V: lane word = UINT16 EXP codes of one
  key, column = V of that key, with V in COLS banks; also sums the denominator), `GAB_MIX`
  (basis word for one (key, rank) x one coefficient per head).
- **Recurrence.** A controller runs logical blocks 0..15. Weight addresses use
  `logical_block % 4`; requant and norm coefficients use the full logical index (16 sets).
- **The drain.** After each pass `mme` emits one column of 64 accumulators per beat. A 64-lane
  adder there adds the bias. GAB is not added here: QK and GAB are each aligned to Q6 first, then
  added, and the softmax row maximum is taken over that aligned score, not over the raw
  accumulator. Wide values exist only on this stream and in one score bank.
- **Softmax banks.** One head at a time: aligned scores, then the EXP codes `e` (64 x 64 UINT16,
  replacing the old probability bank), the denominator per query, and one 21-bit reciprocal per
  query shared by the head's 48 channels.
- **GAB basis memory.** The [4096, 64] basis lives in its own 512-bit-wide memory (4,096 words,
  about 8 URAM), one lane word per (key, rank), so `GAB_MIX` gets one word per cycle. Through
  the 64-bit weight stream it would take 8 cycles per word, about 5 ms per move. The basis has
  one scale per row (per query/key pair), so aligning GAB to Q6 needs a per-lane multiplier.
- **Special-function units** are 64 independent lanes fed word by word: `requant`, `softmax`,
  norm, `activation`. `lane_reduce` is the only cross-lane unit. Lookup tables are time-shared
  through a few ROM ports, never replicated 64 times.
- **`requant` is shared** (`rtl/sfu/requant.sv`, N4). It takes one requant word per lane: the
  same word on every lane for an ordinary layer (one coefficient per output column = one drain
  beat), or different words per lane for vector tables such as the GAB alignment. It saturates
  to 16 bits, or to 32 bits for the residual branches (N12). Softmax and norm do their own
  scaling (N7, N13), not through `requant`.

## 7. Interfaces

**Streams, everywhere:** `<name>_valid`, `<name>_ready`, `<name>_data`, `<name>_last`. Transfer
on `valid && ready`. Data holds once valid. A sender never waits for ready.

**Register map (frozen between Michael and Paul; do not change without both):**

| Offset | Name | Bits |
| --- | --- | --- |
| 0x00 | `CTRL` | 0 `start` (self-clearing), 1 `soft_reset`, 2 `irq_enable`, 3 `load_mode` |
| 0x04 | `STATUS` | 0 `idle`, 1 `busy`, 2 `done` (W1C), 3 `error`, 4 `weights_loaded` |
| 0x08 | `CONFIG` | [7:0] blocks to run, 0 = all |
| 0x0C / 0x10 / 0x14 | `EVAL_COUNT` / `BUSY_CYCLES` / `LAST_LATENCY` | Read-only counters |
| 0x18 / 0x1C | `VERSION` / `ERROR_CODE` | Git hash; 1 bad magic, 2 blob length, 3 input length |

`CONFIG[7:0]` now counts logical blocks (16 = the whole model). Same field, new meaning; agree
it with Paul before `regmap.py` documents it.

**Blob, 64-bit beats:** beat 0 magic `0x43484553`, format version, COLS; beat 1 weight-word and
param-word counts; beat 2 GAB-word count; then weights in the order `mme` reads them, params,
GAB words. Pending v2 (Michael and Paul): Matthew's packed binary is row-major, so the PS or
`export.py` must repack it: weights as COLS output rows interleaved per 64-bit word, pass-major,
rows padded to COLS (189,248 words); the basis as 4,096 lane words of 512 bits; plus 32-bit
requant words, the vector coefficient tables, norm gains (Q16), biases (Q12), Q30 multipliers.
Bump the format version.

**Per move:** the PS sends 352 INT16 feature words (feature-major, 16 DMA beats each), writes
`start`, waits for `done`, reads 64 base policy words (INT16), 4 promotion words (17-bit sums, so
not INT16 containers), 3 WDL codes and 1 ponder code, all raw. It applies the raw output scales,
assembles the 4,352 logits, masks illegal moves, and picks. A legal-only argmax can compare raw
policy codes directly.

## 8. Layout and commands

```
rtl/common  accel_pkg.sv, shared pieces     tb/           tb_<module>.sv, one per module
rtl/core    Michael                         sim/vectors/  generated, git-ignored
rtl/sfu     Hoang                           scripts/ref/  Python integer reference
rtl/io      Paul                            sw/           runtime, driver, baselines
bd/         block design as Tcl             docs/         numerics.md, bringup.md
```

- Simulate (Icarus Verilog 12 works for the plain testbenches):
  `iverilog -g2012 -o sim.vvp rtl/common/accel_pkg.sv rtl/core/pe.sv tb/tb_pe.sv && vvp sim.vvp`
- Icarus cannot compile `string` parameters, unpacked array literals or declarations placed
  after statements. Avoid those in testbenches, or use Verilator 5 with `--binary --timing`.
- Vivado (a person runs it): `source C:/chess/accelerator/scripts/create_project.tcl` in the Tcl
  Console. It globs `rtl/*/*.sv`, `rtl/*/*.v` and `tb/*.sv`. Keep it working.
- Anything that needs Vivado: write the Tcl, give the exact line to paste, and say what to paste
  back (utilization rows, WNS, any warning that mentions DSP, RAM, ROM or latch).

## 9. RTL and testbench rules

RTL:
- SystemVerilog that Vivado 2023.2 synthesizes. `always_ff`, `always_comb`, `logic`. No
  interfaces or classes in synthesizable code. The block-design top is a plain Verilog wrapper.
- Synchronous active-low reset `rst_n`, as in `pe.sv`. Reset control and valid bits only.
- Header on every file, as in `pe.sv`: name, purpose, owner, latency, the `numerics.md` rule it
  implements, and the primitive it should infer (DSP48E2, LUTRAM, RAMB36, URAM288).
- Plain-language comments on every block. Each owner must be able to explain every line.
- No magic numbers outside `accel_pkg` and module parameters.
- Clip or saturate in the address path of a ROM, not between the ROM and its output register.

Testbenches:
- Self-checking against vectors from the Python reference, never against the same file the
  design loads.
- One final line, from the counters: `PASS: N checks, 0 errors` or `FAIL: E errors in N checks`.
  No pass message is printed unconditionally.
- Compare an output on a later clock edge than the one that produces it. `tb_pe.sv` is the
  pattern.
- Never patch the design's memory from the testbench. If a ROM file fails to load, the test fails.
- Random stalls on every input `valid` and output `ready`; one reset in mid-operation.
- Required vectors: both saturation rails at each output width, rounding ties of both signs,
  largest-magnitude operands, zeros, row maximum at lane 0 and lane 63, tied maxima, an
  all-equal row, zero variance in the norm, and at least 10,000 random words per unit.
- Run input A, then B, then A again; both A results must match.

## 10. Workflow

- Everyone works on `main`. Folder ownership (section 1) is what keeps people apart: commit
  only files in your own folders. `git pull --rebase` before you start and before you push.
- A commit for a module contains the reference, the vector generator, the RTL, the testbench and
  the doc change together. The owner of the neighboring interface reviews it.
- Review checklist: reference present and integer-only; testbench passes with counts stated;
  required vectors present; small and alternate sizes pass; every convention cited from
  `numerics.md`; header and comments complete; intended primitive named; nothing in another
  owner's files.
- End each session with: what changed, test results with counts, what is blocked and on whom,
  what needs Vivado, next step. Nothing else.
- A question for a teammate is written as a ready-to-send message: one line of context, numbered
  questions, what each answer unblocks.

## 11. Stop and ask before

- Changing the register map, blob format, stream convention or another person's ports.
- Using a numerics convention that is not in `numerics.md`.
- Changing COLS, the bank structure, the engine modes or `pe`.
- Adding CI, hooks or new top-level folders.
- Anything that contradicts this file.

## 12. Where each person starts

**Hoang**
1. Review and sign `docs/numerics.md` v0 (drafted Dec 7 from Matthew's spec, N1 to N17), and
   review `scripts/ref/fixed.py` (drafted Dec 7: `rnd_up`, `round_divide`, `sat`, `usat`,
   `requant`, with `--test`). Every new integer op goes into `fixed.py`.
2. `exp_lut`: done (Dec 1). The 1,024-entry table equals N7's `floor(65535 * exp(-k/64) + 0.5)`
   at every entry (first zero at 755). Still to do: check it byte for byte against Matthew's
   exported table (N8); optionally the compact 755-entry ROM.
3. `requant`: done Dec 7 (Michael), `rtl/sfu/requant.sv` + `tb_requant` + `scripts/ref/requant.py`.
   Review it, since it is shared.
4. `softmax` to the new N7 (fused e.V, reciprocal with `shift = 20 + floor_log2(D)`; the N * R
   product is about 59 bits, more than one DSP48E2). Then, in January: add-norm to N12 and N13
   (exact per-element `round_divide` by `std`, and `isqrt`), `activation` (N9 compact GELU ROM,
   ReLU), `lane_reduce` (N14 pooling).
5. `export.py` and the integer reference for one whole block, checked against float.

**Paul**
1. `scripts/ref/regmap.py` as the single source for the register map, generating `regmap.svh`
   and the Python constants the runtime imports.
2. `axis_in_unpack` and `axis_out_pack` with a word-width parameter (a multiple of 64).
3. `weight_loader` and a synthetic blob from `export.py --synthetic`.
4. `sw/accel.py`: `Accel`, `load_weights`, `encode`, `infer`, `decode`, `run_golden`. `encode`
   must match Matthew's spec (section 4): canonicalize each frame with its own side to move;
   repeat the oldest frame for short history; board bits 0 or 32767; Elo clamped to [0, 5000],
   `round_divide(e * L + (5000 - e) * H, 5000)` with the exported endpoint codes (`L` = tensor
   `low`, times `e`); [96 board, 128 mover Elo, 128 opponent Elo] per square. Test it against
   Matthew's golden NPZ before any hardware exists.
   Model v2 changes for Paul (Dec 7): input words are 1,024 bits (16 beats); promotion outputs
   are 17-bit; add the ponder output; apply the raw output scales on the PS; map Black moves
   into and out of canonical coordinates; build the legal mask; handle terminal positions with
   chess rules; repack Matthew's packed binary into the blob (section 7); `CONFIG` counts logical
   blocks.
5. When the board arrives: run `sw/loopback` and record the result in `docs/bringup.md`.

**Michael**
1. `accel_pkg` v2 (done Dec 7, recurrent model), `pe`, `mac_array`, `mem_bank`, `weight_mem`,
   `mme` (AXW and QK done; AXA_AV fused and GAB_MIX next), basis memory, the 16-step
   controller, `csr_axil`. `docs/memory_map.md` v0.2 for the new sizes.
2. First synthesis measurement: `mac_array` at COLS 8 and 16, and with 8-bit and 16-bit lane
   operands.
3. CPU and DPU baselines.
