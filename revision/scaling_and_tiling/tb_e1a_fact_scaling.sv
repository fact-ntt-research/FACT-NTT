`timescale 1ns/1ps

module tb_e1a_fact_scaling #(
  parameter int unsigned DUT_PRECISION = 4,
  parameter int unsigned DUT_CIN       = 2,
  parameter int unsigned DUT_COUT      = 2,
  parameter int unsigned DUT_NH        = 511,
  parameter int unsigned DUT_TASK_MODE = 0  // 0: multichannel tiled (1..16 x 1..16); 1: 700-tap partitioned filter (511+189)
);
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

  // Deterministic full-range signed sample generators (covers negative, positive, and extremes)
  function automatic int signed gen_x_sample(input int idx, input int ch, input int bound);
    int v;
    if (idx == 0) return -bound;
    if (idx == 1) return bound - 1;
    v = ((idx * 37 + ch * 101 + 19) % (2 * bound)) - bound;
    return v;
  endfunction

  function automatic int signed gen_h_sample(input int idx, input int ci, input int co, input int nh, input int bound);
    int v;
    if (idx >= nh) return 0;
    if (idx == 0) return -bound;
    if (idx == nh - 1) return bound - 1;
    v = ((idx * 53 + ci * 73 + co * 131 + 29) % (2 * bound)) - bound;
    return v;
  endfunction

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

  logic probe_internal_start;
  logic probe_sticky_done;

  generate
    if (DUT_PRECISION == 4) begin : g_probe_p4
      assign probe_internal_start = u_dut.g_int4.u_precision_core.start_pulse_q;
      assign probe_sticky_done    = u_dut.g_int4.u_precision_core.done_sticky_q;
    end else begin : g_probe_p8
      assign probe_internal_start = u_dut.g_int8.u_precision_core.start_pulse_q;
      assign probe_sticky_done    = u_dut.g_int8.u_precision_core.done_sticky_q;
    end
  endgenerate

  longint unsigned t_sticky_done;
  bit seen_int_start, seen_sticky_done, monitor_arm;

  always @(posedge clk) begin
    #1ps;
    if (monitor_arm) begin
      if (!seen_int_start && probe_internal_start) seen_int_start <= 1'b1;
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
      @(posedge clk);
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
      @(posedge clk);
    end
  endtask

  // Buffers for up to 16x16 multichannel & 700-tap long filter
  int signed x_mem [0:15][0:R-1];
  int signed h_mem [0:15][0:15][0:R-1];
  int signed y_tile_buf [0:3][0:N-1];
  longint signed y_accum [0:15][0:N-1];

  // Long filter buffers (Nh = 700 = 511 + 189)
  int signed h_long [0:699];
  int signed y_seg0 [0:N-1];
  int signed y_seg1 [0:N-1];

  task automatic run_tile(
    input int ci_base,
    input int ci_cnt,
    input int co_base,
    input int co_cnt,
    input int nh_val,
    input bit use_long_seg,
    input int long_seg_offset,
    output longint unsigned t_in_first,
    output longint unsigned t_in_last,
    output longint unsigned t_start_req,
    output longint unsigned t_done_sticky,
    output longint unsigned t_out_first,
    output longint unsigned t_out_last,
    output longint unsigned in_beats,
    output longint unsigned out_beats,
    output logic [31:0] reg_core,
    output logic [31:0] reg_wall
  );
    longint unsigned t_dummy;
    begin
      monitor_arm = 1'b0;
      seen_int_start = 1'b0;
      seen_sticky_done = 1'b0;
      t_in_first = 0; t_in_last = 0; in_beats = 0;
      t_out_first = 0; t_out_last = 0; out_beats = 0;

      // Clear sticky & configure tile
      axi_write(REG_CTRL, 32'h2, t_dummy);
      axi_write(REG_CFG_NH, nh_val, t_dummy);
      axi_write(REG_CFG_CIN, ci_cnt, t_dummy);
      axi_write(REG_CFG_COUT, co_cnt, t_dummy);

      // Stream X tile
      for (int ch = 0; ch < ci_cnt; ch++) begin
        for (int i = 0; i < R; i++) begin
          @(negedge clk);
          preload_valid = 1'b1;
          preload_is_h  = 1'b0;
          preload_cin   = ch[1:0];
          preload_cout  = 2'd0;
          preload_idx   = i[8:0];
          preload_data  = 19'(x_mem[ci_base + ch][i]);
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

      // Stream H tile
      for (int co = 0; co < co_cnt; co++) begin
        for (int ch = 0; ch < ci_cnt; ch++) begin
          for (int j = 0; j < R; j++) begin
            int signed hv;
            if (use_long_seg) begin
              hv = (j < nh_val) ? h_long[long_seg_offset + j] : 0;
            end else begin
              hv = h_mem[co_base + co][ci_base + ch][j];
            end
            @(negedge clk);
            preload_valid = 1'b1;
            preload_is_h  = 1'b1;
            preload_cin   = ch[1:0];
            preload_cout  = co[1:0];
            preload_idx   = j[8:0];
            preload_data  = 19'(hv);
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

      // Issue CTRL.START=1 immediately after last preload beat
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

      while (!(seen_int_start && probe_sticky_done)) begin
        @(posedge clk);
        #1ps;
      end
      t_done_sticky = cyc;

      // Stream readout
      for (int co = 0; co < co_cnt; co++) begin
        for (int k = 0; k < N; k++) begin
          @(negedge clk);
          y_read_en   = 1'b1;
          y_read_cout = co[1:0];
          y_read_idx  = k[9:0];
          @(posedge clk);
          #1ps;
          if (!y_read_ready || !y_read_valid) $fatal(1, "FACT y_read_valid missing");
          if (out_beats == 0) t_out_first = cyc;
          t_out_last = cyc;
          out_beats++;
          y_tile_buf[co][k] = y_read_data;
        end
      end
      @(negedge clk);
      y_read_en = 1'b0;

      axi_read(REG_WALL_CYCLES, reg_wall);
      axi_read(REG_CORE_CYCLES, reg_core);
    end
  endtask

  always @(posedge clk) begin
    if (cyc > 5000000) $fatal(1, "E1A_TB_TIMEOUT cyc=%0d", cyc);
  end

  initial begin
    s_axi_awaddr = '0; s_axi_awvalid = 1'b0;
    s_axi_wdata = '0; s_axi_wstrb = '0; s_axi_wvalid = 1'b0;
    s_axi_bready = 1'b1;
    s_axi_araddr = '0; s_axi_arvalid = 1'b0;
    s_axi_rready = 1'b1;
    preload_valid = 1'b0; preload_is_h = 1'b0;
    preload_cin = '0; preload_cout = '0; preload_idx = '0; preload_data = '0;
    y_read_en = 1'b0; y_read_cout = '0; y_read_idx = '0;
    monitor_arm = 1'b0;

    repeat (6) @(posedge clk);
    rst = 1'b0;
    repeat (4) @(posedge clk);

    if (DUT_TASK_MODE == 0) begin
      longint unsigned t_task_in_first = 0;
      longint unsigned t_task_out_last = 0;
      longint unsigned sum_start_to_done = 0;
      longint unsigned sum_tile_full_tx = 0;
      longint unsigned sum_core_cycles = 0;
      longint unsigned sum_wall_cycles = 0;
      longint unsigned sum_in_beats = 0;
      longint unsigned sum_out_beats = 0;
      longint unsigned host_add_ops = 0;
      int num_tiles = 0;
      int mismatches = 0;
      int total_checked = 0;

      // Populate full input & filter tensors
      for (int ci = 0; ci < DUT_CIN; ci++)
        for (int i = 0; i < R; i++)
          x_mem[ci][i] = gen_x_sample(i, ci, BOUND);

      for (int co = 0; co < DUT_COUT; co++) begin
        for (int k = 0; k < N; k++) y_accum[co][k] = 0;
        for (int ci = 0; ci < DUT_CIN; ci++)
          for (int j = 0; j < R; j++)
            h_mem[co][ci][j] = gen_h_sample(j, ci, co, DUT_NH, BOUND);
      end

      // Output-stationary 4x4 tiling
      for (int co_base = 0; co_base < DUT_COUT; co_base += 4) begin
        int co_cnt = ((DUT_COUT - co_base) >= 4) ? 4 : (DUT_COUT - co_base);
        for (int ci_base = 0; ci_base < DUT_CIN; ci_base += 4) begin
          int ci_cnt = ((DUT_CIN - ci_base) >= 4) ? 4 : (DUT_CIN - ci_base);
          longint unsigned tif, til, tsr, tds, tof, tol, ib, ob;
          logic [31:0] rc, rw;

          run_tile(ci_base, ci_cnt, co_base, co_cnt, DUT_NH, 1'b0, 0,
                   tif, til, tsr, tds, tof, tol, ib, ob, rc, rw);

          if (num_tiles == 0) t_task_in_first = tif;
          t_task_out_last = tol;
          sum_start_to_done += (tds - tsr);
          sum_tile_full_tx  += (tol - tif + 1);
          sum_core_cycles   += rc;
          sum_wall_cycles   += rw;
          sum_in_beats      += ib;
          sum_out_beats     += ob;
          num_tiles++;

          for (int co = 0; co < co_cnt; co++) begin
            for (int k = 0; k < N; k++) begin
              if (ci_base == 0) begin
                y_accum[co_base + co][k] = longint'(y_tile_buf[co][k]);
              end else begin
                y_accum[co_base + co][k] += longint'(y_tile_buf[co][k]);
                host_add_ops++;
              end
            end
          end
        end
      end

      // Independent 64-bit golden direct integer multichannel convolution check
      for (int co = 0; co < DUT_COUT; co++) begin
        longint signed gold_vec [0:N-1];
        for (int n = 0; n < N; n++) gold_vec[n] = 0;
        for (int ci = 0; ci < DUT_CIN; ci++) begin
          for (int i = 0; i < R; i++) begin
            longint signed xv = longint'(x_mem[ci][i]);
            if (xv != 0) begin
              for (int k = 0; k < DUT_NH; k++) begin
                gold_vec[i + k] += xv * longint'(h_mem[co][ci][k]);
              end
            end
          end
        end
        for (int n = 0; n < N; n++) begin
          total_checked++;
          if (y_accum[co][n] !== gold_vec[n]) begin
            if (mismatches < 5)
              $display("MISMATCH co=%0d n=%0d got=%0d gold=%0d", co, n, y_accum[co][n], gold_vec[n]);
            mismatches++;
          end
        end
      end

      $display("E1A_SCALING_RESULT prec=%0d cin=%0d cout=%0d nh=%0d tiles=%0d | in_beats=%0d out_beats=%0d | sum_core=%0d sum_wall=%0d sum_start_to_done=%0d sum_tile_full_tx=%0d | task_first_in=%0d task_last_out=%0d task_span_cycles=%0d inter_tile_overhead=%0d | host_add_ops=%0d | checked=%0d mismatches=%0d",
        DUT_PRECISION, DUT_CIN, DUT_COUT, DUT_NH, num_tiles,
        sum_in_beats, sum_out_beats,
        sum_core_cycles, sum_wall_cycles, sum_start_to_done, sum_tile_full_tx,
        t_task_in_first, t_task_out_last, (t_task_out_last - t_task_in_first + 1),
        ((t_task_out_last - t_task_in_first + 1) - sum_tile_full_tx),
        host_add_ops, total_checked, mismatches);

      if (mismatches != 0) $fatal(1, "E1A_SCALING_FAIL mismatches=%0d", mismatches);

    end else begin
      // Mode 1: 700-tap partitioned long filter (511 + 189) on frozen FACT INT4 (1x1)
      localparam int NH_TOTAL = 700;
      localparam int NH_SEG0  = 511;
      localparam int NH_SEG1  = 189;
      localparam int OUT_LEN  = R + NH_TOTAL - 1; // 1211 valid samples
      longint unsigned tif0, til0, tsr0, tds0, tof0, tol0, ib0, ob0;
      longint unsigned tif1, til1, tsr1, tds1, tof1, tol1, ib1, ob1;
      logic [31:0] rc0, rw0, rc1, rw1;
      int mismatches = 0;
      int total_checked = 0;
      longint unsigned host_shift_adds = 0;

      for (int i = 0; i < R; i++) x_mem[0][i] = gen_x_sample(i, 0, BOUND);
      for (int j = 0; j < NH_TOTAL; j++) h_long[j] = gen_h_sample(j, 0, 0, NH_TOTAL, BOUND);

      // Segment 0: h[0..510]
      run_tile(0, 1, 0, 1, NH_SEG0, 1'b1, 0,
               tif0, til0, tsr0, tds0, tof0, tol0, ib0, ob0, rc0, rw0);
      for (int k = 0; k < N; k++) y_seg0[k] = y_tile_buf[0][k];

      // Segment 1: h[511..699]
      run_tile(0, 1, 0, 1, NH_SEG1, 1'b1, NH_SEG0,
               tif1, til1, tsr1, tds1, tof1, tol1, ib1, ob1, rc1, rw1);
      for (int k = 0; k < N; k++) y_seg1[k] = y_tile_buf[0][k];

      // Shift-add stitch and verify against 64-bit golden direct integer convolution
      for (int n = 0; n < (N + NH_SEG0); n++) begin
        longint signed got = 0;
        longint signed gold = 0;
        if (n < N) got += longint'(y_seg0[n]);
        if (n >= NH_SEG0 && (n - NH_SEG0) < N) begin
          got += longint'(y_seg1[n - NH_SEG0]);
          if (n < N) host_shift_adds++;
        end
        for (int k = 0; k < NH_TOTAL; k++) begin
          if ((n - k) >= 0 && (n - k) < R) begin
            gold += longint'(x_mem[0][n - k]) * longint'(h_long[k]);
          end
        end
        total_checked++;
        if (got !== gold) begin
          if (mismatches < 5)
            $display("LONGFILTER_MISMATCH n=%0d got=%0d gold=%0d", n, got, gold);
          mismatches++;
        end
      end

      $display("E1A_LONGFILTER_RESULT prec=%0d nh_total=%0d seg0=%0d seg1=%0d out_valid=%0d | seg0_s2d=%0d seg0_full=%0d | seg1_s2d=%0d seg1_full=%0d | sum_s2d=%0d sum_full=%0d task_span=%0d host_shift_adds=%0d | checked=%0d mismatches=%0d",
        DUT_PRECISION, NH_TOTAL, NH_SEG0, NH_SEG1, OUT_LEN,
        (tds0 - tsr0), (tol0 - tif0 + 1),
        (tds1 - tsr1), (tol1 - tif1 + 1),
        ((tds0 - tsr0) + (tds1 - tsr1)),
        ((tol0 - tif0 + 1) + (tol1 - tif1 + 1)),
        (tol1 - tif0 + 1), host_shift_adds,
        total_checked, mismatches);

      if (mismatches != 0) $fatal(1, "E1A_LONGFILTER_FAIL mismatches=%0d", mismatches);
    end

    $finish;
  end
endmodule
