`timescale 1ns/1ps

module tb_common_compact_zp #(
  parameter int unsigned DUT_PRECISION = 4,
  parameter int unsigned DUT_CIN       = 1,
  parameter int unsigned DUT_COUT      = 1,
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

  logic               preload_valid;
  logic               preload_is_h;
  logic [1:0]         preload_cin;
  logic [1:0]         preload_cout;
  logic [8:0]         preload_idx;
  logic signed [7:0]  preload_data;
  logic               start;
  logic [8:0]         cfg_nh;
  logic [2:0]         cfg_cin;
  logic [2:0]         cfg_cout;
  logic               busy;
  logic               done;
  logic               cfg_error;
  logic [31:0]        compute_cycles;
  logic               y_read_en;
  logic [1:0]         y_read_cout;
  logic [9:0]         y_read_idx;
  logic               y_read_valid;
  logic signed [31:0] y_read_data;

  ntt46_zero_pad_radix2_unified_baseline #(
    .N(N),
    .PRECISION(DUT_PRECISION)
  ) u_dut (.*);

  int signed y_buf [0:3][0:N-1];
  longint unsigned t_out_first, t_out_last, out_beats;

  always @(posedge clk) begin
    #1ps;
    if (!rst && y_read_valid) begin
      int co_i, k_i;
      if (out_beats == 0) t_out_first = cyc;
      t_out_last = cyc;
      co_i = int'(out_beats) / N;
      k_i  = int'(out_beats) % N;
      y_buf[co_i][k_i] = y_read_data;
      out_beats++;
    end
  end

  initial begin
    longint unsigned t_in_first, t_in_last, in_beats, t_start_accept, t_done;
    int fd;
    preload_valid = 1'b0; preload_is_h = 1'b0;
    preload_cin = '0; preload_cout = '0; preload_idx = '0; preload_data = '0;
    start = 1'b0;
    cfg_nh = DUT_NH[8:0];
    cfg_cin = DUT_CIN[2:0];
    cfg_cout = DUT_COUT[2:0];
    y_read_en = 1'b0; y_read_cout = '0; y_read_idx = '0;
    in_beats = 0; out_beats = 0;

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
        preload_cout  = 2'd0;
        preload_idx   = i[8:0];
        preload_data  = 8'(gen_sample_x(i, ch, 0, BOUND));
        @(posedge clk);
        #1ps;
        if (in_beats == 0) t_in_first = cyc;
        t_in_last = cyc;
        in_beats++;
      end
    end
    for (int co = 0; co < DUT_COUT; co++) begin
      for (int ch = 0; ch < DUT_CIN; ch++) begin
        for (int j = 0; j < R; j++) begin
          @(negedge clk);
          preload_valid = 1'b1;
          preload_is_h  = 1'b1;
          preload_cin   = ch[1:0];
          preload_cout  = co[1:0];
          preload_idx   = j[8:0];
          preload_data  = 8'(gen_sample_h(j, ch, co, DUT_NH, BOUND));
          @(posedge clk);
          #1ps;
          t_in_last = cyc;
          in_beats++;
        end
      end
    end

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
    t_done = cyc;
    if (cfg_error) $fatal(1, "Compact zero-pad cfg_error");

    for (int co = 0; co < DUT_COUT; co++) begin
      for (int k = 0; k < N; k++) begin
        @(negedge clk);
        y_read_en   = 1'b1;
        y_read_cout = co[1:0];
        y_read_idx  = k[9:0];
        @(posedge clk);
        #1ps;
      end
    end
    @(negedge clk);
    y_read_en = 1'b0;

    while (out_beats < (DUT_COUT * N)) begin
      @(posedge clk);
      #1ps;
    end

    fd = $fopen("output_dump.csv", "w");
    $fdisplay(fd, "cout,index,y");
    for (int co = 0; co < DUT_COUT; co++)
      for (int k = 0; k < N; k++)
        $fdisplay(fd, "%0d,%0d,%0d", co, k, y_buf[co][k]);
    $fclose(fd);

    $display("TIMING_LOG dut=COMPACT_ZP prec=%0d cin=%0d cout=%0d nh=%0d | in_first=%0d in_last=%0d in_beats=%0d | start_accept=%0d done=%0d | dut_counter=%0d start_to_done=%0d | out_first=%0d out_last=%0d out_beats=%0d | span_full_tx=%0d",
      DUT_PRECISION, DUT_CIN, DUT_COUT, DUT_NH,
      t_in_first, t_in_last, in_beats,
      t_start_accept, t_done,
      compute_cycles, (t_done - t_start_accept),
      t_out_first, t_out_last, out_beats,
      (t_out_last - t_in_first + 1));
    $display("COMMON_COMPACT_ZP_TB_PASS");
    $finish;
  end
endmodule
