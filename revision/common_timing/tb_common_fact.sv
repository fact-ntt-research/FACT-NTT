`timescale 1ns/1ps

module tb_common_fact #(
  parameter int unsigned DUT_PRECISION = 4,
  parameter int unsigned DUT_CIN       = 1,
  parameter int unsigned DUT_COUT      = 1,
  parameter int unsigned DUT_NH        = 511,
  parameter int unsigned DUT_START_MODE = 0, // 0: immediate AXI start after last preload; 1: 8-cycle settled AXI start
  parameter int unsigned DUT_MODE      = 0   // 0: single task; 1: 4x separate single-input tasks; 2: 2-block H-stationary OLA
);
  `include "common_vectors.svh"

  localparam int R = 512;
  localparam int N = 1024;
  localparam int LANES = 16;
  localparam int BOUND = (DUT_PRECISION == 4) ? 8 : 128;

  localparam logic [7:0] REG_CTRL        = 8'h00;
  localparam logic [7:0] REG_STATUS      = 8'h04;
  localparam logic [7:0] REG_CFG_NH      = 8'h08;
  localparam logic [7:0] REG_CFG_CIN     = 8'h0c;
  localparam logic [7:0] REG_CFG_COUT    = 8'h10;
  localparam logic [7:0] REG_WALL_CYCLES = 8'h14;
  localparam logic [7:0] REG_CORE_CYCLES = 8'h18;
  localparam logic [7:0] REG_PRELOAD_EST = 8'h1c;
  localparam logic [7:0] REG_READOUT_EST = 8'h20;

  logic clk = 1'b0;
  logic rst = 1'b1;
  always #2 clk = ~clk;

  longint unsigned cyc = 0;
  always @(posedge clk) begin
    if (rst) cyc <= 0;
    else cyc <= cyc + 1;
  end

  logic [7:0]         s_axi_awaddr;
  logic               s_axi_awvalid;
  logic               s_axi_awready;
  logic [31:0]        s_axi_wdata;
  logic [3:0]         s_axi_wstrb;
  logic               s_axi_wvalid;
  logic               s_axi_wready;
  logic [1:0]         s_axi_bresp;
  logic               s_axi_bvalid;
  logic               s_axi_bready;
  logic [7:0]         s_axi_araddr;
  logic               s_axi_arvalid;
  logic               s_axi_arready;
  logic [31:0]        s_axi_rdata;
  logic [1:0]         s_axi_rresp;
  logic               s_axi_rvalid;
  logic               s_axi_rready;

  logic               preload_valid;
  logic               preload_is_h;
  logic [1:0]         preload_cin;
  logic [1:0]         preload_cout;
  logic [8:0]         preload_idx;
  logic signed [18:0] preload_data;
  logic               preload_ready;

  logic               y_read_en;
  logic [1:0]         y_read_cout;
  logic [9:0]         y_read_idx;
  logic               y_read_valid;
  logic signed [31:0] y_read_data;
  logic               y_read_ready;

  ntt46_fact_lean_ip_unified_axi_lite_core #(
    .PRECISION(DUT_PRECISION),
    .R(R),
    .LANES(LANES),
    .CIN_MAX(4),
    .COUT_MAX(4)
  ) u_dut (.*);

  // Non-invasive internal probes for edge auditing
  logic probe_write_fire;
  logic probe_internal_start;
  logic probe_internal_done;
  logic probe_sticky_done;

  generate
    if (DUT_PRECISION == 4) begin : g_probe_p4
      assign probe_write_fire     = u_dut.g_int4.u_precision_core.write_fire_c;
      assign probe_internal_start = u_dut.g_int4.u_precision_core.start_pulse_q;
      assign probe_internal_done  = u_dut.g_int4.u_precision_core.core_done;
      assign probe_sticky_done    = u_dut.g_int4.u_precision_core.done_sticky_q;
    end else begin : g_probe_p8
      assign probe_write_fire     = u_dut.g_int8.u_precision_core.write_fire_c;
      assign probe_internal_start = u_dut.g_int8.u_precision_core.start_pulse_q;
      assign probe_internal_done  = u_dut.g_int8.u_precision_core.core_done;
      assign probe_sticky_done    = u_dut.g_int8.u_precision_core.done_sticky_q;
    end
  endgenerate

  longint unsigned t_axi_commit, t_int_start, t_int_done, t_sticky_done;
  bit seen_axi_commit, seen_int_start, seen_int_done, seen_sticky_done;
  bit monitor_arm;

  always @(posedge clk) begin
    bit wf_pre;
    wf_pre = probe_write_fire;
    #1ps;
    if (monitor_arm) begin
      if (!seen_axi_commit && wf_pre) begin
        seen_axi_commit <= 1'b1;
        t_axi_commit <= cyc;
      end
      if (!seen_int_start && probe_internal_start) begin
        seen_int_start <= 1'b1;
        t_int_start <= cyc;
      end
      if (!seen_int_done && seen_int_start && probe_internal_done) begin
        seen_int_done <= 1'b1;
        t_int_done <= cyc;
      end
      if (!seen_sticky_done && seen_int_start && probe_sticky_done) begin
        seen_sticky_done <= 1'b1;
        t_sticky_done <= cyc;
      end
    end
  end

  task automatic axi_write(input logic [7:0] addr, input logic [31:0] data, output longint unsigned t_req_accept);
    begin
      @(negedge clk);
      s_axi_awaddr  = addr;
      s_axi_wdata   = data;
      s_axi_wstrb   = 4'hF;
      s_axi_awvalid = 1'b1;
      s_axi_wvalid  = 1'b1;
      do @(posedge clk); while (!(s_axi_awready && s_axi_wready));
      #1ps;
      t_req_accept = cyc;
      @(negedge clk);
      s_axi_awvalid = 1'b0;
      s_axi_wvalid  = 1'b0;
      do @(posedge clk); while (!s_axi_bvalid);
      @(posedge clk); // let bvalid && bready clear bvalid cleanly
    end
  endtask

  task automatic axi_read(input logic [7:0] addr, output logic [31:0] rdata);
    begin
      @(negedge clk);
      s_axi_araddr  = addr;
      s_axi_arvalid = 1'b1;
      do @(posedge clk); while (!s_axi_arready);
      @(negedge clk);
      s_axi_arvalid = 1'b0;
      do @(posedge clk); while (!s_axi_rvalid);
      rdata = s_axi_rdata;
      @(posedge clk); // let rvalid && rready clear rvalid cleanly
    end
  endtask

  int signed y_buf [0:1][0:3][0:N-1];

  task automatic run_one_pass(
    input int pass_id,
    input int cfg_cin_val,
    input int cfg_cout_val,
    input int src_ch_offset,
    input int block_id,
    input bit load_h_flag
  );
    longint unsigned t_dummy;
    longint unsigned t_cfg_first, t_cfg_last;
    longint unsigned t_in_first, t_in_last, in_beats;
    longint unsigned t_start_req;
    longint unsigned t_out_first, t_out_last, out_beats;
    logic [31:0] reg_wall, reg_core, reg_pre_est, reg_rd_est;
    begin
      monitor_arm = 1'b0;
      seen_axi_commit = 1'b0;
      seen_int_start = 1'b0;
      seen_int_done = 1'b0;
      seen_sticky_done = 1'b0;
      t_in_first = 0;
      t_in_last = 0;
      in_beats = 0;
      t_out_first = 0;
      t_out_last = 0;
      out_beats = 0;

      // Clear sticky status & configure
      axi_write(REG_CTRL, 32'h2, t_cfg_first);
      axi_write(REG_CFG_NH, DUT_NH, t_dummy);
      axi_write(REG_CFG_CIN, cfg_cin_val, t_dummy);
      axi_write(REG_CFG_COUT, cfg_cout_val, t_cfg_last);

      // Stream X (and H if load_h_flag) at 1 beat/cycle
      for (int ch = 0; ch < cfg_cin_val; ch++) begin
        for (int i = 0; i < R; i++) begin
          @(negedge clk);
          preload_valid = 1'b1;
          preload_is_h  = 1'b0;
          preload_cin   = ch[1:0];
          preload_cout  = 2'd0;
          preload_idx   = i[8:0];
          preload_data  = 19'(gen_sample_x(i, ch + src_ch_offset, block_id, BOUND));
          while (1) begin
            @(posedge clk);
            #1ps;
            if (preload_valid && preload_ready) begin
              if (in_beats == 0) t_in_first = cyc;
              t_in_last = cyc;
              in_beats++;
              break;
            end
          end
        end
      end

      if (load_h_flag) begin
        for (int co = 0; co < cfg_cout_val; co++) begin
          for (int ch = 0; ch < cfg_cin_val; ch++) begin
            for (int j = 0; j < R; j++) begin
              @(negedge clk);
              preload_valid = 1'b1;
              preload_is_h  = 1'b1;
              preload_cin   = ch[1:0];
              preload_cout  = co[1:0];
              preload_idx   = j[8:0];
              preload_data  = 19'(gen_sample_h(j, ch + src_ch_offset, co, DUT_NH, BOUND));
              while (1) begin
                @(posedge clk);
                #1ps;
                if (preload_valid && preload_ready) begin
                  if (in_beats == 0) t_in_first = cyc;
                  t_in_last = cyc;
                  in_beats++;
                  break;
                end
              end
            end
          end
        end
      end

      if (DUT_START_MODE == 1) begin
        @(negedge clk);
        preload_valid = 1'b0;
        repeat (8) @(posedge clk);
      end

      // Arm edge monitor and issue CTRL.START=1 immediately on next cycle after last preload beat
      monitor_arm = 1'b1;
      @(negedge clk);
      preload_valid = 1'b0;
      s_axi_awaddr  = REG_CTRL;
      s_axi_awvalid = 1'b1;
      s_axi_wdata   = 32'h1;
      s_axi_wstrb   = 4'hF;
      s_axi_wvalid  = 1'b1;
      @(posedge clk);
      if (!(s_axi_awready && s_axi_wready)) $fatal(1, "Expected immediate AXI AW/W ready on start");
      #1ps;
      t_start_req = cyc;
      @(negedge clk);
      s_axi_awvalid = 1'b0;
      s_axi_wvalid  = 1'b0;
      do @(posedge clk); while (!s_axi_bvalid);
      @(posedge clk);

      // Wait directly on DUT sticky_done (y_read_ready enabled) with zero TB bubble
      while (!(seen_int_start && probe_sticky_done)) begin
        @(posedge clk);
        #1ps;
      end

      // Stream readout continuously at 1 request/cycle starting on the next cycle
      for (int co = 0; co < cfg_cout_val; co++) begin
        for (int k = 0; k < N; k++) begin
          @(negedge clk);
          y_read_en   = 1'b1;
          y_read_cout = co[1:0];
          y_read_idx  = k[9:0];
          @(posedge clk);
          #1ps;
          if (!y_read_ready || !y_read_valid) begin
            $fatal(1, "FACT y_read_valid missing at co=%0d k=%0d", co, k);
          end
          if (out_beats == 0) t_out_first = cyc;
          t_out_last = cyc;
          out_beats++;
          y_buf[pass_id % 2][co][k] = y_read_data;
        end
      end
      @(negedge clk);
      y_read_en = 1'b0;

      // Read archived internal counters via AXI-Lite after readout completes
      axi_read(REG_WALL_CYCLES, reg_wall);
      axi_read(REG_CORE_CYCLES, reg_core);
      axi_read(REG_PRELOAD_EST, reg_pre_est);
      axi_read(REG_READOUT_EST, reg_rd_est);

      $display("TIMING_LOG dut=FACT prec=%0d mode=%0d start_mode=%0d pass=%0d cin=%0d cout=%0d nh=%0d load_h=%0d | in_first=%0d in_last=%0d in_beats=%0d | axi_start_req=%0d axi_commit=%0d int_start=%0d int_done=%0d sticky_done=%0d | reg_core=%0d reg_wall=%0d | out_first=%0d out_last=%0d out_beats=%0d | span_axi_to_sticky=%0d span_int_start_to_done=%0d span_full_tx=%0d",
        DUT_PRECISION, DUT_MODE, DUT_START_MODE, pass_id, cfg_cin_val, cfg_cout_val, DUT_NH, load_h_flag,
        t_in_first, t_in_last, in_beats,
        t_start_req, t_axi_commit, t_int_start, t_int_done, t_sticky_done,
        reg_core, reg_wall,
        t_out_first, t_out_last, out_beats,
        (t_sticky_done - t_start_req),
        (t_int_done - t_int_start),
        (t_out_last - t_in_first + 1));
    end
  endtask

  always @(posedge clk) begin
    if (cyc > 2000000) $fatal(1, "FACT_TB_TIMEOUT cyc=%0d", cyc);
  end

  initial begin
    int fd;
    s_axi_awaddr = '0; s_axi_awvalid = 1'b0;
    s_axi_wdata = '0;  s_axi_wstrb = '0; s_axi_wvalid = 1'b0;
    s_axi_bready = 1'b1;
    s_axi_araddr = '0; s_axi_arvalid = 1'b0; s_axi_rready = 1'b1;
    preload_valid = 1'b0; preload_is_h = 1'b0;
    preload_cin = '0; preload_cout = '0; preload_idx = '0; preload_data = '0;
    y_read_en = 1'b0; y_read_cout = '0; y_read_idx = '0;
    monitor_arm = 1'b0;

    repeat (8) @(posedge clk);
    @(negedge clk);
    rst = 1'b0;
    repeat (4) @(posedge clk);

    if (DUT_MODE == 0) begin
      run_one_pass(0, DUT_CIN, DUT_COUT, 0, 0, 1'b1);
      fd = $fopen("output_dump.csv", "w");
      $fdisplay(fd, "cout,index,y");
      for (int co = 0; co < DUT_COUT; co++)
        for (int k = 0; k < N; k++)
          $fdisplay(fd, "%0d,%0d,%0d", co, k, y_buf[0][co][k]);
      $fclose(fd);
    end else if (DUT_MODE == 1) begin
      // 4x separate single-input invocations (returning 4 partial 1024-item vectors)
      int signed sum_y [0:N-1];
      for (int k = 0; k < N; k++) sum_y[k] = 0;
      for (int ch = 0; ch < 4; ch++) begin
        run_one_pass(ch, 1, 1, ch, 0, 1'b1);
        for (int k = 0; k < N; k++) sum_y[k] += y_buf[ch % 2][0][k];
      end
      fd = $fopen("output_dump.csv", "w");
      $fdisplay(fd, "cout,index,y");
      for (int k = 0; k < N; k++) $fdisplay(fd, "0,%0d,%0d", k, sum_y[k]);
      $fclose(fd);
    end else if (DUT_MODE == 2) begin
      // 2-block adjacent H-stationary OLA: Block 0 loads H+X0; Block 1 skips H, loads X1 only!
      run_one_pass(0, DUT_CIN, DUT_COUT, 0, 0, 1'b1);
      run_one_pass(1, DUT_CIN, DUT_COUT, 0, 1, 1'b0);
      fd = $fopen("ola_two_blocks_dump.csv", "w");
      $fdisplay(fd, "block,cout,index,y");
      for (int blk = 0; blk < 2; blk++)
        for (int co = 0; co < DUT_COUT; co++)
          for (int k = 0; k < N; k++)
            $fdisplay(fd, "%0d,%0d,%0d,%0d", blk, co, k, y_buf[blk][co][k]);
      $fclose(fd);
    end

    $display("COMMON_FACT_TB_PASS");
    $finish;
  end
endmodule
