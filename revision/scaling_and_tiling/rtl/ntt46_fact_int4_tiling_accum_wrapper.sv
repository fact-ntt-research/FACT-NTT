module ntt46_fact_int4_tiling_accum_wrapper #(
  parameter int unsigned R = 512,
  parameter int unsigned LANES = 16,
  parameter bit FACT_AREA_TRIM_CTRL = 1'b1
) (
  input  logic                clk,
  input  logic                rst,

  // Task configuration (runtime Cin/Cout in {1,2,4,8,16}, Nh in [1..511])
  input  logic                task_start,
  input  logic [8:0]          cfg_nh,
  input  logic [4:0]          cfg_cin,          // 1, 2, 4, 8, 16
  input  logic [4:0]          cfg_cout,         // 1, 2, 4, 8, 16
  input  logic                cfg_r14_sep_mode, // 1: force ci_step=1 for R1.4 4x1 separate vs fused ablation

  // Tile handshake with upstream host/feeder
  output logic                tile_req_valid,
  output logic [4:0]          tile_ci_base,
  output logic [2:0]          tile_ci_cnt,
  output logic [4:0]          tile_co_base,
  output logic [2:0]          tile_co_cnt,
  input  logic                tile_loaded,

  // Native scalar preload port (routed directly into frozen core)
  input  logic                preload_valid,
  input  logic                preload_is_h,
  input  logic [1:0]          preload_cin,
  input  logic [1:0]          preload_cout,
  input  logic [8:0]          preload_idx,
  input  logic signed [18:0]  preload_data,
  output logic                preload_ready,

  // Output group handshake & scalar pipelined final readout port
  output logic                group_out_ready,
  output logic [4:0]          group_co_base,
  output logic [2:0]          group_co_cnt,
  input  logic                group_out_done,

  input  logic                y_read_en,
  input  logic [1:0]          y_read_cout,
  input  logic [9:0]          y_read_idx,
  output logic                y_read_valid,
  output logic signed [31:0]  y_read_data,

  // Status & counters
  output logic                bypass_active,
  output logic                task_busy,
  output logic                task_done,
  output logic                cfg_error,
  output logic [31:0]         sum_core_cycles,
  output logic [31:0]         sum_wall_cycles,
  output logic [31:0]         accum_cycles
);

  localparam int unsigned N = 2 * R; // 1024

  typedef enum logic [3:0] {
    W_IDLE,
    W_WAIT_LOAD,
    W_PRELOAD_DRAIN,
    W_START_CORE,
    W_WAIT_CORE,
    W_ACCUM_SWEEP,
    W_ACCUM_DRAIN,
    W_ACCUM_FLUSH,
    W_OUT_READY,
    W_DONE
  } wstate_t;

  wstate_t st_q;

  logic [8:0]  nh_q;
  logic [4:0]  cin_q, cout_q;
  logic        sep_q;
  logic        bypass_q;
  logic [4:0]  co_base_q, ci_base_q;
  logic [2:0]  co_cnt_q, ci_cnt_q;
  logic [5:0]  preload_pipe_q;
  logic        cfg_err_q;

  // Sweep request & receive counters for pipelined on-chip accumulation
  logic [1:0]  acc_req_co_q;
  logic [9:0]  acc_req_k_q;
  logic [1:0]  acc_rx_co_q;
  logic [9:0]  acc_rx_k_q;
  logic        acc_wr_valid_q;
  logic [11:0] acc_wr_addr_q;
  logic        acc_wr_first_q;
  logic signed [18:0] acc_core_y_q;

  // Counters
  logic [31:0] sum_core_q, sum_wall_q, accum_cyc_q;

  // Frozen core signals (READOUT_PIPELINE=1 for clean FF-to-FF timing closure!)
  logic        core_start_q;
  logic        core_busy, core_done, core_cfg_error;
  logic [3:0]  core_error_code;
  logic [31:0] core_wall, core_comp, core_pre_est, core_rd_est;
  logic        core_y_rd_en_c;
  logic [1:0]  core_y_rd_cout_c;
  logic [9:0]  core_y_rd_idx_c;
  logic        core_y_rd_valid;
  logic signed [18:0] core_y_rd_data;

  // 4 x 1024 x 32-bit Simple Dual-Port (SDP) on-chip accumulator RAM (output-stationary)
  (* ram_style = "block" *) logic signed [31:0] accum_ram [0:4095];
  logic        ram_rd_en_c;
  logic [11:0] ram_rd_addr_c;
  logic signed [31:0] ram_rd_data_q;
  logic        ram_wr_en_c;
  logic [11:0] ram_wr_addr_c;
  logic signed [31:0] ram_wr_data_c;

  // Sequential readout address tracking for multi-ci accumulated final output
  logic [1:0]  out_rx_co_q;
  logic [9:0]  out_rx_k_q;
  logic        out_s1_valid_q;
  logic signed [18:0] out_s1_core_y_q;
  logic        out_s2_valid_q;
  logic signed [31:0] out_s2_data_q;

  function automatic logic valid_ch(input logic [4:0] v);
    return (v == 5'd1) || (v == 5'd2) || (v == 5'd4) || (v == 5'd8) || (v == 5'd16);
  endfunction

  function automatic logic [2:0] calc_cnt(input logic [4:0] tot, input logic [4:0] base, input logic [2:0] step);
    logic [4:0] rem;
    rem = tot - base;
    if (rem >= {2'd0, step}) return step;
    return rem[2:0];
  endfunction

  wire [2:0] ci_step_c = sep_q ? 3'd1 : 3'd4;
  wire       is_last_ci_c = ({1'b0, ci_base_q} + {3'd0, ci_cnt_q}) >= {1'b0, cin_q};
  wire       is_last_co_c = ({1'b0, co_base_q} + {3'd0, co_cnt_q}) >= {1'b0, cout_q};
  wire       need_accum_read_c = !bypass_q && (ci_base_q != 5'd0);

  // Preload pass-through directly into frozen core
  assign preload_ready = !rst && (st_q == W_WAIT_LOAD);
  wire preload_fire_c = preload_valid && preload_ready;

  // Frozen core readout mux
  always_comb begin
    if (st_q == W_ACCUM_SWEEP) begin
      core_y_rd_en_c   = 1'b1;
      core_y_rd_cout_c = acc_req_co_q;
      core_y_rd_idx_c  = acc_req_k_q;
    end else if (st_q == W_OUT_READY) begin
      core_y_rd_en_c   = y_read_en;
      core_y_rd_cout_c = y_read_cout;
      core_y_rd_idx_c  = y_read_idx;
    end else begin
      core_y_rd_en_c   = 1'b0;
      core_y_rd_cout_c = 2'd0;
      core_y_rd_idx_c  = 10'd0;
    end
  end

  // SDP BRAM read port (triggered on core_y_rd_valid -> data arrives 1 cycle later, aligned with registered core_y_rd_data!)
  always_comb begin
    if ((st_q == W_ACCUM_SWEEP) || (st_q == W_ACCUM_DRAIN)) begin
      ram_rd_en_c   = core_y_rd_valid;
      ram_rd_addr_c = {acc_rx_co_q, acc_rx_k_q};
    end else if ((st_q == W_OUT_READY) && need_accum_read_c) begin
      ram_rd_en_c   = core_y_rd_valid;
      ram_rd_addr_c = {out_rx_co_q, out_rx_k_q};
    end else begin
      ram_rd_en_c   = 1'b0;
      ram_rd_addr_c = 12'd0;
    end
  end

  // SDP BRAM write port
  assign ram_wr_en_c   = acc_wr_valid_q;
  assign ram_wr_addr_c = acc_wr_addr_q;
  assign ram_wr_data_c = acc_wr_first_q
                         ? {{13{acc_core_y_q[18]}}, acc_core_y_q}
                         : (ram_rd_data_q + {{13{acc_core_y_q[18]}}, acc_core_y_q});

  always_ff @(posedge clk) begin
    if (ram_rd_en_c) ram_rd_data_q <= accum_ram[ram_rd_addr_c];
    if (ram_wr_en_c) accum_ram[ram_wr_addr_c] <= ram_wr_data_c;
  end

  // Frozen FACT INT4 local core (100% unmodified RTL, READOUT_PIPELINE=1 for timing closure)
  ntt46_p520_ntt46_fact_lean_ip_int4_local_core #(
    .R(R),
    .LANES(LANES),
    .DIRECT_STAGE0_FROM_LOCAL(1'b1),
    .FACT_AREA_TRIM_CTRL(FACT_AREA_TRIM_CTRL),
    .CIN_MAX(4),
    .COUT_MAX(4),
    .READOUT_PIPELINE(1'b1)
  ) u_core (
    .clk(clk),
    .rst(rst),
    .cfg_nh(nh_q),
    .cfg_cin_tile(ci_cnt_q),
    .cfg_cout_tile(co_cnt_q),
    .preload_valid(preload_fire_c),
    .preload_is_h(preload_is_h),
    .preload_cin(preload_cin),
    .preload_cout(preload_cout),
    .preload_idx(preload_idx),
    .preload_data(preload_data),
    .start(core_start_q),
    .busy(core_busy),
    .done(core_done),
    .cfg_error(core_cfg_error),
    .error_code(core_error_code),
    .wall_cycles(core_wall),
    .core_compute_cycles(core_comp),
    .preload_cycles_est(core_pre_est),
    .readout_cycles_est(core_rd_est),
    .y_read_en(core_y_rd_en_c),
    .y_read_cout(core_y_rd_cout_c),
    .y_read_idx(core_y_rd_idx_c),
    .y_read_valid(core_y_rd_valid),
    .y_read_data(core_y_rd_data)
  );

  // Output readout path: registered bypass for native 1/2/4, registered sum for multi-ci accumulated
  always_comb begin
    if (!need_accum_read_c) begin
      y_read_valid = (st_q == W_OUT_READY) ? core_y_rd_valid : 1'b0;
      y_read_data  = {{13{core_y_rd_data[18]}}, core_y_rd_data};
    end else begin
      y_read_valid = out_s2_valid_q;
      y_read_data  = out_s2_data_q;
    end
  end

  assign tile_req_valid  = (st_q == W_WAIT_LOAD);
  assign tile_ci_base    = ci_base_q;
  assign tile_ci_cnt     = ci_cnt_q;
  assign tile_co_base    = co_base_q;
  assign tile_co_cnt     = co_cnt_q;
  assign group_out_ready = (st_q == W_OUT_READY);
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
      st_q <= W_IDLE;
      nh_q <= 9'd511;
      cin_q <= 5'd1;
      cout_q <= 5'd1;
      sep_q <= 1'b0;
      bypass_q <= 1'b1;
      co_base_q <= 5'd0;
      ci_base_q <= 5'd0;
      co_cnt_q <= 3'd1;
      ci_cnt_q <= 3'd1;
      preload_pipe_q <= '0;
      cfg_err_q <= 1'b0;
      core_start_q <= 1'b0;
      acc_req_co_q <= 2'd0;
      acc_req_k_q <= 10'd0;
      acc_rx_co_q <= 2'd0;
      acc_rx_k_q <= 10'd0;
      acc_wr_valid_q <= 1'b0;
      acc_wr_addr_q <= 12'd0;
      acc_wr_first_q <= 1'b0;
      acc_core_y_q <= '0;
      sum_core_q <= 32'd0;
      sum_wall_q <= 32'd0;
      accum_cyc_q <= 32'd0;
      out_rx_co_q <= 2'd0;
      out_rx_k_q <= 10'd0;
      out_s1_valid_q <= 1'b0;
      out_s1_core_y_q <= '0;
      out_s2_valid_q <= 1'b0;
      out_s2_data_q <= 32'd0;
    end else begin
      preload_pipe_q <= {preload_pipe_q[4:0], preload_fire_c};
      core_start_q <= 1'b0;
      acc_wr_valid_q <= 1'b0;

      // Stage 1 -> Stage 2 registered final readout sum (breaks BRAM-to-pin path cleanly!)
      out_s1_valid_q  <= (st_q == W_OUT_READY) && need_accum_read_c && core_y_rd_valid;
      out_s1_core_y_q <= core_y_rd_data;
      out_s2_valid_q  <= out_s1_valid_q;
      if (out_s1_valid_q) begin
        out_s2_data_q <= ram_rd_data_q + {{13{out_s1_core_y_q[18]}}, out_s1_core_y_q};
      end

      if ((st_q == W_OUT_READY) && need_accum_read_c && core_y_rd_valid) begin
        if (out_rx_k_q == 10'd1023) begin
          out_rx_k_q <= 10'd0;
          out_rx_co_q <= out_rx_co_q + 2'd1;
        end else begin
          out_rx_k_q <= out_rx_k_q + 10'd1;
        end
      end

      unique case (st_q)
        W_IDLE: begin
          if (task_start) begin
            nh_q <= cfg_nh;
            cin_q <= cfg_cin;
            cout_q <= cfg_cout;
            sep_q <= cfg_r14_sep_mode;
            sum_core_q <= 32'd0;
            sum_wall_q <= 32'd0;
            accum_cyc_q <= 32'd0;
            if (!valid_ch(cfg_cin) || !valid_ch(cfg_cout) || (cfg_nh == 9'd0) || (int'(cfg_nh) >= R)) begin
              cfg_err_q <= 1'b1;
              st_q <= W_DONE;
            end else begin
              cfg_err_q <= 1'b0;
              bypass_q <= (cfg_cin <= 5'd4) && (cfg_cout <= 5'd4) && !cfg_r14_sep_mode;
              co_base_q <= 5'd0;
              ci_base_q <= 5'd0;
              co_cnt_q <= calc_cnt(cfg_cout, 5'd0, 3'd4);
              ci_cnt_q <= calc_cnt(cfg_cin, 5'd0, cfg_r14_sep_mode ? 3'd1 : 3'd4);
              st_q <= W_WAIT_LOAD;
            end
          end
        end

        W_WAIT_LOAD: begin
          if (tile_loaded) begin
            if ((preload_pipe_q == '0) && !preload_fire_c) begin
              core_start_q <= 1'b1;
              st_q <= W_START_CORE;
            end else begin
              st_q <= W_PRELOAD_DRAIN;
            end
          end
        end

        W_PRELOAD_DRAIN: begin
          if ((preload_pipe_q == '0) && !preload_fire_c) begin
            core_start_q <= 1'b1;
            st_q <= W_START_CORE;
          end
        end

        W_START_CORE: begin
          st_q <= W_WAIT_CORE;
        end

        W_WAIT_CORE: begin
          if (core_done) begin
            sum_core_q <= sum_core_q + core_comp;
            sum_wall_q <= sum_wall_q + core_wall;
            if (is_last_ci_c) begin
              out_rx_co_q <= 2'd0;
              out_rx_k_q  <= 10'd0;
              st_q <= W_OUT_READY;
            end else begin
              acc_req_co_q <= 2'd0;
              acc_req_k_q  <= 10'd0;
              acc_rx_co_q  <= 2'd0;
              acc_rx_k_q   <= 10'd0;
              st_q <= W_ACCUM_SWEEP;
            end
          end
        end

        W_ACCUM_SWEEP: begin
          accum_cyc_q <= accum_cyc_q + 32'd1;
          // Receiver side (catches pipelined core_y_rd_valid)
          if (core_y_rd_valid) begin
            acc_wr_valid_q <= 1'b1;
            acc_wr_addr_q  <= {acc_rx_co_q, acc_rx_k_q};
            acc_wr_first_q <= (ci_base_q == 5'd0);
            acc_core_y_q   <= core_y_rd_data;
            if (acc_rx_k_q == 10'd1023) begin
              acc_rx_k_q <= 10'd0;
              acc_rx_co_q <= acc_rx_co_q + 2'd1;
            end else begin
              acc_rx_k_q <= acc_rx_k_q + 10'd1;
            end
          end
          // Request side
          if (acc_req_k_q == 10'd1023) begin
            acc_req_k_q <= 10'd0;
            if (({1'b0, acc_req_co_q} + 3'd1) >= co_cnt_q) begin
              st_q <= W_ACCUM_DRAIN;
            end else begin
              acc_req_co_q <= acc_req_co_q + 2'd1;
            end
          end else begin
            acc_req_k_q <= acc_req_k_q + 10'd1;
          end
        end

        W_ACCUM_DRAIN: begin
          accum_cyc_q <= accum_cyc_q + 32'd1;
          if (core_y_rd_valid) begin
            acc_wr_valid_q <= 1'b1;
            acc_wr_addr_q  <= {acc_rx_co_q, acc_rx_k_q};
            acc_wr_first_q <= (ci_base_q == 5'd0);
            acc_core_y_q   <= core_y_rd_data;
            if (acc_rx_k_q == 10'd1023) begin
              acc_rx_k_q <= 10'd0;
              if (({1'b0, acc_rx_co_q} + 3'd1) >= co_cnt_q) begin
                st_q <= W_ACCUM_FLUSH;
              end else begin
                acc_rx_co_q <= acc_rx_co_q + 2'd1;
              end
            end else begin
              acc_rx_k_q <= acc_rx_k_q + 10'd1;
            end
          end
        end

        W_ACCUM_FLUSH: begin
          accum_cyc_q <= accum_cyc_q + 32'd1;
          ci_base_q <= ci_base_q + {2'd0, ci_cnt_q};
          ci_cnt_q  <= calc_cnt(cin_q, ci_base_q + {2'd0, ci_cnt_q}, ci_step_c);
          st_q <= W_WAIT_LOAD;
        end

        W_OUT_READY: begin
          if (group_out_done) begin
            if (is_last_co_c) begin
              st_q <= W_DONE;
            end else begin
              co_base_q <= co_base_q + {2'd0, co_cnt_q};
              co_cnt_q  <= calc_cnt(cout_q, co_base_q + {2'd0, co_cnt_q}, 3'd4);
              ci_base_q <= 5'd0;
              ci_cnt_q  <= calc_cnt(cin_q, 5'd0, ci_step_c);
              st_q <= W_WAIT_LOAD;
            end
          end
        end

        W_DONE: begin
          if (!task_start) st_q <= W_IDLE;
        end

        default: st_q <= W_IDLE;
      endcase
    end
  end

endmodule
