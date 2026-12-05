`timescale 1ns/1ps
module tb_wide_tiled_int8_saif #(
  parameter int unsigned CFG_CIN  = 1,
  parameter int unsigned CFG_COUT = 1
);
  logic clk = 1'b0, rst = 1'b1;
  always #2.500 clk = ~clk;

  logic task_start = 1'b0;
  logic [8:0] cfg_nh = 9'd511;
  logic [4:0] cfg_cin = CFG_CIN[4:0], cfg_cout = CFG_COUT[4:0];
  logic tile_req_valid; logic [4:0] tile_ci_base, tile_co_base; logic [2:0] tile_ci_cnt, tile_co_cnt;
  logic x_preload_valid = 1'b0; logic [1:0] x_preload_cin = '0; logic [4:0] x_preload_group = '0;
  logic [127:0] x_preload_data_vec = '0; logic x_preload_ready;
  logic h_preload_valid = 1'b0; logic [1:0] h_preload_cin = '0, h_preload_cout = '0; logic [4:0] h_preload_group = '0;
  logic [127:0] h_preload_data_vec = '0; logic h_preload_ready;
  logic group_out_ready; logic [4:0] group_co_base; logic [2:0] group_co_cnt;
  logic group_out_done = 1'b0;
  logic y_read_en = 1'b0; logic [1:0] y_read_cout = '0; logic [4:0] y_read_pair = '0;
  logic y_read_ready, y_read_valid; logic [32*32-1:0] y_read_data_vec;
  logic bypass_active, task_busy, task_done, cfg_error;
  logic [31:0] sum_core_cycles, sum_wall_cycles, accum_cycles;

  fact_wide_tiled_matrix #(
    .PRECISION(8),
    .R(512),
    .LANES(16),
    .FACT_AREA_TRIM_CTRL(1'b1)
  ) dut (
    .clk(clk), .rst(rst),
    .task_start(task_start), .cfg_nh(cfg_nh), .cfg_cin(cfg_cin), .cfg_cout(cfg_cout), .cfg_r14_sep_mode(1'b0),
    .tile_req_valid(tile_req_valid), .tile_ci_base(tile_ci_base), .tile_ci_cnt(tile_ci_cnt),
    .tile_co_base(tile_co_base), .tile_co_cnt(tile_co_cnt),
    .x_preload_valid(x_preload_valid), .x_preload_cin(x_preload_cin), .x_preload_group(x_preload_group),
    .x_preload_data_vec(x_preload_data_vec), .x_preload_ready(x_preload_ready),
    .h_preload_valid(h_preload_valid), .h_preload_cin(h_preload_cin), .h_preload_cout(h_preload_cout),
    .h_preload_group(h_preload_group), .h_preload_data_vec(h_preload_data_vec), .h_preload_ready(h_preload_ready),
    .group_out_ready(group_out_ready), .group_co_base(group_co_base), .group_co_cnt(group_co_cnt), .group_out_done(group_out_done),
    .y_read_en(y_read_en), .y_read_cout(y_read_cout), .y_read_pair(y_read_pair),
    .y_read_ready(y_read_ready), .y_read_valid(y_read_valid), .y_read_data_vec(y_read_data_vec),
    .bypass_active(bypass_active), .task_busy(task_busy), .task_done(task_done), .cfg_error(cfg_error),
    .sum_core_cycles(sum_core_cycles), .sum_wall_cycles(sum_wall_cycles), .accum_cycles(accum_cycles)
  );

  function automatic logic signed [7:0] gen_x(input int ch, input int idx);
    int v = (((ch * 37) + (idx * 13) + 19) % 255) - 127; return v[7:0];
  endfunction
  function automatic logic signed [7:0] gen_h(input int co, input int ci, input int idx);
    int v;
    if (idx >= 511) return 8'sd0;
    v = (((co * 29) + (ci * 17) + (idx * 7) + 11) % 255) - 127; return v[7:0];
  endfunction

  initial begin
    int cur_ci_base = -1, cur_co_base = -1, cur_ci_cnt = 0, cur_co_cnt = 0;
    int x_c = 0, x_g = 0, h_o = 0, h_c = 0, h_g = 0, req_co = 0, req_p = 0, rx_cnt = 0, exp_cnt = 0;
    bit x_done = 1'b1, h_done = 1'b1, rd_all_sent = 1'b1, out_done_sent = 1'b1, tile_inited = 1'b0;
    repeat (5) @(posedge clk);
    rst = 1'b0;
    repeat (2) @(posedge clk);
    @(negedge clk); task_start = 1'b1;
    @(posedge clk); @(negedge clk); task_start = 1'b0;

    while (!task_done) begin
      if (tile_req_valid && (!tile_inited || (int'(tile_ci_base) != cur_ci_base) || (int'(tile_co_base) != cur_co_base))) begin
        cur_ci_base = int'(tile_ci_base); cur_co_base = int'(tile_co_base);
        cur_ci_cnt  = int'(tile_ci_cnt);  cur_co_cnt  = int'(tile_co_cnt);
        x_c = 0; x_g = 0; x_done = 1'b0;
        h_o = 0; h_c = 0; h_g = 0; h_done = 1'b0;
        req_co = 0; req_p = 0; rx_cnt = 0; exp_cnt = cur_co_cnt * 32;
        rd_all_sent = 1'b0; out_done_sent = 1'b0; tile_inited = 1'b1;
      end
      @(negedge clk);
      if (!x_done && x_preload_ready) begin
        x_preload_valid = 1'b1; x_preload_cin = x_c[1:0]; x_preload_group = x_g[4:0];
        for (int l = 0; l < 16; l++) x_preload_data_vec[l*8 +: 8] = gen_x(cur_ci_base + x_c, x_g*16 + l);
      end else x_preload_valid = 1'b0;
      if (!h_done && h_preload_ready) begin
        h_preload_valid = 1'b1; h_preload_cin = h_c[1:0]; h_preload_cout = h_o[1:0]; h_preload_group = h_g[4:0];
        for (int l = 0; l < 16; l++) h_preload_data_vec[l*8 +: 8] = gen_h(cur_co_base + h_o, cur_ci_base + h_c, h_g*16 + l);
      end else h_preload_valid = 1'b0;
      if (group_out_ready && !rd_all_sent) begin
        y_read_en = 1'b1; y_read_cout = req_co[1:0]; y_read_pair = req_p[4:0];
      end else y_read_en = 1'b0;
      group_out_done = (group_out_ready && (rx_cnt == exp_cnt) && !out_done_sent);
      @(posedge clk);
      if (x_preload_valid && x_preload_ready) begin
        if (x_g == 31) begin x_g = 0; if (x_c + 1 == cur_ci_cnt) x_done = 1'b1; else x_c++; end else x_g++;
      end
      if (h_preload_valid && h_preload_ready) begin
        if (h_g == 31) begin h_g = 0; if (h_c + 1 == cur_ci_cnt) begin h_c = 0; if (h_o + 1 == cur_co_cnt) h_done = 1'b1; else h_o++; end else h_c++; end else h_g++;
      end
      if (y_read_en && y_read_ready) begin
        if (req_p == 31) begin req_p = 0; if (req_co + 1 == cur_co_cnt) rd_all_sent = 1'b1; else req_co++; end else req_p++;
      end
      if (y_read_valid) rx_cnt++;
      if (group_out_done) out_done_sent = 1'b1;
    end
    repeat (5) @(posedge clk);
    $display("WIDE_TILED_INT8_SAIF_DONE cin=%0d cout=%0d wall=%0d", CFG_CIN, CFG_COUT, sum_wall_cycles);
    $finish;
  end
endmodule
