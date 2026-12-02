// =============================================================================
// tb_exp_lut.sv
// Self-checking testbench for exp_lut (Softmax exponential lookup table).
// Simulation only: never synthesized.
//
// Verification Coverage:
// 1. Reset behavior (valid_out cleared), at start and once mid-run
// 2. Full sweep of all 1,024 entries [0, 1023]
// 3. Edge/rail cases: INT32_MIN, negative diffs (clamp to 0xFFFF), 0, and
//    underflow clipping for input_difference >= 1024 up to INT32_MAX (0x0000)
// 4. Input A -> B -> A repeatability check
// 5. valid_in deassertion (bubble cycles) and 10,000 random cycles
//
// Owner: Hoang
// =============================================================================
`timescale 1ns / 1ps

module tb_exp_lut #(
  parameter INIT_FILE = "exp_lut.mem"
);

  localparam int  DEPTH   = 1024;
  localparam int  IN_W    = 32;
  localparam int  DATA_W  = 16;
  localparam int  LAT     = 1;                  // exp_lut latency, input_difference to data_out
  localparam real SCALE   = 1.0 / 64.0;         // must match gen_exp_lut.py SCALE (N7)

  localparam int  N_EDGE  = 12;                 // corner/rail cases
  localparam int  N_ABA   = 3;                  // A -> B -> A sequence
  localparam int  N_RAND  = 10000;              // random cycles

  localparam int  P_SWEEP = 0;                  // [0, DEPTH): every table entry
  localparam int  P_EDGE  = DEPTH;              // corner/rail & underflow cases
  localparam int  P_ABA   = P_EDGE + N_EDGE;    // A -> B -> A check
  localparam int  P_GATE  = P_ABA + N_ABA;      // 1 lookup, then 3 cycles with valid_in = 0
  localparam int  P_RAND  = P_GATE + 4;         // random stream
  localparam int  P_END   = P_RAND + N_RAND;    // stop feeding
  localparam int  RST_AT  = P_RAND + N_RAND/2;  // mid-run reset

  // ---- Signals matching DUT ports -------------------------------------------
  logic                     clk              = 0;
  logic                     rst_n            = 0;
  logic                     valid_in         = 0;
  logic signed [IN_W-1:0]   input_difference = '0;
  logic                     valid_out;
  logic [DATA_W-1:0]        data_out;

  always #5 clk = ~clk;    // 100 MHz

  exp_lut #(
    .DEPTH(DEPTH), .INIT_FILE(INIT_FILE)
  ) dut (
    .clk              (clk),
    .rst_n            (rst_n),
    .valid_in         (valid_in),
    .input_difference (input_difference),
    .valid_out        (valid_out),
    .data_out         (data_out)
  );

  // ---- Expected value: same formula as N7 / gen_exp_lut.py, not read from .mem --
  function automatic logic [DATA_W-1:0] exp_ref(input longint diff);
    real    v;
    integer q;
    if (diff <= 64'sd0)            return 16'hFFFF; // saturate <= 0 to exp(0) = 1.0
    if (diff >= longint'(DEPTH))   return 16'h0000; // clip >= 1024 to 0
    v = $exp(-real'(diff) * SCALE) * 65535.0;
    q = $rtoi(v + 0.5);                             // round to nearest
    if (q > 65535) q = 65535;
    if (q < 0)     q = 0;
    return q[DATA_W-1:0];
  endfunction

  // Corner cases: negative clamp rails, zero, boundary, and positive underflow rails
  function automatic longint edge_case(input int i);
    case (i)
      0:  return -64'sd2147483648;              // INT32_MIN
      1:  return -64'sd1024;
      2:  return -64'sd1;
      3:  return  64'sd0;                       // peak: 0xFFFF
      4:  return  64'sd64;                      // exp(-1)
      5:  return  64'sd512;                     // exp(-8)
      6:  return  64'sd1023;                    // last table entry
      7:  return  64'sd1024;                    // first clipped entry
      8:  return  64'sd1025;
      9:  return  64'sd65535;
      10: return  64'sd1048576;
      default: return 64'sd2147483647;          // INT32_MAX
    endcase
  endfunction

  // ---- Model of the DUT outputs and history ---------------------------------
  logic [DATA_W-1:0] h_val [0:LAT];
  logic              h_vld [0:LAT];
  int                h_cyc [0:LAT];

  int     cyc = 0, since_rst = 0, rst_cycles = 0;
  int     checks = 0, errors = 0;
  logic   n_valid;
  longint n_diff;
  logic [DATA_W-1:0] aba_first = '0;

  task automatic model_reset();
    for (int h = 0; h <= LAT; h++) begin
      h_val[h] = '0;
      h_vld[h] = 1'b0;
      h_cyc[h] = -1;
    end
  endtask

  initial model_reset();

  always @(posedge clk) begin
    if (!rst_n) begin
      // In reset: valid_out must be 0
      if (rst_cycles > 0) begin
        checks++;
        if (valid_out !== 1'b0) begin
          $display("ERROR at %0t: in reset, valid_out = %b (expected 0)", $time, valid_out);
          errors++;
        end
      end
      rst_cycles++;
      valid_in <= 1'b0;
      model_reset();
      since_rst = 0;
    end else begin
      rst_cycles = 0;

      // 1. Check: outputs now show the input driven LAT+1 edges ago (no race)
      if (since_rst > LAT) begin
        checks++;
        if (valid_out !== h_vld[LAT]) begin
          if (errors < 10)
            $display("ERROR at %0t: valid_out = %b, expected %b",
                     $time, valid_out, h_vld[LAT]);
          errors++;
        end else if (h_vld[LAT] && (data_out !== h_val[LAT])) begin
          if (errors < 10)
            $display("ERROR at %0t: data_out = 0x%04h, expected 0x%04h",
                     $time, data_out, h_val[LAT]);
          errors++;
        end

        // Verify A -> B -> A repeatability
        if (h_cyc[LAT] == P_ABA)
          aba_first <= data_out;
        else if (h_cyc[LAT] == P_ABA + 2 && data_out !== aba_first) begin
          $display("ERROR at %0t: A->B->A mismatch: first=0x%04h, second=0x%04h",
                   $time, aba_first, data_out);
          errors++;
        end
      end

      // 2. Age the history
      for (int h = LAT; h > 0; h--) begin
        h_val[h] = h_val[h-1];
        h_vld[h] = h_vld[h-1];
        h_cyc[h] = h_cyc[h-1];
      end

      // 3. Choose this clock's input
      if (cyc < P_EDGE) begin                       // every table entry [0, 1023]
        n_valid = 1'b1; n_diff = longint'(cyc) - longint'(P_SWEEP);
      end else if (cyc < P_ABA) begin               // corner/rail cases
        n_valid = 1'b1; n_diff = edge_case(cyc - P_EDGE);
      end else if (cyc == P_ABA) begin              // A -> B -> A: first A
        n_valid = 1'b1; n_diff = 64'sd64;
      end else if (cyc == P_ABA + 1) begin          // A -> B -> A: B
        n_valid = 1'b1; n_diff = 64'sd512;
      end else if (cyc == P_ABA + 2) begin          // A -> B -> A: second A
        n_valid = 1'b1; n_diff = 64'sd64;
      end else if (cyc == P_GATE) begin             // one lookup ...
        n_valid = 1'b1; n_diff = 64'sd10;
      end else if (cyc < P_RAND) begin              // ... then valid_in = 0 bubbles
        n_valid = 1'b0; n_diff = 64'sd50;
      end else if (cyc < P_END) begin               // random stream (negative, in-range, clipped)
        n_valid = ($urandom_range(0, 9) < 8);
        if ($urandom_range(0, 9) < 6)
          n_diff = longint'($urandom_range(0, DEPTH - 1));
        else if ($urandom_range(0, 1) == 0)
          n_diff = -longint'($urandom_range(1, 4096));
        else
          n_diff = longint'($urandom_range(DEPTH, 65535));
      end else begin                                // done: stop feeding
        n_valid = 1'b0; n_diff = 64'sd0;
      end

      valid_in         <= n_valid;
      input_difference <= n_diff[IN_W-1:0];

      // 4. Update the model
      h_vld[0] = n_valid;
      h_val[0] = exp_ref(n_diff);
      h_cyc[0] = cyc;

      // Milestones for N7 (1/64 nat)
      if (cyc == 0 || cyc == 1 || cyc == 64 || cyc == 512 || cyc == DEPTH - 1)
        $display("  Milestone k=%0d: expected 0x%04h", cyc, exp_ref(longint'(cyc)));

      cyc++;
      since_rst++;
    end
  end

  // ---- Reset, reset again mid-run, then report -------------------------------
  initial begin
    repeat (5) @(posedge clk);
    rst_n <= 1'b1;
    wait (cyc == RST_AT);
    @(posedge clk);
    rst_n <= 1'b0;
    repeat (3) @(posedge clk);
    rst_n <= 1'b1;
    wait (cyc == P_END + LAT + 2);
    @(posedge clk);
    if (errors == 0 && checks > 0)
      $display("PASS: %0d checks, 0 errors", checks);
    else
      $display("FAIL: %0d errors in %0d checks", errors, checks);
    $finish;
  end

endmodule