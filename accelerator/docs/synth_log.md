# Synthesis log

Out-of-context synthesis, Vivado 2023.2, `xck26-sfvc784-2LV-c`, 10 ns clock
(`create_clock -period 10` after `synth_design -mode out_of_context`).
WNS is the post-synthesis estimate with nothing placed. Re-check after place and route.

Commit column: the commit the RTL was taken from. `+attrs` means `pe.sv` also had the
uncommitted `use_dsp` / `keep` change that was committed right after.

| Date | Commit | Module | Parameters | LUT | LUTRAM | FF | DSP | BRAM | URAM | WNS (ns) | Notes |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 2026-11-18 | 8bfc0c7 | `pe` | A_W 17, W_W 16, ACC_W 40 (defaults) | 2 | 0 | 4 | 1 | 0 | 0 | not run | A/B, M, P registers packed into the DSP; no LUT multiplier |
| 2026-11-18 | 8bfc0c7 | `mac_array` | 64 x 8, 17/16/40 | 2 | 0 | 2,129 | 512 | 0 | 0 | +7.011 | Worst path: one merged `clear_2` driving 512 DSPs (fo=512) |
| 2026-11-18 | 8bfc0c7 | `mac_array` | 64 x 16, 17/16/40 | 2 | 0 | 3,062 | 1,024 | 0 | 0 | +6.438 | Same merged `clear_2`, fo=1,024. 82% of DSPs |
| 2026-11-18 | 8bfc0c7 | `mac_array` | 64 x 8, 8/8/32 | 48,129 | 0 | 26,174 | 0 | 0 | 0 | +7.894 | Vivado built the 8 x 8 MACs from LUTs and CARRY8 (6,144) |
| 2026-11-18 | 8bfc0c7+attrs | `mac_array` | 64 x 8, 8/8/32 | 513 | 0 | 4,352 | 512 | 0 | 0 | +8.482 | `use_dsp` puts 8-bit MACs in DSPs; `keep` gives each pe its own `clear_2` (fo=1) |
| 2026-11-18 | 8bfc0c7+attrs | `mac_array` | 64 x 8, 17/16/40 | 513 | 0 | 4,136 | 512 | 0 | 0 | +8.482 | Same as above at MAC widths |
| 2026-11-21 | d9ed9ff+mem_bank | `mem_bank` | 1024 b x 128, 2 rd, LUTRAM | 5,715 | 4,688 | 6,150 | 0 | 0 | 0 | +9.297 | RAM64M8 x 584 + RAM64M x 4; 2,048 LUT3 read mux |
| 2026-11-21 | d9ed9ff+mem_bank | `mem_bank` | 1024 b x 64, 1 rd, LUTRAM | 1,173 | 1,172 | 2,050 | 0 | 0 | 0 | +9.297 | RAM64M8 x 146 + RAM64M x 1 |
| 2026-11-21 | d9ed9ff+mem_bank | `mem_bank` | 1024 b x 128, 1 rd, BRAM | 1 | 0 | 2 | 0 | 14.5 | 0 | +9.711 | 14 RAMB36 + 1 RAMB18; write port READ_FIRST; read registers absorbed |
| 2026-11-21 | d9ed9ff+mem_bank | `mem_bank` | 1024 b x 512, 2 rd, BRAM | 1 | 0 | 4 | 0 | 29 | 0 | +9.711 | Replicated for the 2nd read port (28 RAMB36 + 2 RAMB18) |
| 2026-11-21 | d9ed9ff+mem_bank | `mem_bank` | 1024 b x 128, 1 rd, URAM | 1 | 0 | 2 | 0 | 0 | 15 | +9.711 | Synth 8-6057: no extra URAM pipeline registers (fine at 1 URAM deep) |
| 2026-11-21 | d9ed9ff+mem_bank | `mem_bank` | 1024 b x 4096, 1 rd, URAM | 1 | 0 | 2 | 0 | 0 | 15 | +9.711 | Same 15 URAM as 128 deep: width sets the cost |
| 2026-11-21 | d9ed9ff+weight_mem | `weight_mem` | 200K words x 64 b, RD_LAT 4, URAM | 360 | 40 | 115 | 0 | 0 | 49 | +4.846 | 49 URAM288 as 8x7 cascade matrix; FF absorbed 0 (read stages became SRL16) |
| 2026-11-21 | d9ed9ff+weight_mem | `weight_mem` | 200K words x 64 b, RD_LAT 6, URAM | 360 | 40 | 123 | 0 | 0 | 49 | +4.846 | Extra latency did not help: stages not absorbed into the cascade |
| 2026-11-21 | d9ed9ff+weight_mem | `weight_mem` | 4K words x 64 b, RD_LAT 4, URAM | 152 | 40 | 103 | 0 | 0 | 1 | +7.816 | Synth 8-7052: no output register merged into the URAM |
| 2026-11-21 | 7a99707+weight_mem | `weight_mem` | 200K words x 64 b, RD_LAT 4, URAM | 294 | 40 | 247 | 0 | 0 | 49 | +7.262 | After the mem_bank pipeline fix: 3 of 3 stages absorbed into the URAM cascade; Vivado recommends 7 (RD_LAT 8) |
| 2026-11-22 | 735d0a9+mme | `mme` | 64 x 8, 17/16/40, A_LAT 2, P_LAT 2 (defaults) | 15,002 | 0 | 9,107 | 512 | 0 | 0 | +6.805 | Memories are outside mme. Worst path is control (col0 -> last_pass -> d_last), not the drain datapath |
| 2026-12-07 | 42a51b7+v2 (uncommitted) | `weight_mem` | 189,248 words x 64 b (accel_pkg v2 default), RD_LAT 4, URAM | 292 | 44 | 181 | 0 | 0 | 47 | +7.215 | Recurrent model: 47 URAM as predicted. Synth 8-6013: 3 pipeline stages, 7 recommended |
| 2026-12-07 | 42a51b7+v2 (uncommitted) | `mme` | 64 x 8, 17/16/40, A_LAT 2, P_LAT 2, ADDR_W 18 (accel_pkg v2 defaults) | 14,998 | 0 | 9,115 | 512 | 0 | 0 | +6.805 | Same as Nov 22 (15,002 LUT, 9,107 FF): the 18-bit address costs nothing |
| 2026-12-07 | 42a51b7+v2 (uncommitted) | `weight_mem` | 189,248 words x 64 b, RD_LAT 8, URAM | 297 | 45 | 520 | 0 | 0 | 47 | +8.031 | No Synth 8-6013: the 7 recommended URAM pipeline stages are met. +339 FF, +0.8 ns vs RD_LAT 4. Run single-threaded (general.maxThreads 1) |
| 2026-12-07 | 281f12c+requant (uncommitted) | `requant` | 64 lanes, IN_W 40, OUT_W 32, first version | 21,323 | 14 | 4,979 | 192 | 0 | 0 | +6.769 | 3 DSPs per lane: module-level use_dsp put the 6-bit sh - 1 subtract and the rounding add in their own DSPs. Fixed: half decoded from sh, x * M + half in one DSP. xsim PASS 38,516 checks |
| 2026-12-07 | 281f12c+requant (uncommitted) | `requant` | 64 lanes, second version | 24,834 | 462 | 7,013 | 128 | 0 | 0 | +7.513 | 2 DSPs per lane: the 44-bit product register truncated the 45-bit product, so Vivado could not fuse the add. half pipelined 2 stages (+2K FF). xsim PASS 38,523 checks |
| 2026-12-07 | 281f12c+requant (uncommitted) | `requant` | 64 lanes, third version | 24,898 | 78 | 5,027 | 64 | 0 | 0 | +7.513 | 1 DSP per lane (x * M + half fused). LUTs: two barrel shifters, half decoder and the sh >= 44 output mux, ~390 per lane. xsim PASS 38,523 checks |
| 2026-12-07 | 281f12c+requant (uncommitted) | `requant` | 64 lanes, final (sh >= 44 by M = 0) | 22,587 | 14 | 4,981 | 64 | 0 | 0 | +7.197 | 1 DSP per lane, no output mux. ~350 LUT per lane, almost all the pre (40-bit) and sh (45-bit) barrel shifters. Needed a Vivado relaunch (startup file-read failure). xsim PASS 38,523 checks |

