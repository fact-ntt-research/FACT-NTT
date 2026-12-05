`timescale 1ns/1ps

module tb_tiling_accum;
  localparam int R = 512;
  localparam int N = 1024;

  function automatic int signed gen_x(input int idx, input int ch);
    int v;
    if (idx == 0) return -8;
    if (idx == 1) return 7;
    v = ((idx * 37 + ch * 101 + 19) % 16) - 8;
    return v;
  endfunction

  function automatic int signed gen_h(input int idx, input int ci, input int co, input int nh);
    int v;
    if (idx >= nh) return 0;
    if (idx == 0) return -8;
    if (idx == nh - 1) return 7;
    v = ((idx * 53 + ci * 73 + co * 131 + 29) % 16) - 8;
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

  logic        task_start;
  logic [8:0]  cfg_nh;
  logic [4:0]  cfg_cin, cfg_cout;
  logic        cfg_r14_sep_mode;

  logic        tile_req_valid;
  logic [4:0]  tile_ci_base, tile_co_base;
  logic [2:0]  tile_ci_cnt, tile_co_cnt;
  logic        tile_loaded;

  logic        preload_valid, preload_is_h;
  logic [1:0]  preload_cin, preload_cout;
  logic [8:0]  preload_idx;
  logic signed [18:0] preload_data;
  logic        preload_ready;

  logic        group_out_ready;
  logic [4:0]  group_co_base;
  logic [2:0]  group_co_cnt;
  logic        group_out_done;

  logic        y_read_en;
  logic [1:0]  y_read_cout;
  logic [9:0]  y_read_idx;
  logic        y_read_valid;
  logic signed [31:0] y_read_data;

  logic        bypass_active, task_busy, task_done, cfg_error;
  logic [31:0] sum_core_cycles, sum_wall_cycles, accum_cycles;

  ntt46_fact_int4_tiling_accum_wrapper #(
    .R(R), .LANES(16), .FACT_AREA_TRIM_CTRL(1'b1)
  ) u_dut (.*);

  int signed x_mem [0:15][0:R-1];
  int signed h_mem [0:15][0:15][0:R-1];
  int signed y_got [0:15][0:N-1];

  task automatic run_task(
    input string name,
    input int cin_v,
    input int cout_v,
    input int nh_v,
    input bit sep_mode
  );
    longint unsigned t_in_first, t_out_last, in_beats, out_beats;
    int tiles_loaded, groups_read, mismatches;
    begin
      t_in_first = 0; t_out_last = 0; in_beats = 0; out_beats = 0;
      tiles_loaded = 0; groups_read = 0;

      for (int ci = 0; ci < cin_v; ci++)
        for (int i = 0; i < R; i++)
          x_mem[ci][i] = gen_x(i, ci);
      for (int co = 0; co < cout_v; co++)
        for (int ci = 0; ci < cin_v; ci++)
          for (int j = 0; j < R; j++)
            h_mem[co][ci][j] = gen_h(j, ci, co, nh_v);

      // Start task
      @(negedge clk);
      cfg_nh = nh_v[8:0];
      cfg_cin = cin_v[4:0];
      cfg_cout = cout_v[4:0];
      cfg_r14_sep_mode = sep_mode;
      task_start = 1'b1;
      @(posedge clk);
      @(negedge clk);
      task_start = 1'b0;

      // Drive tiles and read final output groups until task_done
      while (!task_done) begin
        @(posedge clk);
        #1ps;
        if (tile_req_valid) begin
          int ci_b = int'(tile_ci_base);
          int ci_c = int'(tile_ci_cnt);
          int co_b = int'(tile_co_base);
          int co_c = int'(tile_co_cnt);
          tiles_loaded++;

          // Stream X tile
          for (int ci = 0; ci < ci_c; ci++) begin
            for (int i = 0; i < R; i++) begin
              @(negedge clk);
              preload_valid = 1'b1; preload_is_h = 1'b0;
              preload_cin = ci[1:0]; preload_cout = 2'd0;
              preload_idx = i[8:0]; preload_data = 19'(x_mem[ci_b + ci][i]);
              @(posedge clk); #1ps;
              if (!preload_ready) $fatal(1, "Expected preload_ready");
              if (in_beats == 0) t_in_first = cyc;
              in_beats++;
            end
          end

          // Stream H tile
          for (int co = 0; co < co_c; co++) begin
            for (int ci = 0; ci < ci_c; ci++) begin
              for (int j = 0; j < R; j++) begin
                @(negedge clk);
                preload_valid = 1'b1; preload_is_h = 1'b1;
                preload_cin = ci[1:0]; preload_cout = co[1:0];
                preload_idx = j[8:0]; preload_data = 19'(h_mem[co_b + co][ci_b + ci][j]);
                @(posedge clk); #1ps;
                if (!preload_ready) $fatal(1, "Expected preload_ready");
                in_beats++;
              end
            end
          end

          // Pulse tile_loaded
          @(negedge clk);
          preload_valid = 1'b0;
          tile_loaded = 1'b1;
          @(posedge clk);
          @(negedge clk);
          tile_loaded = 1'b0;
        end else if (group_out_ready) begin
          int co_b = int'(group_co_base);
          int co_c = int'(group_co_cnt);
          int total_s = co_c * N;
          int req_i = 0;
          int resp_i = 0;
          groups_read++;

          // Unified pipelined readout (READOUT_PIPELINE=1 in both bypass and accumulated modes)
          while (resp_i < total_s) begin
            @(negedge clk);
            if (req_i < total_s) begin
              y_read_en = 1'b1;
              y_read_cout = (req_i / N);
              y_read_idx  = (req_i % N);
              req_i++;
            end else begin
              y_read_en = 1'b0;
            end
            @(posedge clk); #1ps;
            if (y_read_valid) begin
              int r_co = resp_i / N;
              int r_k  = resp_i % N;
              t_out_last = cyc; out_beats++;
              y_got[co_b + r_co][r_k] = y_read_data;
              resp_i++;
            end
          end
          @(negedge clk);
          y_read_en = 1'b0;

          // Pulse group_out_done
          @(negedge clk);
          group_out_done = 1'b1;
          @(posedge clk);
          @(negedge clk);
          group_out_done = 1'b0;
        end
      end

      // Independent 64-bit golden check
      mismatches = 0;
      for (int co = 0; co < cout_v; co++) begin
        longint signed gold_vec [0:N-1];
        for (int n = 0; n < N; n++) gold_vec[n] = 0;
        for (int ci = 0; ci < cin_v; ci++)
          for (int i = 0; i < R; i++) begin
            longint signed xv = longint'(x_mem[ci][i]);
            if (xv != 0)
              for (int k = 0; k < nh_v; k++)
                gold_vec[i + k] += xv * longint'(h_mem[co][ci][k]);
          end
        for (int n = 0; n < N; n++) begin
          if (longint'(y_got[co][n]) !== gold_vec[n]) begin
            if (mismatches < 5)
              $display("MISMATCH %s co=%0d n=%0d got=%0d gold=%0d", name, co, n, y_got[co][n], gold_vec[n]);
            mismatches++;
          end
        end
      end

      $display("TILING_RESULT case=%s cin=%0d cout=%0d sep=%0d bypass=%0d tiles=%0d groups=%0d | in_beats=%0d out_beats=%0d | sum_core=%0d sum_wall=%0d accum_cyc=%0d | final_full_tx=%0d | checked=%0d mismatches=%0d",
        name, cin_v, cout_v, sep_mode, bypass_active, tiles_loaded, groups_read,
        in_beats, out_beats, sum_core_cycles, sum_wall_cycles, accum_cycles,
        (t_out_last - t_in_first + 1), (cout_v * N), mismatches);

      if (mismatches != 0) $fatal(1, "TILING_FAIL case=%s mismatches=%0d", name, mismatches);
      repeat (2) @(posedge clk);
    end
  endtask

  always @(posedge clk) if (cyc > 20000000) $fatal(1, "TILING_TIMEOUT cyc=%0d", cyc);

  initial begin
    int ch_list [0:4] = '{1, 2, 4, 8, 16};
    task_start = 1'b0; cfg_nh = 9'd511; cfg_cin = 5'd1; cfg_cout = 5'd1; cfg_r14_sep_mode = 1'b0;
    tile_loaded = 1'b0; group_out_done = 1'b0;
    preload_valid = 1'b0; preload_is_h = 1'b0; preload_cin = '0; preload_cout = '0;
    preload_idx = '0; preload_data = '0;
    y_read_en = 1'b0; y_read_cout = '0; y_read_idx = '0;

    repeat (6) @(posedge clk);
    rst = 1'b0;
    repeat (4) @(posedge clk);

    // 1. All 25 (Cin, Cout) combinations in {1,2,4,8,16} x {1,2,4,8,16}
    for (int i = 0; i < 5; i++) begin
      for (int j = 0; j < 5; j++) begin
        string cname;
        cname = $sformatf("c%0d_o%0d", ch_list[i], ch_list[j]);
        run_task(cname, ch_list[i], ch_list[j], 511, 1'b0);
      end
    end

    // 2. R1.4 same-final-delivery ablation: 4x1 separate on-chip accumulated vs 4x1 fused
    run_task("r14_c4_o1_sep",   4, 1, 511, 1'b1);
    run_task("r14_c4_o1_fused", 4, 1, 511, 1'b0);

    $display("TILING_ALL_27_CASES_PASS");
    $finish;
  end
endmodule
