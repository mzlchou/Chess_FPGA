// =============================================================================
// accel_pkg.sv  (v2, 2026-12-07)
// Shared parameters and types for the chess accelerator.
// Owner:  Michael
// Use:    every module adds `import accel_pkg::*;`
//
// Source: Matthew, "Maia-3 Integer FPGA Model Specifications", section 2:
//         recurrent plain20-s17 W8A16 student, 1,782,340 parameters
//         (4 distinct blocks x 4 passes, fused normalized-reciprocal attention).
//         Every number below is from that document unless marked UNCONFIRMED.
//         UNCONFIRMED values must be checked against the handoff bundle's width
//         ledger / packed manifest before anything depends on them.
//
// v1 -> v2: d 128 -> 192, MLP 256 -> 384, heads 4x32 -> 4x48, 4 blocks run
//           4 times (16 logical blocks), F_IN 112 -> 352, activations INT16,
//           width ledger, requant word layout, EXP / GELU / norm constants,
//           output layout, weight-store sizing. DW removed (use WT_W / ACT_W);
//           ACT_WORD_W is now 1,024 bits.
//
// Alternate kept buildable as parameters (rule 6), not used by default:
//   3M all-int audit model (section 1): D_MODEL 192, 6 heads x 32, 8 blocks x
//   1 pass, GAB generator 192 -> 64 -> 384. Its INT8 matrices alone are
//   ~3.13 MB, more than all 64 URAM hold, so it is reference-only.
// =============================================================================
`timescale 1ns / 1ps

package accel_pkg;

  // ---------------------------------------------------------------------------
  // Model dimensions
  // ---------------------------------------------------------------------------
  localparam int N_TOK     = 64;                  // tokens: one per square, a1..h8, index 8*rank + file
  localparam int D_MODEL   = 192;                 // features per token (the residual state is 64 x 192)
  localparam int N_HEADS   = 4;                   // attention heads
  localparam int D_HEAD    = D_MODEL / N_HEADS;   // 48 channels per head, channel = 48*head + lane
  localparam int D_QKV     = 3 * D_MODEL;         // 576: fused QKV projection outputs, split Q, K, V in that order
  localparam int D_FF      = 384;                 // MLP hidden width (192 -> 384 -> 192, GELU)

  // Recurrence: 4 distinct weight banks, executed 4 times = 16 logical blocks.
  // Weights are addressed by logical_block % N_BLOCKS (bank order 0,1,2,3 x 4).
  // Requant / norm coefficients are NOT shared: they are picked per logical
  // block from the operator map, because the same weights see different grids.
  localparam int N_BLOCKS  = 4;                   // distinct blocks (weight banks)
  localparam int N_PASSES  = 4;                   // passes over the block stack
  localparam int N_LOGICAL = N_BLOCKS * N_PASSES; // 16 block executions per position
  localparam int BLK_W     = $clog2(N_BLOCKS);    // 2: weight bank select = low bits of the logical index
  localparam int LOGICAL_W = $clog2(N_LOGICAL);   // 4: logical block index

  // ---------------------------------------------------------------------------
  // Input (built by the PS, sent as F_IN feature words)
  // ---------------------------------------------------------------------------
  localparam int N_FRAMES  = 8;                   // board history, oldest to newest, current board included
  localparam int N_PLANES  = 12;                  // piece planes per frame: P N B R Q K p n b r q k
  localparam int F_BOARD   = N_FRAMES * N_PLANES; // 96 board features per square
  localparam int F_ELO     = 128;                 // one Elo embedding (mover, then opponent)
  localparam int F_IN      = F_BOARD + 2 * F_ELO; // 352: input projection is biased [192, 352]
  // Host contract, for reference (the PS implements these, the fabric does not):
  localparam int BOARD_ONE = 32767;               // a set board bit is sent as this INT16 code, a clear bit as 0
  localparam int ELO_MAX   = 5000;                // ratings are clamped to [0, ELO_MAX] before interpolation

  // ---------------------------------------------------------------------------
  // Geometry-aware attention bias (GAB), pooled form
  // ---------------------------------------------------------------------------
  localparam int GAB_RANK    = 64;                    // generator hidden width and basis rank
  localparam int GAB_GEN_OUT = N_HEADS * GAB_RANK;    // 256: generator 192 -> 64 -> 256, reshaped [4, 64]
  localparam int GAB_PAIRS   = N_TOK * N_TOK;         // 4096 basis rows, row = 64*query + key
  // One [4096, 64] INT8 basis shared by every head and every block.
  // GAB is recomputed at every logical block from the current state.

  // ---------------------------------------------------------------------------
  // Output heads
  // ---------------------------------------------------------------------------
  localparam int D_HEAD_HID    = 192;                     // value and ponder hidden width ([192,192] -> ReLU)
  localparam int N_PROMO_PC    = 4;                       // promotion pieces, order q r b n
  localparam int N_POLICY_BASE = N_TOK * N_TOK;           // 4096: index 64*from + to
  localparam int N_PROMO       = 8 * 8 * N_PROMO_PC;      // 256: index 4096 + 4*(8*from_file + to_file) + piece
  localparam int N_POLICY      = N_POLICY_BASE + N_PROMO; // 4352 policy logits
  localparam int N_WDL         = 3;                       // loss, draw, win from the side to move
  localparam int N_PONDER      = 1;                       // ponder scalar
  localparam int POLICY_W      = 16;                      // base policy code, signed
  localparam int PROMO_W       = 17;                      // promotion sum = base + bonus, signed, never clipped
  localparam int WDL_W         = 16;                      // signed
  localparam int PONDER_W      = 16;                      // signed

  // ---------------------------------------------------------------------------
  // Hardware shape
  // ---------------------------------------------------------------------------
  localparam int LANES  = N_TOK;  // one MAC lane per square
  localparam int COLS   = 8;      // output columns per pass. D_MODEL, D_HEAD, D_QKV, D_FF, GAB widths all divide by 8
  localparam int WT_W   = 8;      // weight: symmetric INT8 codes in [-127, 127], one scale per output row
  localparam int ACT_W  = 16;     // activation: INT16 container, saturate to [-32768, 32767] (N11)
  localparam int RD_LAT = 2;      // activation / param bank read latency, cycles
  localparam int AXIS_W = 64;     // DMA stream width, bits

  // MAC array operands. One DSP48E2 per MAC (27 x 18 multiply, 48-bit sum).
  //   lane operand:   INT16 activation, or a UINT16 EXP code zero-extended (fused A.V)
  //   column operand: INT8 weight sign-extended, or an INT16 K / V / to-square word
  localparam int MAC_A_W   = 17;
  localparam int MAC_W_W   = 16;
  localparam int MAC_ACC_W = 40;  // the spec's "checked MAC" width; covers every row of the ledger below

  // Width ledger (spec, "Release numerics"). Bits needed, signed unless noted.
  localparam int W_DENSE   = 32;  // W8 x A16 dot, up to 384 terms, before bias
  localparam int W_QK      = 37;  // Q.K, 48 terms of full-range INT16 x INT16
  localparam int W_POLICY  = 39;  // from.to policy dot, 192 terms
  localparam int W_VNUM    = 38;  // fused numerator sum(e * V), 64 terms
  localparam int W_DEN     = 22;  // softmax denominator sum(e), unsigned, range [65535, 4194240]
  localparam int W_RECIP   = 21;  // softmax reciprocal R, unsigned
  localparam int ACCW      = W_DENSE;  // v1 name kept: INT32 accumulator for INT8-weight layers
  localparam int BIAS_W    = 32;  // UNCONFIRMED: bias code in accumulator units; not in the width ledger
  localparam int SCRATCH_W = 64;  // wide scratch: rounding adds, N*R product, norm sums

  // ---------------------------------------------------------------------------
  // Requantization (N4): y = sat((((acc >>> pre) * M) + r) >>> sh), r = sh ? 1 << (sh-1) : 0
  // Ties go toward +infinity (arithmetic shift after adding half), NOT away from zero.
  // ---------------------------------------------------------------------------
  localparam int RQ_IN_W    = 27;  // acc >>> pre must fit this, signed
  localparam int RQ_PROD_W  = 44;  // (acc >>> pre) * M, signed
  localparam int RQ_PRE_W   = 6;
  localparam int RQ_M_W     = 17;  // unsigned multiplier
  localparam int RQ_SH_W    = 6;
  // Packed requant word (little-endian 32-bit in the image), upper bits zero
  localparam int RQ_WORD_W  = 32;
  localparam int RQ_PRE_LSB = 0;   // pre = word[5:0]
  localparam int RQ_M_LSB   = 6;   // M   = word[22:6]
  localparam int RQ_SH_LSB  = 23;  // sh  = word[28:23]

  // ---------------------------------------------------------------------------
  // Attention scores and softmax (fused normalized reciprocal, no probability tensor)
  //   score = QK aligned to Q6 + GAB aligned to Q6 (aligned separately, then added)
  //   delta = clamp(row_max - score, 0, 1023);  e = EXP_ROM[delta], 0 for delta >= 755
  //   D = sum(e), N[c] = sum(e * V[c]) over 64 keys
  //   shift = 20 + floor_log2(D);  R = ((1 << shift) + D/2) / D
  //   out[c] = (N[c] * R + (1 << (shift-1))) >>> shift   (one R per row, shared by all 48 channels)
  // ---------------------------------------------------------------------------
  localparam int SCORE_FRAC       = 6;     // score grid: 1/64 nat per code
  localparam int EXP_IDX_W        = 10;    // delta, unsigned
  localparam int EXP_IDX_MAX      = 1023;  // delta clamp
  localparam int EXP_ROM_DEPTH    = 755;   // compact ROM: codes 0..754 stored; 755..1023 return 0
  localparam int EXP_W            = 16;    // UINT16, EXP_ROM[0] = 65535
  localparam int RECIP_SHIFT_BASE = 20;    // shift = 20 + floor_log2(D), so shift is 35..41

  // ---------------------------------------------------------------------------
  // RMSNorm / LayerNorm and GELU
  //   z = round_divide(q * Q30mult, 2^20)   -> Q10   (Q30mult = round(scale * 2^30), offline)
  //   LayerNorm subtracts round_divide(sum z, n); RMSNorm does not
  //   var = (sum z^2 + n/2) / n + eps_Q20;  std = max(1, isqrt(var))
  //   y = round_divide(z * 4096, std) -> Q12; * gain(Q16), round_divide by 65536; + bias(Q12); requant to A16
  // Norm widths n: block RMSNorm 192; GAB LayerNorms 64 and 256; final and pooled LayerNorms 192
  // ---------------------------------------------------------------------------
  localparam int NORM_Z_FRAC    = 10;   // Q10 norm / GELU input
  localparam int NORM_Y_FRAC    = 12;   // Q12 normalized output, Q12 bias
  localparam int NORM_GAIN_FRAC = 16;   // Q16 gain
  localparam int NORM_MULT_FRAC = 30;   // Q30 input-scale multiplier
  localparam int NORM_CONV_SH   = 20;   // z = round_divide(q * mult, 1 << 20)
  localparam int GELU_ROM_DEPTH = 8211; // compact ROM: INT16 entries for Q10 inputs -4105..4105
  localparam int GELU_ROM_W     = 16;   // Q12 output, signed
  localparam int GELU_IN_MIN    = -4105;// below: 0
  localparam int GELU_IN_MAX    = 4105; // above: 4 * z (Q10 -> Q12), kept wide until requant
  localparam int GELU_TAIL_MUL  = 4;

  // ---------------------------------------------------------------------------
  // mme operand modes (command field)
  // ---------------------------------------------------------------------------
  localparam logic [1:0] MODE_AXW     = 2'd0;  // activation x weight: projections, MLP, GAB generator, heads
  localparam logic [1:0] MODE_AXA_QK  = 2'd1;  // activation x activation: Q.K^T (48 steps) and policy from.to (192 steps)
  localparam logic [1:0] MODE_AXA_AV  = 2'd2;  // fused e.V: lane word = EXP codes of key k (UINT16), column j = V[k][c]. Not built yet
  localparam logic [1:0] MODE_GAB_MIX = 2'd3;  // basis word (key k, rank r) x coefficient of head h. Not built yet

  // ---------------------------------------------------------------------------
  // Memory sizing
  // ---------------------------------------------------------------------------
  // Weight stream (weight_mem): one word = COLS INT8 weights, pass-major.
  // A matrix [rows, cols] takes ceil(rows / COLS) * cols words; rows that are not
  // a multiple of COLS (promotion 4, WDL 3, ponder 1) are zero-padded.
  // The GAB basis is not in the stream: it is read as 64-lane words (GAB_MIX).
  localparam int WT_WORD_W      = COLS * WT_W;     // 64 bits
  localparam int WT_WORDS_INPUT = ((D_MODEL + COLS - 1) / COLS) * F_IN;           // [192, 352]
  localparam int WT_WORDS_BLOCK = ((D_QKV       + COLS - 1) / COLS) * D_MODEL     // QKV [576, 192]
                                + ((D_MODEL     + COLS - 1) / COLS) * D_MODEL     // attn out [192, 192]
                                + ((D_FF        + COLS - 1) / COLS) * D_MODEL     // MLP up [384, 192]
                                + ((D_MODEL     + COLS - 1) / COLS) * D_FF        // MLP down [192, 384]
                                + ((GAB_RANK    + COLS - 1) / COLS) * D_MODEL     // GAB gen 1 [64, 192]
                                + ((GAB_GEN_OUT + COLS - 1) / COLS) * GAB_RANK;   // GAB gen 2 [256, 64]
  localparam int WT_WORDS_HEADS = 2 * ((D_MODEL + COLS - 1) / COLS) * D_MODEL     // policy from, to [192, 192]
                                + ((N_PROMO_PC + COLS - 1) / COLS) * D_MODEL      // promotion [4, 192]
                                + ((D_HEAD_HID + COLS - 1) / COLS) * D_MODEL      // value 1 [192, 192]
                                + ((N_WDL      + COLS - 1) / COLS) * D_HEAD_HID   // value 2 [3, 192]
                                + ((D_HEAD_HID + COLS - 1) / COLS) * D_MODEL      // ponder 1 [192, 192]
                                + ((N_PONDER   + COLS - 1) / COLS) * D_HEAD_HID;  // ponder 2 [1, 192]
  localparam int WT_WORDS       = WT_WORDS_INPUT + N_BLOCKS * WT_WORDS_BLOCK + WT_WORDS_HEADS;  // 189,248 (~47 URAM)
  localparam int WT_AW          = $clog2(WT_WORDS);   // 18

  // GAB basis: 4096 lane words (key k, rank r), lane q = basis[64*q + k][r], INT8
  localparam int BASIS_WORD_W   = LANES * WT_W;       // 512 bits
  localparam int BASIS_WORDS    = GAB_PAIRS * GAB_RANK / LANES;  // 4096 (~8 URAM at 512 wide)
  localparam int BASIS_AW       = $clog2(BASIS_WORDS);           // 12

  // Cross-check against the spec: all INT8 matrices = 1,773,056 B
  // (stream words without padding x 8 B, plus the 262,144 B basis).
  localparam int WT_BYTES_SPEC  = 1773056;

  // Activation banks: one word = one feature for all 64 squares (feature-major)
  localparam int ACT_WORD_W     = LANES * ACT_W;      // 1024 bits
  localparam int BEATS_PER_WORD = ACT_WORD_W / AXIS_W;// 16 DMA beats per activation word
  localparam int MAX_FEAT       = D_QKV;              // deepest bank: QKV output 576 (> D_FF 384 > F_IN 352)
  localparam int FEAT_AW        = $clog2(MAX_FEAT);   // 10: address bits to pick a feature word in any bank

  // ---------------------------------------------------------------------------
  // Types
  // ---------------------------------------------------------------------------
  typedef logic signed [ACT_W-1:0]     act_t;       // one INT16 activation
  typedef logic signed [WT_W-1:0]      wgt_t;       // one INT8 weight
  typedef logic signed [MAC_ACC_W-1:0] acc_t;       // one MAC accumulator
  typedef logic        [RQ_WORD_W-1:0] rq_word_t;   // one packed requant word
  typedef act_t [LANES-1:0]            act_word_t;  // one feature for all 64 squares
  typedef wgt_t [COLS-1:0]             wgt_word_t;  // one weight_mem word

endpackage
