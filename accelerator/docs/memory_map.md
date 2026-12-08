# Memory map

v0.2, 2026-12-07. Every memory in the accelerator and what it costs.
Unit costs are measured (synth_log.md, Nov 21). Bank sizes are for Matthew's recurrent model
(accel_pkg v2): d = 192, 4 heads of 48, MLP 384, 4 blocks x 4 passes, INT16 activations.
Bank costs are estimates scaled from the measured units until each bank is synthesized.
Each bank gets one line; replace "est" with a synthesis number as each bank is built.

## Measured unit costs (mem_bank, out of context, 100 MHz, all met timing)

| Word | Depth | Read ports | Style | Cost |
| --- | --- | --- | --- | --- |
| 1,024 b | 64 | 1 | LUTRAM | 1,172 LUTRAM + 2,050 FF |
| 1,024 b | 128 | 2 | LUTRAM | 4,688 LUTRAM + 1,027 LUT + 6,150 FF |
| 1,024 b | 128 | 1 | BRAM | 14.5 BRAM36 |
| 1,024 b | 512 | 2 | BRAM | 29 BRAM36 (copied for the 2nd read port) |
| 1,024 b | 128 | 1 | URAM | 15 URAM |
| 1,024 b | 4,096 | 1 | URAM | 15 URAM |

Rules that follow: BRAM and URAM cost is set by width (about 1 BRAM36 per 72 bits, 1 URAM per
72 bits) up to 512 / 4,096 deep; a 2nd read port doubles them. LUTRAM cost grows with depth.

## Banks (v0.2 plan)

Weights are shared by the 4 passes, so the weight store is the same size as a 4-block model.
Activation banks hold one logical block's working set; nothing is kept per pass.

| Bank | Holds | Lane | Word | Depth | Rd | Style | Cost | Source |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| in | 352 input features (INT16 now) | 16 | 1,024 | 352 | 1 | BRAM | ~14.5 BRAM36 | est |
| x | residual state | 16 | 1,024 | 192 | 2 | LUTRAM | ~7.0K LUTRAM | est (1.5 x measured 128-deep) |
| q | Q, all heads | 16 | 1,024 | 192 | 1 | LUTRAM | ~3.5K LUTRAM | est |
| k | K, all heads | 16 | 1,024 | 192 | 1 | LUTRAM | ~3.5K LUTRAM | est |
| v | V, split 8 ways for e.V | 16 | 1,024 | 8 x 24 | 1 each | LUTRAM | ~9.4K LUTRAM | est |
| s | aligned scores, one head | <= 40 | <= 2,560 | 64 | 1 | LUTRAM | ~2.9K LUTRAM | est, width open |
| e | EXP codes, one head (replaces the probability bank `a`) | 16 | 1,024 | 64 | 1 | LUTRAM | ~1.2K LUTRAM | est |
| g | GAB bias, one head | 16 | 1,024 | 64 | 1 | LUTRAM | ~1.2K LUTRAM | est |
| o | attention / branch output | 16 | 1,024 | 192 | 1 | LUTRAM | ~3.5K LUTRAM | est |
| h | MLP hidden | 16 | 1,024 | 384 | 1 | BRAM | 14.5 BRAM36 | measured config |
| weights | INT8 matrices except the basis, pass-major, 189,248 words | 8 | 64 | 189,248 | 1 | URAM | 47 URAM + 292 LUT | measured (weight_mem, Dec 7) |
| basis | GAB basis, 4,096 lane words (key, rank) | 8 | 512 | 4,096 | 1 | URAM | ~8 URAM | est |
| params | requant words, vector coefficient tables, norm gains / biases, Q30 multipliers, 16 logical sets | - | - | ~134 KB | 1 | BRAM | ~30-40 BRAM36 | est from the spec's 1,924,838 B static total |
| exp ROM | 1,024 (or compact 755) x UINT16 | 16 | 16 | 1,024 | 2 | BRAM | 0.5-1 BRAM36 | est |
| GELU ROM | 8,211 x INT16 | 16 | 16 | 8,211 | 1-2 | BRAM | ~4-8 BRAM36 | est |

## Totals (v0.2, mostly estimates)

| Resource | Used | Device | Share |
| --- | --- | --- | --- |
| LUTRAM | ~32K LUTs | 57,600 LUTs usable as memory | ~56% |
| BRAM36 | ~65-80 | 144 | ~45-55% |
| URAM | ~55 | 64 | ~86% |

Matthew's own estimate for his 8-query-row mapping is 64 URAM + 40 BRAM36 (39,008 B under a
2.3 MB budget). Ours differs because lanes are squares, so all 64 queries run at once.

## Open

- URAM is the tight one (~55 of 64). If it is over, move the basis (~8 URAM) to BRAM: 4,096 x
  512 b is about 58 BRAM36, which only fits if x, q, k and o stay in LUTRAM.
- LUTRAM at ~56%. Every bank grew from 128 to 192 deep. Moving x to BRAM (2 read ports) costs
  29 BRAM36 and frees ~7K LUTs; decide when mme and the SFUs have LUT numbers.
- The score bank width depends on the aligned-score width (Q6, from the width ledger).
- The softmax needs a denominator (22 bits) and a reciprocal (21 bits) per query: 64 registers,
  no bank.
- The 8-way V split for e.V is still the most expensive bank in LUTRAM and is not designed yet.
- BRAM read-during-write: synthesis picked READ_FIRST on the write port. Either confirm the old
  word with a post-synthesis simulation, or have mme never read an address in the cycle it is
  written.