## Findings

- One DSP48E2 per `pe` at every width tested, once `use_dsp` is set.
- At 64 x 8, 8-bit and 16-bit operands cost the same in the array: 512 DSPs, 513 LUTs,
  about 4K FFs, same timing. The cost of 16-bit activations is memory width, not compute.
- COLS = 16 uses 82% of DSPs in the array alone, leaving 224 for `requant` and the
  special-function units. COLS stays at 8.
- mem_bank: a 1,024-bit bank costs 14.5 BRAM36 (any depth to 512) or 15 URAM (any depth to 4,096),
  and a second read port doubles it. LUTRAM scales with depth: ~1.2K LUTs at 64 deep, 1 read port.
- weight_mem: all ~1.6M INT8 weights (200K x 64-bit words) fit in 49 of 64 URAM (77%).
  Read stages first became SRL16s (WNS +4.8 ns). With each mem_bank stage enabled by its own valid,
  Vivado absorbs them into the URAM cascade: WNS +7.3 ns. RD_LAT 8 gives the 7 stages Vivado recommends.
- mme: about 14.5K LUTs and 5K FFs on top of the array (12.8% of LUTs in total). Most of it is the
  64 x 40-bit drain: 8:1 column mux, bias adder, row-max compare, d_data and row_max registers.
  Still one DSP per pe, and 6.8 ns of slack.
- requant (Dec 7): one DSP48E2 per lane only once the product register is the full 45-bit
  width (a 44-bit register blocks the multiply-add fusion) and nothing else is arithmetic
  under use_dsp (a 6-bit sh - 1 took a whole DSP). 22.6K LUTs (19% of the device) for 64 lanes,
  nearly all shifters: the lever is fewer lanes (4 cycles per drain beat) or narrower pre / sh
  ranges once Matthew's real requant words are known.
