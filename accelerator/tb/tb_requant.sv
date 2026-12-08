// =============================================================================
// tb_requant.sv
// Self-checking testbench for requant. Simulation only: never synthesized.
// Owner: Hoang / Michael
//
// Expected values come from the Python reference (scripts/ref/fixed.py via
// scripts/ref/requant.py), never from the RTL. check.bat generates the vector file
// next to the simulation before it runs:
//   scripts\check.bat sim tb_requant
// By hand:  python scripts/ref/requant.py --vectors <run folder>
//
// rq_check feeds every vector beat in order (beat 0 again after beat 1, and once more
// at the very end: A, B, A), with random gaps on in_valid and random out_ready stalls,
// and one reset in the middle of the run. Every output beat is compared lane by lane,
// plus out_ovf, out_tag and out_last. Inputs change on the falling edge; outputs are
// checked on the rising edge after the one that made them.
//
// tb_requant runs rq_check at 64 lanes (the real size) and 4 lanes (small), then prints
// one line: PASS: N checks, 0 errors   or   FAIL: E errors in N checks
// =============================================================================
`timescale 1ns / 1ps

module rq_check #(
  parameter int LANES    = 64,
  parameter     VEC_FILE = "requant_vectors.mem",   // untyped so Icarus compiles it
  parameter int SEED     = 1
)(
  input  logic clk,
  output logic done,
  output int   checks,
  output int   errors
);
  import accel_pkg::*;

  localparam int IN_W  = MAC_ACC_W;
  localparam int OUT_W = 32;
  localparam int TAG_W = 12;
  localparam int N_MAX = 131072;                    // records the file may hold (synthetic + golden)
  localparam int Q     = 64;                        // expected-beat queue depth

  // ---- vectors ------------------------------------------------------------------
  logic [115:0] rec [N_MAX];
  int n_rec, n_beats;

  // ---- DUT ----------------------------------------------------------------------
  logic                            rst_n = 1'b0;
  logic                            in_valid = 1'b0, in_ready;
  logic [LANES-1:0][IN_W-1:0]      in_data = '0;
  logic [LANES-1:0][RQ_WORD_W-1:0] in_rq = '0;
  logic                            in_dest32 = 1'b0, in_last = 1'b0;
  logic [TAG_W-1:0]                in_tag = '0;
  logic                            out_valid, out_ready = 1'b0, out_last, out_ovf;
  logic [LANES-1:0][OUT_W-1:0]     out_data;
  logic [TAG_W-1:0]                out_tag;

  requant #(.LANES(LANES), .IN_W(IN_W), .OUT_W(OUT_W), .TAG_W(TAG_W)) dut (.*);

  // ---- feed order: 0, 1, 0, 2, 3, ..., n_beats-1, 0 ------------------------------
  int order [N_MAX];
  int n_order;

  // ---- expected queue: beat number of each accepted input --------------------------
  int qbeat [Q];
  int qhead, qtail, qcount;
  int fed, got, cyc, rst_at;
  bit in_reset, rst_done, finished;

  function automatic logic [115:0] r(int beat, int lane);
    return rec[beat * LANES + lane];
  endfunction

  // Load and count vectors. A missing file leaves every record X, so n_rec = 0: FAIL.
  initial begin
    n_rec = 0;
    $readmemh(VEC_FILE, rec);
    while (n_rec < N_MAX && ^rec[n_rec] !== 1'bx) n_rec++;
    n_beats = n_rec / LANES;
    n_order = 0;
    if (n_beats >= 2) begin
      order[n_order++] = 0; order[n_order++] = 1; order[n_order++] = 0;
      for (int b = 2; b < n_beats; b++) order[n_order++] = b;
      order[n_order++] = 0;
    end
    rst_at = 40 + n_order;                          // about half way, in cycles
  end

  initial begin
    done = 1'b0; checks = 0; errors = 0;
    qhead = 0; qtail = 0; qcount = 0; fed = 0; got = 0; cyc = 0;
    in_reset = 1'b1; rst_done = 1'b0; finished = 1'b0;
  end

  // ---- drive on the falling edge ---------------------------------------------------
  bit taken;                                        // set on the rising edge that accepted in_*
  always @(negedge clk) begin
    int b;
    logic [115:0] t;
    cyc++;
    // reset: 3 cycles at the start, then 3 cycles once, mid-run
    if (cyc == 4) begin rst_n <= 1'b1; in_reset = 1'b0; end
    if (!rst_done && cyc == rst_at) begin rst_n <= 1'b0; in_reset = 1'b1; end
    if (!rst_done && cyc == rst_at + 3) begin rst_n <= 1'b1; in_reset = 1'b0; rst_done = 1'b1; end

    out_ready <= ($urandom_range(0, 3) != 0);       // 25% stalls

    if (in_reset) begin
      in_valid <= 1'b0;
    end else if (!in_valid || taken) begin          // free to present something new
      if (fed < n_order && qcount < Q - 8 && $urandom_range(0, 4) != 0) begin
        b = order[fed];
        t = r(b, 0);
        in_valid  <= 1'b1;
        in_dest32 <= t[112];
        in_tag    <= TAG_W'(fed);
        in_last   <= (fed % 5 == 4);
        for (int s = 0; s < LANES; s++) begin
          t = r(b, s);
          in_data[s] <= t[64 +: IN_W];
          in_rq[s]   <= t[32 +: 32];
        end
      end else begin
        in_valid <= 1'b0;
      end
    end                                             // else: hold the beat until taken
    taken = 1'b0;
  end

  // ---- check on the rising edge ----------------------------------------------------
  always @(posedge clk) begin
    int b, idx;
    logic [31:0]  want;
    logic         want_ovf;
    logic [115:0] t;
    if (!rst_n) begin
      // beats in flight are dropped by the reset: forget them
      qhead = 0; qtail = 0; qcount = 0;
    end else begin
      // an output beat transferred
      if (out_valid && out_ready) begin
        if (qcount == 0) begin
          errors++;
          $display("ERROR requant L%0d at %0t: output beat with none expected", LANES, $time);
        end else begin
          idx = qbeat[qhead];
          b = order[idx];
          qhead = (qhead + 1) % Q; qcount--;
          want_ovf = 1'b0;
          for (int s = 0; s < LANES; s++) begin
            t = r(b, s);
            want = t[31:0];
            want_ovf |= t[113];
            checks++;
            if (out_data[s] !== want) begin
              errors++;
              if (errors <= 20)
                $display("ERROR requant L%0d beat %0d lane %0d: got %h, want %h (acc %h, word %h, dest32 %b)",
                         LANES, b, s, out_data[s], want, t[64 +: IN_W], t[63:32], t[112]);
            end
          end
          checks += 3;
          if (out_ovf !== want_ovf || out_tag !== TAG_W'(idx) || out_last !== (idx % 5 == 4)) begin
            errors++;
            if (errors <= 20)
              $display("ERROR requant L%0d beat %0d: ovf %b/%b tag %0d/%0d last %b/%b (got/want)",
                       LANES, b, out_ovf, want_ovf, out_tag, TAG_W'(idx), out_last, (idx % 5 == 4));
          end
          got++;
        end
      end
      // an input beat was accepted
      if (in_valid && in_ready) begin
        taken = 1'b1;
        qbeat[qtail] = fed;
        qtail = (qtail + 1) % Q; qcount++;
        fed++;
      end
    end
    // finished: everything fed and nothing left in flight
    if (!finished && fed == n_order && qcount == 0 && rst_done && cyc > 10) begin
      finished = 1'b1;
      if (n_rec == 0) begin
        errors++;
        $display("ERROR requant L%0d: no vectors loaded from %s (run scripts/ref/requant.py --vectors <run folder>)", LANES, VEC_FILE);
      end
      $display("requant L%0d: %0d checks, %0d errors (%0d beats fed, %0d checked, %0d records)",
               LANES, checks, errors, fed, got, n_rec);
      done = 1'b1;
    end
    if (cyc > 200000 && !finished) begin
      finished = 1'b1; errors++;
      $display("ERROR requant L%0d: timeout (fed %0d of %0d, %0d in flight)", LANES, fed, n_order, qcount);
      done = 1'b1;
    end
  end
endmodule


module tb_requant;
  logic clk = 1'b0;
  always #5 clk = ~clk;

  localparam int N = 2;
  logic done [N];
  int   checks [N], errors [N];

  // real size
  rq_check #(.LANES(64), .SEED(1)) c0 (.clk, .done(done[0]), .checks(checks[0]), .errors(errors[0]));
  // small size (rule 6)
  rq_check #(.LANES(4),  .SEED(2)) c1 (.clk, .done(done[1]), .checks(checks[1]), .errors(errors[1]));

  initial begin
    int n, e;
    bit all_ran;
    wait (done[0] && done[1]);
    n = 0; e = 0; all_ran = 1;
    for (int i = 0; i < N; i++) begin
      n += checks[i];
      e += errors[i];
      if (checks[i] == 0) all_ran = 0;
    end
    if (e == 0 && all_ran)
      $display("PASS: %0d checks, 0 errors", n);
    else
      $display("FAIL: %0d errors in %0d checks", e, n);
    $finish;
  end
endmodule
