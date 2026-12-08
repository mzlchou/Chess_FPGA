// =============================================================================
// requant.sv
// Requantize: turn wide accumulators back into INT16 (or INT32) activation codes,
// 64 lanes at once.  y = sat_dest(((acc >>> pre) * M + half) >>> sh)
// Owner:     big MC
// Latency:   4 clock cycles from an accepted input beat to its output beat
// Numerics:  N4 (requant), N2 (ties toward +infinity), N3 (saturation)
// Primitive: one DSP48E2 per lane: s = x * M + half (x_1/m_1 -> A/B regs, half_2 -> C reg,
//            m_2 -> M reg, s_3 -> P reg). The two shifters and the half decoder are fabric.
//            (Dec 7 first synthesis: 3 DSPs per lane, because the sh - 1 subtract and the
//            rounding add each took their own DSP. Second: 2 per lane, because a 44-bit product
//            register truncated the 45-bit product. Fixed: half decoded from sh, full-width m_2.
//            Third: 1 DSP per lane, 24.9K LUT; the sh >= 44 output mux replaced by M = 0.)
// Part of:   after the mme drain; also used for residual alignment (dest 32)
// Reference: scripts/ref/fixed.py requant(); vectors: scripts/ref/requant.py
//
// What it does, per lane s, per beat:
//   1. x = acc >>> pre           arithmetic shift (rounds toward -infinity). If x does not
//                                fit 27 signed bits the exporter broke its promise: x is
//                                saturated to 27 bits and out_ovf is raised for the beat.
//   2. p = x * M                 M is 17-bit unsigned. p fits 44 signed bits.
//   3. y = (p + 2^(sh-1)) >>> sh rounding half up: ties go toward +infinity (N2).
//                                For sh >= 44 the result is always 0 (|p| < 2^43), so the
//                                rounding sum only needs 45 bits, not 64.
//                                (fixed.py --test proves this equals the 64-bit rule.)
//   4. saturate y to 16 bits (in_dest32 = 0) or 32 bits (in_dest32 = 1),
//      sign-extended to OUT_W.
//
// Coefficients come as one 32-bit requant word per lane: pre [5:0], M [22:6],
// sh [28:23] (N4). For an ordinary layer (one coefficient per output column, which is
// one mme drain beat) the caller puts the same word on every lane. Per-lane words
// cover vector coefficient tables such as the GAB alignment (N16).
//
// Stream: in_* is accepted on in_valid && in_ready; out_* holds while out_valid and
// !out_ready. The whole pipeline moves together: in_ready = !out_valid || out_ready.
// in_tag and in_last ride along unchanged (e.g. the mme column index and d_last).
// =============================================================================
`timescale 1ns / 1ps

(* use_dsp = "yes" *)
module requant
  import accel_pkg::*;
#(
  parameter int LANES = accel_pkg::LANES,
  parameter int IN_W  = accel_pkg::MAC_ACC_W,   // accumulator width in (40)
  parameter int OUT_W = 32,                     // output container; must be >= 32 for dest32
  parameter int TAG_W = 12                      // sideband carried with each beat
)(
  input  logic clk,
  input  logic rst_n,

  input  logic                             in_valid,
  output logic                             in_ready,
  input  logic [LANES-1:0][IN_W-1:0]       in_data,    // lane s = square s
  input  logic [LANES-1:0][RQ_WORD_W-1:0]  in_rq,      // requant word per lane
  input  logic                             in_dest32,  // 1: saturate to 32 bits, 0: to 16 bits
  input  logic [TAG_W-1:0]                 in_tag,
  input  logic                             in_last,

  output logic                             out_valid,
  input  logic                             out_ready,
  output logic [LANES-1:0][OUT_W-1:0]      out_data,
  output logic [TAG_W-1:0]                 out_tag,
  output logic                             out_last,
  output logic                             out_ovf     // some lane's acc >>> pre did not fit 27 bits
);

  localparam int XW = RQ_IN_W;        // 27: pre-shifted operand
  localparam int MW = RQ_M_W;         // 17: unsigned multiplier
  localparam int PW = RQ_PROD_W;      // 44: product
  localparam int SW = RQ_PROD_W + 1;  // 45: product + rounding half

  // synthesis translate_off
  initial begin
    if (OUT_W < 32) $error("requant: OUT_W = %0d, must be >= 32", OUT_W);
    if (IN_W < XW)  $error("requant: IN_W = %0d, must be >= %0d", IN_W, XW);
  end
  // synthesis translate_on

  // ---- pipeline control: every stage moves when the output can move ---------------
  logic adv;                         // 1 = all stages advance this cycle
  logic v1, v2, v3;                  // valid bits of stages 1..3 (stage 4 is out_valid)
  assign adv      = !out_valid || out_ready;
  assign in_ready = adv;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      v1 <= 1'b0; v2 <= 1'b0; v3 <= 1'b0; out_valid <= 1'b0;
    end else if (adv) begin
      v1 <= in_valid; v2 <= v1; v3 <= v2; out_valid <= v3;
    end
  end

  // ---- sideband: dest32, tag, last, ovf travel with the beat -----------------------------
  logic             d1, d2, d3;
  logic [TAG_W-1:0] t1, t2, t3;
  logic             l1, l2, l3;
  logic             o1, o2, o3;
  wire  [LANES-1:0] ovf_lane;        // stage 1 result, per lane (one bit driven per lane)

  always_ff @(posedge clk) begin
    if (adv) begin
      d1 <= in_dest32; t1 <= in_tag; l1 <= in_last; o1 <= |ovf_lane;
      d2 <= d1;        t2 <= t1;     l2 <= l1;      o2 <= o1;
      d3 <= d2;        t3 <= t2;     l3 <= l2;      o3 <= o2;
      out_tag <= t3;   out_last <= l3; out_ovf <= o3;
    end
  end

  // ---- the 64 lanes ------------------------------------------------------------------
  for (genvar s = 0; s < LANES; s++) begin : g_lane
    // requant word fields for this lane
    logic [RQ_PRE_W-1:0] pre_in;
    logic [MW-1:0]       m_in;
    logic [RQ_SH_W-1:0]  sh_in;
    assign pre_in = in_rq[s][RQ_PRE_LSB +: RQ_PRE_W];
    assign m_in   = in_rq[s][RQ_M_LSB   +: MW];
    assign sh_in  = in_rq[s][RQ_SH_LSB  +: RQ_SH_W];

    // Stage 1 (comb): x = acc >>> pre, then saturate to 27 bits.
    // A shift by pre >= IN_W leaves only sign bits (0 or -1), as N4 requires.
    logic signed [IN_W-1:0] xs;
    logic                   x_fits;
    logic signed [XW-1:0]   x_sat;
    assign xs     = $signed(in_data[s]) >>> pre_in;
    // fits 27 bits <=> bits [IN_W-1 : 26] are all copies of the sign
    assign x_fits = (xs[IN_W-1:XW-1] == {(IN_W-XW+1){1'b0}}) ||
                    (xs[IN_W-1:XW-1] == {(IN_W-XW+1){1'b1}});
    assign x_sat  = x_fits     ? xs[XW-1:0] :
                    xs[IN_W-1] ? {1'b1, {(XW-1){1'b0}}}      // -2^26
                               : {1'b0, {(XW-1){1'b1}}};     //  2^26 - 1
    assign ovf_lane[s] = !x_fits;

    // big = 1 when sh >= 44: the answer is always 0 there. Loading M = 0 makes the product
    // 0, and half is 0 for those sh, so the result is 0 with no mux at the output
    // (a 45-bit output mux cost about 2.9K LUTs over 64 lanes).
    logic big_in;
    assign big_in = (sh_in >= RQ_SH_W'(PW));

    // One DSP48E2 per lane does s = x * M + half:
    //   stage 1: x_1 -> A reg, m_1 -> B reg
    //   stage 2: m_2 = x_1 * m_1 -> M reg (full 45-bit product: truncating it here would
    //            stop Vivado fusing the add into the same DSP); half_2 -> C reg
    //   stage 3: s_3 = m_2 + half_2 -> P reg
    logic signed [XW-1:0] x_1;
    logic        [MW-1:0] m_1;
    logic [RQ_SH_W-1:0]   sh_1, sh_2, sh_3;
    logic signed [SW-1:0] m_2;
    logic        [SW-1:0] half_2;
    logic signed [SW-1:0] s_3;

    // Rounding half 2^(sh-1) for 1 <= sh <= 43, else 0: a decoder straight from sh
    // (no subtract), feeding the DSP's C register directly.
    logic [SW-1:0] half_d;
    always_comb begin
      for (int i = 0; i < SW; i++) half_d[i] = (sh_1 == RQ_SH_W'(i + 1)) && (i + 1 < PW);
    end

    // Stage 4 (comb): shift, then saturate to the destination
    logic signed [SW-1:0] y;
    logic                 fit16, fit32;
    logic signed [31:0]   y_sat;
    // Keep this shift as its own signed assignment. Inside a ?: next to an unsigned '0,
    // SystemVerilog would make s_3 unsigned and >>> would quietly become a logical shift.
    assign y     = s_3 >>> sh_3;
    assign fit16 = (y[SW-1:15] == {(SW-15){1'b0}}) || (y[SW-1:15] == {(SW-15){1'b1}});
    assign fit32 = (y[SW-1:31] == {(SW-31){1'b0}}) || (y[SW-1:31] == {(SW-31){1'b1}});
    always_comb begin
      if (d3) begin
        y_sat = fit32 ? y[31:0] : (y[SW-1] ? 32'sh8000_0000 : 32'sh7FFF_FFFF);
      end else begin
        y_sat = fit16 ? {{16{y[15]}}, y[15:0]} : (y[SW-1] ? -32'sd32768 : 32'sd32767);
      end
    end

    always_ff @(posedge clk) begin
      if (adv) begin
        x_1    <= x_sat;
        m_1    <= big_in ? '0 : m_in;              // sh >= 44: M = 0 (DSP B-register reset)
        sh_1   <= sh_in;

        m_2    <= x_1 * $signed({1'b0, m_1});       // 27 x 18 signed, M zero-extended, 45 bits
        half_2 <= half_d;
        sh_2   <= sh_1;

        s_3    <= m_2 + $signed(half_2);            // rounding half added in the same DSP
        sh_3   <= sh_2;

        out_data[s] <= OUT_W'(y_sat);               // sign-extend to the container
      end
    end
  end

endmodule
