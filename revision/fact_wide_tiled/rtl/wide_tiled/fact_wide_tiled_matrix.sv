module fact_wide_tiled_matrix #(
  parameter int unsigned PRECISION = 8,
  parameter int unsigned R = 512,
  parameter int unsigned LANES = 16,
  parameter bit FACT_AREA_TRIM_CTRL = 1'b1,
  parameter int unsigned GROUP_W = $clog2(R / LANES),
  parameter int unsigned PAIR_W = $clog2((2 * R) / (2 * LANES)),
  parameter int unsigned WOUT = 2 * LANES
) (
  input  logic                     clk,
  input  logic                     rst,

  input  logic                     task_start,
  input  logic [8:0]               cfg_nh,
  input  logic [4:0]               cfg_cin,
  input  logic [4:0]               cfg_cout,
  input  logic                     cfg_r14_sep_mode,

  output logic                     tile_req_valid,
  output logic [4:0]               tile_ci_base,
  output logic [2:0]               tile_ci_cnt,
  output logic [4:0]               tile_co_base,
  output logic [2:0]               tile_co_cnt,

  input  logic                     x_preload_valid,
  input  logic [1:0]               x_preload_cin,
  input  logic [GROUP_W-1:0]       x_preload_group,
  input  logic [LANES*PRECISION-1:0] x_preload_data_vec,
  output logic                     x_preload_ready,

  input  logic                     h_preload_valid,
  input  logic [1:0]               h_preload_cin,
  input  logic [1:0]               h_preload_cout,
  input  logic [GROUP_W-1:0]       h_preload_group,
  input  logic [LANES*PRECISION-1:0] h_preload_data_vec,
  output logic                     h_preload_ready,

  output logic                     group_out_ready,
  output logic [4:0]               group_co_base,
  output logic [2:0]               group_co_cnt,
  input  logic                     group_out_done,

  input  logic                     y_read_en,
  input  logic [1:0]               y_read_cout,
  input  logic [PAIR_W-1:0]        y_read_pair,
  output logic                     y_read_ready,
  output logic                     y_read_valid,
  output logic [WOUT*32-1:0]       y_read_data_vec,

  output logic                     bypass_active,
  output logic                     task_busy,
  output logic                     task_done,
  output logic                     cfg_error,
  output logic [31:0]              sum_core_cycles,
  output logic [31:0]              sum_wall_cycles,
  output logic [31:0]              accum_cycles
);

  localparam int unsigned GROUPS_PER_CH = R / LANES;
  localparam int unsigned PAIRS_PER_CO  = R / LANES;
  localparam int unsigned OUT_BATCHES   = R / (2 * LANES);
  localparam int unsigned ACCUM_DEPTH   = 4 * PAIRS_PER_CO;
  localparam int unsigned ACCUM_ADDR_W  = 2 + PAIR_W;
  localparam logic [PAIR_W-1:0] PAIR_LAST = PAIR_W'(PAIRS_PER_CO - 1);

  typedef enum logic [2:0] {
    W_IDLE,
    W_WAIT_LOAD,
    W_START_CORE,
    W_WAIT_CORE,
    W_DONE
  } wstate_t;

  wstate_t st_q;

  logic [8:0]  nh_q;
  logic [4:0]  cin_q, cout_q;
  logic        sep_q, bypass_q, cfg_err_q;
  logic [4:0]  co_base_q, ci_base_q;
  logic [2:0]  co_cnt_q, ci_cnt_q;

  logic [7:0]  x_cnt_q;
  logic [3:0]  x_done_pipe_q;
  logic        x_ready_q;
  logic [7:0]  h_cnt_q [0:3];
  logic [3:0]  h_done_pipe_q [0:3];
  logic [3:0]  h_cout_ready_q;

  logic        core_done_seen_q, out_done_seen_q;

  logic [1:0]  acc_req_co_q, acc_rx_co_q;
  logic [PAIR_W-1:0] acc_req_p_q, acc_rx_p_q;
  logic        acc_req_done_q, acc_rx_done_q;
  logic        acc_wr_valid_q, acc_wr_first_q;
  logic [ACCUM_ADDR_W-1:0] acc_wr_addr_q;
  logic [WOUT*32-1:0] acc_core_y_q;

  logic [31:0] sum_core_q, sum_wall_q, accum_cyc_q;

  logic        core_start_q;
  logic        core_busy, core_done, core_cfg_error;
  logic [3:0]  core_error_code;
  logic [31:0] core_wall, core_comp;
  logic        core_y_rd_en_c;
  logic [1:0]  core_y_rd_cout_c;
  logic [PAIR_W-1:0] core_y_rd_pair_c;
  logic        core_y_rd_valid;
  logic [WOUT*32-1:0] core_y_rd_data;
  logic [3:0][OUT_BATCHES-1:0] core_batch_ready;

  (* ram_style = "block" *) logic [WOUT*32-1:0] accum_ram [0:ACCUM_DEPTH-1];
  logic        ram_rd_en_c, ram_wr_en_c;
  logic [ACCUM_ADDR_W-1:0] ram_rd_addr_c, ram_wr_addr_c;
  logic [WOUT*32-1:0] ram_rd_data_q, ram_wr_data_c;

  logic [1:0]  out_rx_co_q;
  logic [PAIR_W-1:0] out_rx_p_q;
  logic        out_s1_valid_q, out_s2_valid_q;
  logic [WOUT*32-1:0] out_s1_core_y_q, out_s2_data_q;

  function automatic logic [WOUT*32-1:0] add_lanes_w(input logic [WOUT*32-1:0] a, b);
    for (int lane = 0; lane < WOUT; lane++)
      add_lanes_w[lane*32 +: 32] = a[lane*32 +: 32] + b[lane*32 +: 32];
  endfunction

  function automatic logic valid_ch(input logic [4:0] v);
    return (v == 5'd1) || (v == 5'd2) || (v == 5'd4) || (v == 5'd8) || (v == 5'd16);
  endfunction

  function automatic logic [2:0] calc_cnt(input logic [4:0] tot, input logic [4:0] base, input logic [2:0] step);
    logic [4:0] rem;
    rem = tot - base;
    return (rem >= {2'd0, step}) ? step : rem[2:0];
  endfunction

  wire [2:0] ci_step_c         = sep_q ? 3'd1 : 3'd4;
  wire       is_last_ci_c      = ({1'b0, ci_base_q} + {3'd0, ci_cnt_q}) >= {1'b0, cin_q};
  wire       is_last_co_c      = ({1'b0, co_base_q} + {3'd0, co_cnt_q}) >= {1'b0, cout_q};
  wire       need_accum_read_c = !bypass_q && (ci_base_q != 5'd0);
  wire [7:0] expected_pkts_c   = 8'(int'(ci_cnt_q) * GROUPS_PER_CH);

  wire tile_active_c     = (st_q == W_WAIT_LOAD) || (st_q == W_START_CORE) || (st_q == W_WAIT_CORE);
  assign x_preload_ready = !rst && (st_q == W_WAIT_LOAD);
  assign h_preload_ready = !rst && tile_active_c;
  wire x_fire_c          = x_preload_valid && x_preload_ready;
  wire h_fire_c          = h_preload_valid && h_preload_ready;

  wire in_wait_core_c = (st_q == W_WAIT_CORE);
  wire accum_active_c = in_wait_core_c && !is_last_ci_c;
  wire out_active_c   = in_wait_core_c && is_last_ci_c && !out_done_seen_q;

  wire acc_pair_rdy_c = core_batch_ready[acc_req_co_q][{acc_req_p_q[PAIR_W-3:0], 1'b0}] &&
                        core_batch_ready[acc_req_co_q][{acc_req_p_q[PAIR_W-3:0], 1'b1}];
  wire acc_can_req_c  = accum_active_c && !acc_req_done_q && acc_pair_rdy_c;

  wire y_pair_rdy_c   = core_batch_ready[y_read_cout][{y_read_pair[PAIR_W-3:0], 1'b0}] &&
                        core_batch_ready[y_read_cout][{y_read_pair[PAIR_W-3:0], 1'b1}];
  wire y_read_ready_c = out_active_c && y_pair_rdy_c;
  assign y_read_ready = y_read_ready_c;

  always_comb begin
    if (acc_can_req_c) begin
      core_y_rd_en_c   = 1'b1;
      core_y_rd_cout_c = acc_req_co_q;
      core_y_rd_pair_c = acc_req_p_q;
    end else if (out_active_c && y_read_en && y_read_ready_c) begin
      core_y_rd_en_c   = 1'b1;
      core_y_rd_cout_c = y_read_cout;
      core_y_rd_pair_c = y_read_pair;
    end else begin
      core_y_rd_en_c   = 1'b0;
      core_y_rd_cout_c = 2'd0;
      core_y_rd_pair_c = '0;
    end
  end

  always_comb begin
    if (accum_active_c && core_y_rd_valid) begin
      ram_rd_en_c   = 1'b1;
      ram_rd_addr_c = {acc_rx_co_q, acc_rx_p_q};
    end else if (out_active_c && need_accum_read_c && core_y_rd_valid) begin
      ram_rd_en_c   = 1'b1;
      ram_rd_addr_c = {out_rx_co_q, out_rx_p_q};
    end else begin
      ram_rd_en_c   = 1'b0;
      ram_rd_addr_c = '0;
    end
  end

  assign ram_wr_en_c   = acc_wr_valid_q;
  assign ram_wr_addr_c = acc_wr_addr_q;
  assign ram_wr_data_c = acc_wr_first_q ? acc_core_y_q : add_lanes_w(ram_rd_data_q, acc_core_y_q);

  always_ff @(posedge clk) begin
    if (ram_rd_en_c) ram_rd_data_q <= accum_ram[ram_rd_addr_c];
    if (ram_wr_en_c) accum_ram[ram_wr_addr_c] <= ram_wr_data_c;
  end

  generate
    if (PRECISION == 4) begin : g_int4
      logic [WOUT*19-1:0] unused_res;
      p520_fact_wide_tiled_local_core #(
        .R(R), .LANES(LANES), .IN_W(4), .OUTPUT_RESIDUE_ONLY(1'b0),
        .FACT_AREA_TRIM_CTRL(FACT_AREA_TRIM_CTRL), .CIN_MAX(4), .COUT_MAX(4)
      ) u_p1 (
        .clk(clk), .rst(rst), .cfg_nh(nh_q), .cfg_cin_tile(ci_cnt_q), .cfg_cout_tile(co_cnt_q),
        .x_preload_valid(x_fire_c), .x_preload_cin(x_preload_cin), .x_preload_group(x_preload_group), .x_preload_data_vec(x_preload_data_vec),
        .h_preload_valid(h_fire_c), .h_preload_cin(h_preload_cin), .h_preload_cout(h_preload_cout), .h_preload_group(h_preload_group), .h_preload_data_vec(h_preload_data_vec),
        .h_cout_ready(h_cout_ready_q),
        .start(core_start_q), .busy(core_busy), .done(core_done), .cfg_error(core_cfg_error), .error_code(core_error_code),
        .wall_cycles(core_wall), .core_compute_cycles(core_comp),
        .y_read_en(core_y_rd_en_c), .y_read_cout(core_y_rd_cout_c), .y_read_pair(core_y_rd_pair_c),
        .y_read_valid(core_y_rd_valid), .y_read_data_vec(core_y_rd_data), .y_read_res_vec(unused_res),
        .out_batch_ready(core_batch_ready)
      );
    end else begin : g_int8
      logic p1_busy, p1_done, p1_err, p1_yv;
      logic p2_busy, p2_done, p2_err, p2_yv;
      logic [3:0] p1_ec, p2_ec;
      logic [31:0] p1_wall, p1_comp, p2_wall, p2_comp;
      logic [WOUT*32-1:0] p1_unused_d, p2_unused_d;
      logic [WOUT*19-1:0] p1_res, p2_res;
      logic [3:0][OUT_BATCHES-1:0] p1_br, p2_br;
      logic [WOUT-1:0] crt_valid;

      p520_fact_wide_tiled_local_core #(
        .R(R), .LANES(LANES), .IN_W(8), .OUTPUT_RESIDUE_ONLY(1'b1),
        .FACT_AREA_TRIM_CTRL(FACT_AREA_TRIM_CTRL), .CIN_MAX(4), .COUT_MAX(4)
      ) u_p1 (
        .clk(clk), .rst(rst), .cfg_nh(nh_q), .cfg_cin_tile(ci_cnt_q), .cfg_cout_tile(co_cnt_q),
        .x_preload_valid(x_fire_c), .x_preload_cin(x_preload_cin), .x_preload_group(x_preload_group), .x_preload_data_vec(x_preload_data_vec),
        .h_preload_valid(h_fire_c), .h_preload_cin(h_preload_cin), .h_preload_cout(h_preload_cout), .h_preload_group(h_preload_group), .h_preload_data_vec(h_preload_data_vec),
        .h_cout_ready(h_cout_ready_q),
        .start(core_start_q), .busy(p1_busy), .done(p1_done), .cfg_error(p1_err), .error_code(p1_ec),
        .wall_cycles(p1_wall), .core_compute_cycles(p1_comp),
        .y_read_en(core_y_rd_en_c), .y_read_cout(core_y_rd_cout_c), .y_read_pair(core_y_rd_pair_c),
        .y_read_valid(p1_yv), .y_read_data_vec(p1_unused_d), .y_read_res_vec(p1_res),
        .out_batch_ready(p1_br)
      );

      p254_fact_wide_tiled_local_core #(
        .R(R), .LANES(LANES), .IN_W(8), .OUTPUT_RESIDUE_ONLY(1'b1),
        .FACT_AREA_TRIM_CTRL(FACT_AREA_TRIM_CTRL), .CIN_MAX(4), .COUT_MAX(4)
      ) u_p2 (
        .clk(clk), .rst(rst), .cfg_nh(nh_q), .cfg_cin_tile(ci_cnt_q), .cfg_cout_tile(co_cnt_q),
        .x_preload_valid(x_fire_c), .x_preload_cin(x_preload_cin), .x_preload_group(x_preload_group), .x_preload_data_vec(x_preload_data_vec),
        .h_preload_valid(h_fire_c), .h_preload_cin(h_preload_cin), .h_preload_cout(h_preload_cout), .h_preload_group(h_preload_group), .h_preload_data_vec(h_preload_data_vec),
        .h_cout_ready(h_cout_ready_q),
        .start(core_start_q), .busy(p2_busy), .done(p2_done), .cfg_error(p2_err), .error_code(p2_ec),
        .wall_cycles(p2_wall), .core_compute_cycles(p2_comp),
        .y_read_en(core_y_rd_en_c), .y_read_cout(core_y_rd_cout_c), .y_read_pair(core_y_rd_pair_c),
        .y_read_valid(p2_yv), .y_read_data_vec(p2_unused_d), .y_read_res_vec(p2_res),
        .out_batch_ready(p2_br)
      );

      for (genvar lane = 0; lane < WOUT; lane++) begin : g_crt
        logic [1:0] unused_co;
        logic [9:0] unused_idx;
        logic unused_pb;
        logic signed [31:0] crt_val;
        ntt46_fact_ip_v1_crt2_reconstruct_pipe u_crt (
          .clk(clk), .rst(rst),
          .in_valid(p1_yv && p2_yv),
          .residue_p1(p1_res[(lane * 19) +: 19]),
          .residue_p2(p2_res[(lane * 19) +: 19]),
          .in_cout(2'd0), .in_idx(10'd0),
          .out_valid(crt_valid[lane]),
          .signed_value(crt_val),
          .out_cout(unused_co), .out_idx(unused_idx), .pipe_busy(unused_pb)
        );
        assign core_y_rd_data[(lane * 32) +: 32] = crt_val;
      end

      assign core_busy        = p1_busy || p2_busy;
      assign core_done        = p1_done; // p1 and p2 are 100% cycle-exact lockstep
      assign core_cfg_error   = p1_err || p2_err;
      assign core_error_code  = p1_err ? p1_ec : p2_ec;
      assign core_wall        = p1_wall;
      assign core_comp        = p1_comp;
      assign core_y_rd_valid  = crt_valid[0];
      assign core_batch_ready = p1_br & p2_br;
    end
  endgenerate

  always_comb begin
    if (!need_accum_read_c) begin
      y_read_valid    = out_active_c ? core_y_rd_valid : 1'b0;
      y_read_data_vec = core_y_rd_data;
    end else begin
      y_read_valid    = out_s2_valid_q;
      y_read_data_vec = out_s2_data_q;
    end
  end

  assign tile_req_valid  = tile_active_c;
  assign tile_ci_base    = ci_base_q;
  assign tile_ci_cnt     = ci_cnt_q;
  assign tile_co_base    = co_base_q;
  assign tile_co_cnt     = co_cnt_q;
  assign group_out_ready = out_active_c;
  assign group_co_base   = co_base_q;
  assign group_co_cnt    = co_cnt_q;
  assign bypass_active   = bypass_q;
  assign task_busy       = (st_q != W_IDLE) && (st_q != W_DONE);
  assign task_done       = (st_q == W_DONE);
  assign cfg_error       = cfg_err_q;
  assign sum_core_cycles = sum_core_q;
  assign sum_wall_cycles = sum_wall_q;
  assign accum_cycles    = accum_cyc_q;

  always_ff @(posedge clk) begin
    if (rst) begin
      st_q <= W_IDLE; nh_q <= 9'(R - 1); cin_q <= 5'd1; cout_q <= 5'd1;
      sep_q <= 1'b0; bypass_q <= 1'b1; co_base_q <= 5'd0; ci_base_q <= 5'd0;
      co_cnt_q <= 3'd1; ci_cnt_q <= 3'd1; cfg_err_q <= 1'b0; core_start_q <= 1'b0;
      x_cnt_q <= 8'd0; x_done_pipe_q <= 4'd0; x_ready_q <= 1'b0;
      for (int c = 0; c < 4; c++) begin h_cnt_q[c] <= 8'd0; h_done_pipe_q[c] <= 4'd0; end
      h_cout_ready_q <= 4'd0;
      core_done_seen_q <= 1'b0; out_done_seen_q <= 1'b0;
      acc_req_co_q <= 2'd0; acc_req_p_q <= '0; acc_req_done_q <= 1'b0;
      acc_rx_co_q <= 2'd0; acc_rx_p_q <= '0; acc_rx_done_q <= 1'b0;
      acc_wr_valid_q <= 1'b0; acc_wr_addr_q <= '0; acc_wr_first_q <= 1'b0; acc_core_y_q <= '0;
      sum_core_q <= 32'd0; sum_wall_q <= 32'd0; accum_cyc_q <= 32'd0;
      out_rx_co_q <= 2'd0; out_rx_p_q <= '0;
      out_s1_valid_q <= 1'b0; out_s1_core_y_q <= '0; out_s2_valid_q <= 1'b0; out_s2_data_q <= '0;
    end else begin
      core_start_q   <= 1'b0;
      acc_wr_valid_q <= 1'b0;

      begin
        logic x_last_c;
        x_last_c = x_fire_c && ((x_cnt_q + 8'd1) == expected_pkts_c);
        if (x_fire_c) x_cnt_q <= x_cnt_q + 8'd1;
        x_done_pipe_q <= {x_done_pipe_q[2:0], x_last_c};
        if (x_done_pipe_q[2]) x_ready_q <= 1'b1;
      end

      for (int c = 0; c < 4; c++) begin
        logic h_c_fire, h_c_last;
        h_c_fire = h_fire_c && (h_preload_cout == c[1:0]);
        h_c_last = h_c_fire && ((h_cnt_q[c] + 8'd1) == expected_pkts_c);
        if (h_c_fire) h_cnt_q[c] <= h_cnt_q[c] + 8'd1;
        h_done_pipe_q[c] <= {h_done_pipe_q[c][2:0], h_c_last};
        if (h_done_pipe_q[c][2]) h_cout_ready_q[c] <= 1'b1;
      end

      out_s1_valid_q  <= out_active_c && need_accum_read_c && core_y_rd_valid;
      out_s1_core_y_q <= core_y_rd_data;
      out_s2_valid_q  <= out_s1_valid_q;
      if (out_s1_valid_q) out_s2_data_q <= add_lanes_w(ram_rd_data_q, out_s1_core_y_q);

      if (out_active_c && need_accum_read_c && core_y_rd_valid) begin
        if (out_rx_p_q == PAIR_LAST) begin
          out_rx_p_q  <= '0;
          out_rx_co_q <= out_rx_co_q + 2'd1;
        end else out_rx_p_q <= out_rx_p_q + 1'b1;
      end

      unique case (st_q)
        W_IDLE: begin
          if (task_start) begin
            nh_q <= cfg_nh; cin_q <= cfg_cin; cout_q <= cfg_cout; sep_q <= cfg_r14_sep_mode;
            sum_core_q <= 32'd0; sum_wall_q <= 32'd0; accum_cyc_q <= 32'd0;
            x_cnt_q <= 8'd0; x_done_pipe_q <= 4'd0; x_ready_q <= 1'b0;
            for (int c = 0; c < 4; c++) begin h_cnt_q[c] <= 8'd0; h_done_pipe_q[c] <= 4'd0; end
            h_cout_ready_q <= 4'd0;
            if (!valid_ch(cfg_cin) || !valid_ch(cfg_cout) || (cfg_nh == 9'd0) || (int'(cfg_nh) >= R)) begin
              cfg_err_q <= 1'b1; st_q <= W_DONE;
            end else begin
              cfg_err_q <= 1'b0;
              bypass_q  <= (cfg_cin <= 5'd4) && (cfg_cout <= 5'd4) && !cfg_r14_sep_mode;
              co_base_q <= 5'd0; ci_base_q <= 5'd0;
              co_cnt_q  <= calc_cnt(cfg_cout, 5'd0, 3'd4);
              ci_cnt_q  <= calc_cnt(cfg_cin, 5'd0, cfg_r14_sep_mode ? 3'd1 : 3'd4);
              st_q      <= W_WAIT_LOAD;
            end
          end
        end

        W_WAIT_LOAD: begin
          if ((x_ready_q || x_done_pipe_q[2]) && (h_cout_ready_q[0] || h_done_pipe_q[0][2])) begin
            core_start_q <= 1'b1; st_q <= W_START_CORE;
          end
        end

        W_START_CORE: begin
          core_done_seen_q <= 1'b0; out_done_seen_q <= 1'b0;
          acc_req_co_q <= 2'd0; acc_req_p_q <= '0; acc_req_done_q <= 1'b0;
          acc_rx_co_q <= 2'd0; acc_rx_p_q <= '0; acc_rx_done_q <= 1'b0;
          out_rx_co_q <= 2'd0; out_rx_p_q <= '0;
          st_q <= W_WAIT_CORE;
        end

        W_WAIT_CORE: begin
          if (core_done) begin
            core_done_seen_q <= 1'b1;
            sum_core_q <= sum_core_q + core_comp;
            sum_wall_q <= sum_wall_q + core_wall;
          end
          if (!is_last_ci_c) begin
            if (core_done_seen_q && (!acc_rx_done_q || acc_wr_valid_q)) accum_cyc_q <= accum_cyc_q + 32'd1;
            if (acc_can_req_c) begin
              if (acc_req_p_q == PAIR_LAST) begin
                acc_req_p_q <= '0;
                if (({1'b0, acc_req_co_q} + 3'd1) >= co_cnt_q) acc_req_done_q <= 1'b1;
                else acc_req_co_q <= acc_req_co_q + 2'd1;
              end else acc_req_p_q <= acc_req_p_q + 1'b1;
            end
            if (core_y_rd_valid) begin
              acc_wr_valid_q <= 1'b1; acc_wr_addr_q <= {acc_rx_co_q, acc_rx_p_q};
              acc_wr_first_q <= (ci_base_q == 5'd0); acc_core_y_q <= core_y_rd_data;
              if (acc_rx_p_q == PAIR_LAST) begin
                acc_rx_p_q <= '0;
                if (({1'b0, acc_rx_co_q} + 3'd1) >= co_cnt_q) acc_rx_done_q <= 1'b1;
                else acc_rx_co_q <= acc_rx_co_q + 2'd1;
              end else acc_rx_p_q <= acc_rx_p_q + 1'b1;
            end
            if ((core_done_seen_q || core_done) && acc_rx_done_q && !acc_wr_valid_q) begin
              ci_base_q <= ci_base_q + {2'd0, ci_cnt_q};
              ci_cnt_q  <= calc_cnt(cin_q, ci_base_q + {2'd0, ci_cnt_q}, ci_step_c);
              x_cnt_q <= 8'd0; x_done_pipe_q <= 4'd0; x_ready_q <= 1'b0;
              for (int c = 0; c < 4; c++) begin h_cnt_q[c] <= 8'd0; h_done_pipe_q[c] <= 4'd0; end
              h_cout_ready_q <= 4'd0;
              st_q <= W_WAIT_LOAD;
            end
          end else begin
            if (group_out_done) out_done_seen_q <= 1'b1;
            if ((core_done_seen_q || core_done) && (out_done_seen_q || group_out_done)) begin
              if (is_last_co_c) st_q <= W_DONE;
              else begin
                co_base_q <= co_base_q + {2'd0, co_cnt_q};
                co_cnt_q  <= calc_cnt(cout_q, co_base_q + {2'd0, co_cnt_q}, 3'd4);
                ci_base_q <= 5'd0; ci_cnt_q <= calc_cnt(cin_q, 5'd0, ci_step_c);
                x_cnt_q <= 8'd0; x_done_pipe_q <= 4'd0; x_ready_q <= 1'b0;
                for (int c = 0; c < 4; c++) begin h_cnt_q[c] <= 8'd0; h_done_pipe_q[c] <= 4'd0; end
                h_cout_ready_q <= 4'd0;
                st_q <= W_WAIT_LOAD;
              end
            end
          end
        end

        W_DONE: begin if (!task_start) st_q <= W_IDLE; end
        default: st_q <= W_IDLE;
      endcase
    end
  end
endmodule
