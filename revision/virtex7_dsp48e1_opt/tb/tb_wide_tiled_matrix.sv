`timescale 1ns/1ps
module tb_wide_tiled_matrix #(
  parameter int unsigned DUT_PREC  = 8,
  parameter int unsigned DUT_R     = 512,
  parameter int unsigned DUT_LANES = 16,
  parameter bit          RUN_CONT_25 = 1'b1,
  parameter bit          RUN_BP_3    = 1'b1
);
  localparam int unsigned N = 2 * DUT_R;
  localparam int unsigned WOUT = 2 * DUT_LANES;
  localparam int unsigned GROUPS_PER_CH = DUT_R / DUT_LANES;
  localparam int unsigned PAIRS_PER_CO  = DUT_R / DUT_LANES;
  localparam int unsigned GROUP_W = $clog2(GROUPS_PER_CH);
  localparam int unsigned PAIR_W  = $clog2(PAIRS_PER_CO);

  logic clk = 1'b0;
  logic rst = 1'b1;
  always #2.0 clk = ~clk;

  logic task_start = 1'b0;
  logic [8:0] cfg_nh = 9'(DUT_R - 1);
  logic [4:0] cfg_cin = 5'd1, cfg_cout = 5'd1;
  logic tile_req_valid;
  logic [4:0] tile_ci_base, tile_co_base;
  logic [2:0] tile_ci_cnt, tile_co_cnt;

  logic x_preload_valid = 1'b0;
  logic [1:0] x_preload_cin = 2'd0;
  logic [GROUP_W-1:0] x_preload_group = '0;
  logic [DUT_LANES*DUT_PREC-1:0] x_preload_data_vec = '0;
  logic x_preload_ready;

  logic h_preload_valid = 1'b0;
  logic [1:0] h_preload_cin = 2'd0, h_preload_cout = 2'd0;
  logic [GROUP_W-1:0] h_preload_group = '0;
  logic [DUT_LANES*DUT_PREC-1:0] h_preload_data_vec = '0;
  logic h_preload_ready;

  logic group_out_ready;
  logic [4:0] group_co_base;
  logic [2:0] group_co_cnt;
  logic group_out_done = 1'b0;
  logic y_read_en = 1'b0;
  logic [1:0] y_read_cout = 2'd0;
  logic [PAIR_W-1:0] y_read_pair = '0;
  logic y_read_ready, y_read_valid;
  logic [WOUT*32-1:0] y_read_data_vec;

  logic bypass_active, task_busy, task_done, cfg_error;
  logic [31:0] sum_core_cycles, sum_wall_cycles, accum_cycles;

  fact_wide_tiled_matrix #(
    .PRECISION(DUT_PREC), .R(DUT_R), .LANES(DUT_LANES)
  ) u_dut (
    .clk, .rst, .task_start, .cfg_nh, .cfg_cin, .cfg_cout, .cfg_r14_sep_mode(1'b0),
    .tile_req_valid, .tile_ci_base, .tile_ci_cnt, .tile_co_base, .tile_co_cnt,
    .x_preload_valid, .x_preload_cin, .x_preload_group, .x_preload_data_vec, .x_preload_ready,
    .h_preload_valid, .h_preload_cin, .h_preload_cout, .h_preload_group, .h_preload_data_vec, .h_preload_ready,
    .group_out_ready, .group_co_base, .group_co_cnt, .group_out_done,
    .y_read_en, .y_read_cout, .y_read_pair, .y_read_ready, .y_read_valid, .y_read_data_vec,
    .bypass_active, .task_busy, .task_done, .cfg_error, .sum_core_cycles, .sum_wall_cycles, .accum_cycles
  );

  int cyc = 0;
  always @(posedge clk) cyc <= cyc + 1;

  function automatic int gen_x(input int ci, input int idx);
    if (DUT_PREC == 4) return ((ci * 37 + idx * 13 + 5) % 16) - 8;
    else return ((ci * 73 + idx * 29 + 17) % 256) - 128;
  endfunction

  function automatic int gen_h(input int co, input int ci, input int idx, input int nh);
    if (idx >= nh) return 0;
    if (DUT_PREC == 4) return ((co * 29 + ci * 19 + idx * 7 + 3) % 16) - 8;
    else return ((co * 59 + ci * 41 + idx * 19 + 11) % 256) - 128;
  endfunction

  logic signed [63:0] gold [0:15][0:N-1];
  logic signed [31:0] got  [0:15][0:N-1];
  int total_mismatches = 0;

  task automatic run_workload(input int ci_tot, input int co_tot, input bit use_bp);
    int nh = DUT_R - 1;
    int first_pre, last_y, mismatches;
    int cur_ci_base, cur_co_base, cur_ci_cnt, cur_co_cnt;
    int x_c, x_g; bit x_done;
    int h_o, h_c, h_g; bit h_done;
    int req_co, req_p, rx_co, rx_p, rx_cnt, exp_cnt;
    bit rd_all_sent, out_done_sent, tile_inited;
    int unsigned bp_lfsr;
    bp_lfsr = 32'hACE1_1337 ^ (ci_tot * 32'h9E37_79B1) ^ (co_tot * 32'h85EB_CA77);

    for (int o = 0; o < co_tot; o++) begin
      for (int n = 0; n < N; n++) begin
        longint acc = 0;
        for (int c = 0; c < ci_tot; c++) begin
          int k_lo = (n >= DUT_R) ? (n - (DUT_R - 1)) : 0;
          int k_hi = (n < nh) ? n : (nh - 1);
          for (int k = k_lo; k <= k_hi; k++)
            acc += longint'(gen_x(c, n - k)) * longint'(gen_h(o, c, k, nh));
        end
        gold[o][n] = acc;
        got[o][n]  = 32'sd0;
      end
    end

    first_pre = -1; last_y = -1;
    cfg_nh = nh[8:0]; cfg_cin = ci_tot[4:0]; cfg_cout = co_tot[4:0];
    cur_ci_base = -1; cur_co_base = -1;
    x_done = 1'b1; h_done = 1'b1;
    rd_all_sent = 1'b1; out_done_sent = 1'b1; tile_inited = 1'b0;

    @(negedge clk); task_start = 1'b1;
    @(posedge clk); @(negedge clk); task_start = 1'b0;

    while (!task_done) begin
      if (tile_req_valid && (!tile_inited || (int'(tile_ci_base) != cur_ci_base) || (int'(tile_co_base) != cur_co_base))) begin
        cur_ci_base = int'(tile_ci_base); cur_co_base = int'(tile_co_base);
        cur_ci_cnt  = int'(tile_ci_cnt);  cur_co_cnt  = int'(tile_co_cnt);
        x_c = 0; x_g = 0; x_done = 1'b0;
        h_o = 0; h_c = 0; h_g = 0; h_done = 1'b0;
        req_co = 0; req_p = 0; rx_co = 0; rx_p = 0; rx_cnt = 0;
        exp_cnt = cur_co_cnt * PAIRS_PER_CO;
        rd_all_sent = 1'b0; out_done_sent = 1'b0; tile_inited = 1'b1;
      end

      @(negedge clk);
      bp_lfsr = {bp_lfsr[30:0], bp_lfsr[31] ^ bp_lfsr[21] ^ bp_lfsr[1] ^ bp_lfsr[0]};
      if (!x_done && x_preload_ready && (!use_bp || (bp_lfsr[1:0] != 2'b00))) begin
        x_preload_valid = 1'b1; x_preload_cin = x_c[1:0]; x_preload_group = x_g[GROUP_W-1:0];
        for (int lane = 0; lane < DUT_LANES; lane++)
          x_preload_data_vec[lane*DUT_PREC +: DUT_PREC] = gen_x(cur_ci_base + x_c, x_g*DUT_LANES + lane);
      end else x_preload_valid = 1'b0;

      if (!h_done && h_preload_ready && (!use_bp || (bp_lfsr[3:2] != 2'b00))) begin
        h_preload_valid = 1'b1; h_preload_cin = h_c[1:0]; h_preload_cout = h_o[1:0]; h_preload_group = h_g[GROUP_W-1:0];
        for (int lane = 0; lane < DUT_LANES; lane++)
          h_preload_data_vec[lane*DUT_PREC +: DUT_PREC] = gen_h(cur_co_base + h_o, cur_ci_base + h_c, h_g*DUT_LANES + lane, nh);
      end else h_preload_valid = 1'b0;

      if (group_out_ready && !rd_all_sent && (!use_bp || (bp_lfsr[5:4] != 2'b00))) begin
        y_read_en = 1'b1; y_read_cout = req_co[1:0]; y_read_pair = req_p[PAIR_W-1:0];
      end else begin
        y_read_en = 1'b0; y_read_cout = req_co[1:0]; y_read_pair = req_p[PAIR_W-1:0];
      end

      group_out_done = (group_out_ready && (rx_cnt == exp_cnt) && !out_done_sent);

      @(posedge clk);
      if (x_preload_valid && x_preload_ready) begin
        if (first_pre < 0) first_pre = cyc;
        if (x_g == GROUPS_PER_CH - 1) begin
          x_g = 0;
          if (x_c + 1 == cur_ci_cnt) x_done = 1'b1; else x_c = x_c + 1;
        end else x_g = x_g + 1;
      end
      if (h_preload_valid && h_preload_ready) begin
        if (first_pre < 0) first_pre = cyc;
        if (h_g == GROUPS_PER_CH - 1) begin
          h_g = 0;
          if (h_c + 1 == cur_ci_cnt) begin
            h_c = 0;
            if (h_o + 1 == cur_co_cnt) h_done = 1'b1; else h_o = h_o + 1;
          end else h_c = h_c + 1;
        end else h_g = h_g + 1;
      end
      if (y_read_en && y_read_ready) begin
        if (req_p == PAIRS_PER_CO - 1) begin
          req_p = 0;
          if (req_co + 1 == cur_co_cnt) rd_all_sent = 1'b1; else req_co = req_co + 1;
        end else req_p = req_p + 1;
      end
      if (y_read_valid) begin
        for (int lane = 0; lane < WOUT; lane++)
          got[int'(group_co_base) + rx_co][rx_p*WOUT + lane] = $signed(y_read_data_vec[lane*32 +: 32]);
        last_y = cyc; rx_cnt = rx_cnt + 1;
        if (rx_p == PAIRS_PER_CO - 1) begin rx_p = 0; rx_co = rx_co + 1; end else rx_p = rx_p + 1;
      end
      if (group_out_done) out_done_sent = 1'b1;
    end

    @(negedge clk);
    x_preload_valid = 1'b0; h_preload_valid = 1'b0; y_read_en = 1'b0; group_out_done = 1'b0;

    mismatches = 0;
    for (int o = 0; o < co_tot; o++) begin
      for (int n = 0; n < N; n++) begin
        if (longint'(got[o][n]) !== gold[o][n]) begin
          if (mismatches < 3)
            $display("MISMATCH p%0d_n%0d %0dx%0d co=%0d n=%0d got=%0d gold=%0d", DUT_PREC, N, ci_tot, co_tot, o, n, got[o][n], gold[o][n]);
          mismatches++;
        end
      end
    end
    total_mismatches += mismatches;
    $display("MATRIX_CASE prec=%0d N=%0d cin=%0d cout=%0d bp=%0d full_tx=%0d sum_wall=%0d sum_core=%0d post_accum=%0d slots=%0d mismatches=%0d",
             DUT_PREC, N, ci_tot, co_tot, use_bp, (last_y - first_pre + 1),
             sum_wall_cycles, sum_core_cycles, accum_cycles, co_tot * N, mismatches);
    repeat (5) @(posedge clk);
  endtask

  initial begin
    static int chs[5] = '{1, 2, 4, 8, 16};
    repeat (5) @(posedge clk);
    rst = 1'b0;
    repeat (2) @(posedge clk);
    if (RUN_CONT_25) begin
      for (int i = 0; i < 5; i++)
        for (int j = 0; j < 5; j++)
          run_workload(chs[i], chs[j], 1'b0);
    end
    if (RUN_BP_3) begin
      run_workload(1, 1, 1'b1);
      run_workload(4, 4, 1'b1);
      run_workload(16, 16, 1'b1);
    end
    if (total_mismatches == 0)
      $display("MATRIX_BUILD_PASS prec=%0d N=%0d total_mismatches=0", DUT_PREC, N);
    else
      $display("MATRIX_BUILD_FAIL prec=%0d N=%0d total_mismatches=%0d", DUT_PREC, N, total_mismatches);
    $finish;
  end
endmodule
