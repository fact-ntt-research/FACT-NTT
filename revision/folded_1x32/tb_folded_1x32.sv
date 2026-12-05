`timescale 1ns/1ps

module tb_folded_1x32 #(
  parameter int unsigned DUT_CIN     = 1,
  parameter int unsigned DUT_NH      = 511,
  parameter int unsigned DUT_PATTERN = 6
);
  `include "common_vectors.svh"

  localparam int R = 512;
  localparam int N = 1024;
  localparam int BOUND = 8;

  logic clk = 1'b0;
  logic rst = 1'b1;
  always #2 clk = ~clk;

  longint unsigned cyc = 0;
  always @(posedge clk) begin
    if (rst) cyc <= 0;
    else cyc <= cyc + 1;
    if (cyc > 200000) $fatal(1, "FOLDED_1X32_TB_TIMEOUT cyc=%0d", cyc);
  end

  logic               start;
  logic [8:0]         cfg_nh;
  logic [2:0]         cfg_cin;
  logic               preload_valid;
  logic               preload_is_h;
  logic [1:0]         preload_cin;
  logic [8:0]         preload_idx;
  logic signed [18:0] preload_data;
  logic               y_read_en;
  logic [9:0]         y_read_idx;
  logic               y_read_valid;
  logic signed [31:0] y_read_data;
  logic               busy;
  logic               done;
  logic               cfg_error;
  logic [15:0]        compute_cycles;

  ntt46_zero_pad_p520_n1024_1x32_folded_local_core u_dut (.*);

  function automatic int signed pick_x(input int idx, input int ch, input int pat);
    case (pat)
      0: return ((idx * 5 + ch * 3 + 7) % 16) - 8;
      1: return 7;
      2: return -8;
      3: return ((idx + ch) & 1) ? -8 : 7;
      4: return (idx == (ch ? 17 : 0)) ? (ch + 1) : 0;
      5: return (idx >= R-8 || idx < 3) ? (((idx+ch)&1) ? -8 : 7) : 0;
      default: return gen_sample_x(idx, ch, 0, BOUND); // exact common_timing vector
    endcase
  endfunction

  function automatic int signed pick_h(input int idx, input int ch, input int nh_v, input int pat);
    if (idx >= nh_v) return 0;
    case (pat)
      0: return ((idx * 7 + ch * 11 + 5) % 16) - 8;
      1: return 7;
      2: return -8;
      3: return (idx & 1) ? 7 : -8;
      4: return (idx == 0) ? (ch + 1) : 0;
      5: return (idx < 4 || idx >= R-8) ? (((idx+ch)&1) ? 7 : -8) : 0;
      default: return gen_sample_h(idx, ch, 0, nh_v, BOUND); // exact common_timing vector
    endcase
  endfunction

  longint unsigned t_tile_start, t_tile_done, t_done;
  bit seen_tile_start, seen_tile_done, seen_done, monitor_arm;

  always @(posedge clk) begin
    #1ps;
    if (monitor_arm) begin
      if (!seen_tile_start && u_dut.tile_start) begin
        seen_tile_start <= 1'b1;
        t_tile_start <= cyc;
      end
      if (!seen_tile_done && seen_tile_start && u_dut.tile_done) begin
        seen_tile_done <= 1'b1;
        t_tile_done <= cyc;
      end
      if (!seen_done && done) begin
        seen_done <= 1'b1;
        t_done <= cyc;
      end
    end
  end

  int signed x_int [0:3][0:R-1];
  int signed h_int [0:3][0:R-1];
  int signed expected [0:N-1];
  int signed y_buf [0:N-1];
  longint unsigned t_out_first, t_out_last, out_beats;

  always @(posedge clk) begin
    #1ps;
    if (!rst && y_read_valid) begin
      if (out_beats == 0) t_out_first = cyc;
      t_out_last = cyc;
      y_buf[out_beats] = y_read_data;
      out_beats++;
    end
  end

  initial begin
    longint unsigned t_in_first, t_in_last, in_beats, t_start_accept;
    int fd;
    start = 1'b0;
    cfg_nh = DUT_NH[8:0];
    cfg_cin = DUT_CIN[2:0];
    preload_valid = 1'b0;
    preload_is_h = 1'b0;
    preload_cin = '0;
    preload_idx = '0;
    preload_data = '0;
    y_read_en = 1'b0;
    y_read_idx = '0;
    monitor_arm = 1'b0;
    seen_tile_start = 1'b0;
    seen_tile_done = 1'b0;
    seen_done = 1'b0;
    in_beats = 0;
    out_beats = 0;

    for (int i = 0; i < N; i++) expected[i] = 0;
    for (int ch = 0; ch < DUT_CIN; ch++) begin
      for (int i = 0; i < R; i++) begin
        x_int[ch][i] = pick_x(i, ch, DUT_PATTERN);
        h_int[ch][i] = pick_h(i, ch, DUT_NH, DUT_PATTERN);
      end
      for (int i = 0; i < R; i++)
        for (int j = 0; j < DUT_NH; j++)
          expected[i + j] += x_int[ch][i] * h_int[ch][j];
    end

    repeat (8) @(posedge clk);
    @(negedge clk);
    rst = 1'b0;
    repeat (4) @(posedge clk);

    for (int ch = 0; ch < DUT_CIN; ch++) begin
      for (int i = 0; i < R; i++) begin
        @(negedge clk);
        preload_valid = 1'b1;
        preload_is_h  = 1'b0;
        preload_cin   = ch[1:0];
        preload_idx   = i[8:0];
        preload_data  = 19'(x_int[ch][i]);
        @(posedge clk);
        #1ps;
        if (in_beats == 0) t_in_first = cyc;
        t_in_last = cyc;
        in_beats++;
      end
    end
    for (int ch = 0; ch < DUT_CIN; ch++) begin
      for (int j = 0; j < R; j++) begin
        @(negedge clk);
        preload_valid = 1'b1;
        preload_is_h  = 1'b1;
        preload_cin   = ch[1:0];
        preload_idx   = j[8:0];
        preload_data  = 19'(h_int[ch][j]);
        @(posedge clk);
        #1ps;
        t_in_last = cyc;
        in_beats++;
      end
    end

    monitor_arm = 1'b1;
    @(negedge clk);
    preload_valid = 1'b0;
    start = 1'b1;
    @(posedge clk);
    #1ps;
    t_start_accept = cyc;
    @(negedge clk);
    start = 1'b0;

    while (!done) begin
      @(posedge clk);
      #1ps;
    end
    if (cfg_error) $fatal(1, "Folded 1x16 cfg_error");

    for (int k = 0; k < N; k++) begin
      @(negedge clk);
      y_read_en  = 1'b1;
      y_read_idx = k[9:0];
      @(posedge clk);
      #1ps;
    end
    @(negedge clk);
    y_read_en = 1'b0;

    while (out_beats < N) begin
      @(posedge clk);
      #1ps;
    end

    for (int k = 0; k < N; k++) begin
      if (y_buf[k] !== expected[k]) begin
        $fatal(1, "Folded 1x16 mismatch k=%0d got=%0d exp=%0d", k, y_buf[k], expected[k]);
      end
    end

    fd = $fopen("output_dump.csv", "w");
    $fdisplay(fd, "cout,index,y");
    for (int k = 0; k < N; k++) $fdisplay(fd, "0,%0d,%0d", k, y_buf[k]);
    $fclose(fd);

    $display("TIMING_LOG dut=FOLDED_1X32 prec=4 cin=%0d cout=1 nh=%0d pat=%0d | in_first=%0d in_last=%0d in_beats=%0d | start_accept=%0d tile_start=%0d tile_done=%0d done=%0d | dut_counter=%0d start_to_done=%0d delta_vs_counter=%0d | out_first=%0d out_last=%0d out_beats=%0d | span_full_tx=%0d",
      DUT_CIN, DUT_NH, DUT_PATTERN,
      t_in_first, t_in_last, in_beats,
      t_start_accept, t_tile_start, t_tile_done, t_done,
      compute_cycles, (t_done - t_start_accept), (int'(t_done - t_start_accept) - int'(compute_cycles)),
      t_out_first, t_out_last, out_beats,
      (t_out_last - t_in_first + 1));
    $display("FOLDED_1X32_TB_PASS");
    $finish;
  end
endmodule
