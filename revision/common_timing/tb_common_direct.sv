`timescale 1ns/1ps

module tb_common_direct #(
  parameter int unsigned DUT_PRECISION = 4,
  parameter int unsigned DUT_CIN       = 1,
  parameter int unsigned DUT_NH        = 511
);
  `include "common_vectors.svh"

  localparam int R = 512;
  localparam int N = 1024;
  localparam int BOUND = (DUT_PRECISION == 4) ? 8 : 128;

  logic clk = 1'b0;
  logic rst = 1'b1;
  always #2 clk = ~clk;

  longint unsigned cyc = 0;
  always @(posedge clk) begin
    if (rst) cyc <= 0;
    else cyc <= cyc + 1;
  end

  logic                        load_en;
  logic                        load_is_h;
  logic [1:0]                  load_ch;
  logic [8:0]                  load_idx;
  logic signed [DUT_PRECISION-1:0] load_data;
  logic                        start;
  logic [2:0]                  cfg_cin;
  logic [9:0]                  cfg_nh;
  logic                        busy;
  logic                        done;
  logic [31:0]                 compute_cycles;
  logic                        out_valid;
  logic [9:0]                  out_idx;
  logic signed [31:0]          out_data;

  direct_spatial_parpipe_baseline_top #(
    .NX(R),
    .PAR(4),
    .DATA_W(DUT_PRECISION),
    .ACC_W(32),
    .CIN_MAX(4)
  ) u_dut (.*);

  int signed y_buf [0:N-1];
  longint unsigned t_out_first, t_out_last, out_beats;

  always @(posedge clk) begin
    #1ps;
    if (!rst && out_valid) begin
      if (out_beats == 0) t_out_first = cyc;
      t_out_last = cyc;
      y_buf[out_idx] = out_data;
      out_beats++;
    end
  end

  initial begin
    longint unsigned t_in_first, t_in_last, in_beats, t_start_accept, t_done;
    int fd;
    load_en = 1'b0; load_is_h = 1'b0; load_ch = '0; load_idx = '0; load_data = '0;
    start = 1'b0;
    cfg_cin = DUT_CIN[2:0];
    cfg_nh  = DUT_NH[9:0];
    in_beats = 0; out_beats = 0;

    repeat (8) @(posedge clk);
    @(negedge clk);
    rst = 1'b0;
    repeat (4) @(posedge clk);

    for (int ch = 0; ch < DUT_CIN; ch++) begin
      for (int i = 0; i < R; i++) begin
        @(negedge clk);
        load_en   = 1'b1;
        load_is_h = 1'b0;
        load_ch   = ch[1:0];
        load_idx  = i[8:0];
        load_data = DUT_PRECISION'(gen_sample_x(i, ch, 0, BOUND));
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
        load_en   = 1'b1;
        load_is_h = 1'b1;
        load_ch   = ch[1:0];
        load_idx  = j[8:0];
        load_data = DUT_PRECISION'(gen_sample_h(j, ch, 0, DUT_NH, BOUND));
        @(posedge clk);
        #1ps;
        t_in_last = cyc;
        in_beats++;
      end
    end

    @(negedge clk);
    load_en = 1'b0;
    start   = 1'b1;
    @(posedge clk);
    #1ps;
    t_start_accept = cyc;
    @(negedge clk);
    start = 1'b0;

    while (!done) begin
      @(posedge clk);
      #1ps;
    end
    t_done = cyc;

    if (out_beats != N) $fatal(1, "Direct MAC expected %0d streamed outputs, got %0d", N, out_beats);

    fd = $fopen("output_dump.csv", "w");
    $fdisplay(fd, "cout,index,y");
    for (int k = 0; k < N; k++) $fdisplay(fd, "0,%0d,%0d", k, y_buf[k]);
    $fclose(fd);

    $display("TIMING_LOG dut=DIRECT_MAC prec=%0d cin=%0d cout=1 nh=%0d | in_first=%0d in_last=%0d in_beats=%0d | start_accept=%0d done=%0d | dut_counter=%0d start_to_done=%0d | out_first=%0d out_last=%0d out_beats=%0d post_done_read_cycles=0 | span_full_tx=%0d",
      DUT_PRECISION, DUT_CIN, DUT_NH,
      t_in_first, t_in_last, in_beats,
      t_start_accept, t_done,
      compute_cycles, (t_done - t_start_accept),
      t_out_first, t_out_last, out_beats,
      (t_out_last - t_in_first + 1));
    $display("COMMON_DIRECT_TB_PASS");
    $finish;
  end
endmodule
