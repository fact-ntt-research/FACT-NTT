`timescale 1ns/1ps
module tb_fact_serial_82pin;
  logic clk = 1'b0, rst = 1'b1;
  always #2.0625 clk = ~clk;

  logic task_start = 1'b0;
  logic [8:0] cfg_nh = 9'd511;
  logic [4:0] cfg_cin = 5'd1, cfg_cout = 5'd1;
  logic tile_req_valid;
  logic [4:0] tile_ci_base, tile_co_base;
  logic [2:0] tile_ci_cnt, tile_co_cnt;
  logic x_valid = 1'b0, x_ready;
  logic [3:0] x_data = '0;
  logic y_valid, y_ready = 1'b1;
  logic [31:0] y_data;
  logic task_busy, task_done, cfg_error;

  fact_serial_82pin dut (.*);

  function automatic logic signed [3:0] gen_x(input int ch, input int idx);
    int v = (((ch * 17) + (idx * 5) + 3) % 15) - 7;
    return v[3:0];
  endfunction

  function automatic logic signed [3:0] gen_h(input int co, input int ci, input int idx);
    int v;
    if (idx >= 511) return 4'sd0;
    v = (((co * 13) + (ci * 7) + (idx * 3) + 5) % 15) - 7;
    return v[3:0];
  endfunction

  int golden_y [0:15][0:1023];

  task automatic run_case(input int cin_v, input int cout_v);
    int mismatches = 0;
    int rx_total = 0;
    int cyc = 0;
    int cur_ci_base = -1, cur_co_base = -1, cur_ci_cnt = 0, cur_co_cnt = 0;
    int is_h = 0, ch_i = 0, ch_o = 0, samp = 0;
    bit feed_active = 1'b0;
    int out_grp_base = 0, out_grp_cnt = 0, out_in_grp = 0;

    // Compute exact golden linear convolution
    for (int co = 0; co < cout_v; co++) begin
      for (int n = 0; n < 1024; n++) begin
        longint acc = 0;
        for (int ci = 0; ci < cin_v; ci++) begin
          for (int k = 0; k < 511; k++) begin
            int xi = n - k;
            if (xi >= 0 && xi < 512)
              acc += longint'(gen_x(ci, xi)) * longint'(gen_h(co, ci, k));
          end
        end
        golden_y[co][n] = int'(acc);
      end
    end

    rst = 1'b1;
    task_start = 1'b0;
    x_valid = 1'b0;
    cfg_cin = cin_v[4:0];
    cfg_cout = cout_v[4:0];
    cfg_nh = 9'd511;
    repeat (5) @(posedge clk);
    rst = 1'b0;
    repeat (2) @(posedge clk);

    @(negedge clk); task_start = 1'b1;
    @(posedge clk); @(negedge clk); task_start = 1'b0;

    while (!task_done && cyc < 500000) begin
      // Detect new tile request
      if (tile_req_valid && (!feed_active && ((int'(tile_ci_base) != cur_ci_base) || (int'(tile_co_base) != cur_co_base)))) begin
        cur_ci_base = int'(tile_ci_base);
        cur_co_base = int'(tile_co_base);
        cur_ci_cnt  = int'(tile_ci_cnt);
        cur_co_cnt  = int'(tile_co_cnt);
        is_h = 0; ch_i = 0; ch_o = 0; samp = 0;
        feed_active = 1'b1;
      end

      @(negedge clk);
      if (feed_active) begin
        x_valid = 1'b1;
        if (!is_h) x_data = gen_x(cur_ci_base + ch_i, samp);
        else       x_data = gen_h(cur_co_base + ch_o, cur_ci_base + ch_i, samp);
      end else begin
        x_valid = 1'b0;
        x_data  = '0;
      end

      @(posedge clk);
      cyc++;

      if (x_valid && x_ready) begin
        if (samp == 511) begin
          samp = 0;
          if (ch_i + 1 == cur_ci_cnt) begin
            ch_i = 0;
            if (!is_h) begin
              is_h = 1;
            end else begin
              if (ch_o + 1 == cur_co_cnt) begin
                feed_active = 1'b0;
              end else begin
                ch_o++;
              end
            end
          end else begin
            ch_i++;
          end
        end else begin
          samp++;
        end
      end

      if (y_valid && y_ready) begin
        int co_local = out_in_grp / 1024;
        int n_idx    = out_in_grp % 1024;
        int co_abs   = out_grp_base + co_local;
        if (int'($signed(y_data)) !== golden_y[co_abs][n_idx]) begin
          if (mismatches < 5)
            $display("MISMATCH cin=%0d cout=%0d co=%0d n=%0d got=%0d exp=%0d",
                     cin_v, cout_v, co_abs, n_idx, $signed(y_data), golden_y[co_abs][n_idx]);
          mismatches++;
        end
        rx_total++;
        out_in_grp++;
        if (out_in_grp == ( (cout_v - out_grp_base >= 4 ? 4 : (cout_v - out_grp_base)) * 1024 )) begin
          out_grp_base += 4;
          out_in_grp = 0;
        end
      end
    end

    if (mismatches != 0 || rx_total != cout_v * 1024 || cfg_error) begin
      $display("WIDE_TILED_SERIAL_FAIL cin=%0d cout=%0d rx=%0d/%0d mismatches=%0d cfg_err=%0b cyc=%0d",
               cin_v, cout_v, rx_total, cout_v*1024, mismatches, cfg_error, cyc);
      $fatal(1);
    end else begin
      $display("WIDE_TILED_SERIAL_PASS cin=%0d cout=%0d rx=%0d mismatches=0 cyc=%0d",
               cin_v, cout_v, rx_total, cyc);
    end
  endtask

  initial begin
    run_case(1, 1);
    run_case(4, 4);
    run_case(8, 8);
    $display("ALL_WIDE_TILED_SERIAL_TESTS_PASS");
    $finish;
  end
endmodule
