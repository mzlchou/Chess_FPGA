// =============================================================================
// tb_mme_golden.sv
// Golden-model testbench for mme: real layers of Matthew's model. Simulation only.
// Owner: Michael
//
// Vectors come from scripts/ref/mme_golden.py, which takes Matthew's activation codes,
// INT8 weights and bias codes, and his accumulators (*.acc) as the expected answer.
// check.bat runs it first:  scripts\check.bat sim tb_mme_golden
// By hand:  python scripts/ref/mme_golden.py --vectors <run folder>
//
// Full size (64 lanes x 8 columns, real read latencies), the real memories around mme
// (mem_bank for the lane, column and param banks, weight_mem for the weights), filled
// through their write ports. Then 15 commands back to back at full rate: token
// projection, block 0 qkv / out_proj / linear1 / linear2 / QK x4, block 15 qkv / QK x4,
// policy from.to. Every drain beat is checked lane by lane against Matthew, plus d_col,
// d_last and one done per command. Stalls, resets and odd sizes are tb_mme's job.
// Prints one line: PASS: N checks, 0 errors   or   FAIL: E errors in N checks
// =============================================================================
`timescale 1ns / 1ps

module tb_mme_golden;
  import accel_pkg::*;

  localparam int L = LANES, C = COLS;              // 64 x 8
  localparam int AW_A = 12, AW_C = 10, AW_W = 16, AW_P = 7;
  localparam int N_A = 1 << AW_A, N_C = 1 << AW_C, N_W = 1 << AW_W, N_P = 1 << AW_P;
  localparam int N_CMD = 64, N_E = 4096;
  localparam int NW = 12;                          // mme n_steps / n_cols width
  localparam int ADDR_W = WT_AW;                   // mme address ports: 18

  logic clk = 0;
  always #5 clk = ~clk;
  logic rst_n = 0;

  // ---- vectors ----------------------------------------------------------------------
  logic [L*ACT_W-1:0]   am  [N_A];
  logic [L*ACT_W-1:0]   cm  [N_C];
  logic [C*WT_W-1:0]    wm  [N_W];
  logic [C*BIAS_W-1:0]  pm  [N_P];
  logic [255:0]         cmdm[N_CMD];
  logic [L*MAC_ACC_W-1:0] em [N_E];
  logic [31:0]          cnt [6];
  int n_a, n_c, n_w, n_p, n_cmd, n_e, n_fill;

  initial begin
    $readmemh("mmeg_cnt.mem", cnt);
    $readmemh("mmeg_a.mem",   am);
    $readmemh("mmeg_c.mem",   cm);
    $readmemh("mmeg_w.mem",   wm);
    $readmemh("mmeg_p.mem",   pm);
    $readmemh("mmeg_cmd.mem", cmdm);
    $readmemh("mmeg_exp.mem", em);
    n_a = cnt[0]; n_c = cnt[1]; n_w = cnt[2]; n_p = cnt[3]; n_cmd = cnt[4]; n_e = cnt[5];
    if ($isunknown(cnt[5]) || n_cmd == 0) begin
      $display("ERROR mme_golden: no vectors (run scripts/ref/mme_golden.py --vectors <run folder>)");
      $display("FAIL: 1 errors in 0 checks");
      $finish;
    end
    if (n_a > N_A || n_c > N_C || n_w > N_W || n_p > N_P || n_cmd > N_CMD || n_e > N_E) begin
      $display("ERROR mme_golden: vector file bigger than the testbench arrays");
      $display("FAIL: 1 errors in 0 checks");
      $finish;
    end
    n_fill = n_w;
    if (n_a > n_fill) n_fill = n_a;
    if (n_c > n_fill) n_fill = n_c;
    if (n_p > n_fill) n_fill = n_p;
  end

  // ---- DUT and memories -------------------------------------------------------------
  logic              start = 0;
  logic [1:0]        mode = 0;
  logic [NW-1:0]     n_steps = 1, n_cols = 1;
  logic [ADDR_W-1:0] a_base = 0, c_base = 0, p_base = 0;
  logic              bias_en = 0;
  logic              busy, mme_done;

  logic                  a_re, c_re, p_re;
  logic [ADDR_W-1:0]     a_raddr, c_raddr, p_raddr;
  logic [L*ACT_W-1:0]    a_rdata, c_rdata;
  logic [C*BIAS_W-1:0]   p_rdata;
  logic                  w_rd_start, w_valid, w_ready;
  logic [ADDR_W-1:0]     w_rd_addr;
  logic [C*WT_W-1:0]     w_data;
  logic                  d_valid, d_last;
  logic                  d_ready = 0;
  logic [L*MAC_ACC_W-1:0] d_data, row_max;
  logic [NW-1:0]         d_col;

  logic                  awe = 0, cwe = 0, wwe = 0, pwe = 0;
  logic [AW_A-1:0]       awaddr = 0;
  logic [AW_C-1:0]       cwaddr = 0;
  logic [AW_W-1:0]       wwaddr = 0;
  logic [AW_P-1:0]       pwaddr = 0;
  logic [L*ACT_W-1:0]    awdata = 0, cwdata = 0;
  logic [C*WT_W-1:0]     wwdata = 0;
  logic [C*BIAS_W-1:0]   pwdata = 0;

  mme #(.ADDR_W(ADDR_W), .N_W(NW)) dut (
    .clk, .rst_n,
    .start, .mode, .n_steps, .n_cols, .a_base, .c_base, .p_base, .bias_en,
    .busy, .done(mme_done),
    .a_re, .a_raddr, .a_rdata,
    .c_re, .c_raddr, .c_rdata,
    .w_rd_start, .w_rd_addr, .w_valid, .w_ready, .w_data,
    .p_re, .p_raddr, .p_rdata,
    .d_valid, .d_ready, .d_data, .d_col, .d_last,
    .row_max
  );

  mem_bank #(.WORD_W(L*ACT_W), .DEPTH(N_A), .N_RD(1), .RD_LAT(RD_LAT), .STYLE(0)) u_abank (
    .clk, .rst_n, .we(awe), .waddr(awaddr), .wdata(awdata),
    .re(a_re), .raddr(a_raddr[AW_A-1:0]), .rdata(a_rdata), .rvalid());

  mem_bank #(.WORD_W(L*ACT_W), .DEPTH(N_C), .N_RD(1), .RD_LAT(RD_LAT), .STYLE(0)) u_cbank (
    .clk, .rst_n, .we(cwe), .waddr(cwaddr), .wdata(cwdata),
    .re(c_re), .raddr(c_raddr[AW_C-1:0]), .rdata(c_rdata), .rvalid());

  mem_bank #(.WORD_W(C*BIAS_W), .DEPTH(N_P), .N_RD(1), .RD_LAT(RD_LAT), .STYLE(0)) u_pbank (
    .clk, .rst_n, .we(pwe), .waddr(pwaddr), .wdata(pwdata),
    .re(p_re), .raddr(p_raddr[AW_P-1:0]), .rdata(p_rdata), .rvalid());

  weight_mem #(.WORD_W(C*WT_W), .DEPTH(N_W), .STYLE(0)) u_wmem (
    .clk, .rst_n, .we(wwe), .waddr(wwaddr), .wdata(wwdata),
    .rd_start(w_rd_start), .rd_addr(w_rd_addr[AW_W-1:0]),
    .w_valid(w_valid), .w_ready(w_ready), .w_data(w_data));

  // ---- driver and checker (one clocked block) ----------------------------------------
  int  cyc = 0, fill = 0, ci = 0, exp_col = 0, idle = 0, checks = 0, errors = 0, cmd_err = 0;
  bit  active = 0, filled = 0, finished = 0;
  int  c_mode, c_k, c_n, c_a, c_c, c_p, c_b, c_e;
  logic signed [MAC_ACC_W-1:0] g, e;
  int  bad_lanes;

  function automatic int fld(input logic [255:0] w, input int i);
    return int'(w[32*i +: 32]);
  endfunction

  task automatic err(input string what);
    if (errors < 10)
      $display("ERROR mme_golden cmd %0d (mode %0d K %0d N %0d) col %0d at %0t: %s",
               ci, c_mode, c_k, c_n, exp_col, $time, what);
    errors++;
  endtask

  always @(posedge clk) begin
    cyc++;
    if (cyc == 4) rst_n <= 1;
    start <= 0;
    awe <= 0; cwe <= 0; wwe <= 0; pwe <= 0;

    if (rst_n && !filled) begin
      // fill every memory through its write port, one word per cycle each
      awe <= (fill < n_a); awaddr <= AW_A'(fill); if (fill < n_a) awdata <= am[fill];
      cwe <= (fill < n_c); cwaddr <= AW_C'(fill); if (fill < n_c) cwdata <= cm[fill];
      wwe <= (fill < n_w); wwaddr <= AW_W'(fill); if (fill < n_w) wwdata <= wm[fill];
      pwe <= (fill < n_p); pwaddr <= AW_P'(fill); if (fill < n_p) pwdata <= pm[fill];
      fill++;
      if (fill == n_fill + 4) begin filled = 1; d_ready <= 1; end
    end

    else if (filled && !finished) begin
      // 1. a beat taken this edge: next column, every lane equal to Matthew's acc
      if (d_valid && d_ready) begin
        idle = 0;
        if (!active || exp_col >= c_n) err("unexpected beat");
        else begin
          checks += L + 2;
          if (int'(d_col) != exp_col)               err("wrong d_col");
          if (d_last !== (exp_col == c_n - 1))      err("wrong d_last");
          bad_lanes = 0;
          for (int s = 0; s < L; s++) begin
            g = d_data[s*MAC_ACC_W +: MAC_ACC_W];
            e = em[c_e + exp_col][s*MAC_ACC_W +: MAC_ACC_W];
            if (g !== e) begin
              if (bad_lanes == 0 && errors < 10)
                $display("ERROR mme_golden cmd %0d col %0d lane %0d: got %0d, Matthew %0d", ci, exp_col, s, g, e);
              bad_lanes++;
            end
          end
          if (bad_lanes != 0) begin errors++; cmd_err++; end
          exp_col++;
        end
      end

      // 2. done: once, after the last column
      if (mme_done) begin
        checks++;
        if (!active)           err("done with no command");
        else if (exp_col != c_n) err("done before every column came out");
        $display("mme_golden: cmd %0d mode %0d K %0d N %0d bias %0d: %0d beats, %s",
                 ci, c_mode, c_k, c_n, c_b, exp_col, (cmd_err == 0) ? "match" : "MISMATCH");
        active = 0;
        ci++;
        if (ci == n_cmd) finished = 1;
      end

      // 3. next command
      if (!active && !busy && !mme_done && !finished) begin
        c_mode = fld(cmdm[ci], 0); c_k = fld(cmdm[ci], 1); c_n = fld(cmdm[ci], 2);
        c_a = fld(cmdm[ci], 3);    c_c = fld(cmdm[ci], 4); c_p = fld(cmdm[ci], 5);
        c_b = fld(cmdm[ci], 6);    c_e = fld(cmdm[ci], 7);
        start   <= 1;
        mode    <= 2'(c_mode);
        n_steps <= NW'(c_k);
        n_cols  <= NW'(c_n);
        a_base  <= ADDR_W'(c_a);
        c_base  <= ADDR_W'(c_c);
        p_base  <= ADDR_W'(c_p);
        bias_en <= c_b[0];
        active = 1; exp_col = 0; idle = 0; cmd_err = 0;
      end

      if (active) idle++;
      if (idle > 20000) begin err("hung"); finished = 1; end
    end

    if (finished) begin
      if (errors == 0) $display("PASS: %0d checks, 0 errors", checks);
      else             $display("FAIL: %0d errors in %0d checks", errors, checks);
      $finish;
    end
  end

endmodule
