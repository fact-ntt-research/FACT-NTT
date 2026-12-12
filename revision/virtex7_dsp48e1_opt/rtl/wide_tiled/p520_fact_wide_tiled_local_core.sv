module p520_fact_wide_tiled_local_core #(
  parameter int unsigned R = 512,
  parameter int unsigned LANES = 16,
  parameter int unsigned IN_W = 4,
  parameter bit OUTPUT_RESIDUE_ONLY = 1'b0,
  parameter bit PRODUCT_STORE_DEPTH8 = 1'b1,
  parameter bit USE_PRODUCT32_STREAM = 1'b1,
  parameter bit PRODUCT32_USE_PACKED_FIFO = 1'b1,
  parameter bit PRODUCT32_RESET_DATA_ARRAYS = 1'b1,
  parameter bit PRODUCT32_INPUT_PIPELINE = 1'b1,
  parameter bit PRODUCT_READY_CLEAR_ON_ACCUM = 1'b1,
  parameter bit TRANSFORM_J_MUL_TIGHT = 1'b0,
  parameter bit TRANSFORM_TWIDDLE_PREFETCH_STAGE = 1'b1,
  parameter bit TERMINAL_INPUT_PIPELINE = 1'b1,
  parameter bit TERMINAL_RESET_DATA_ARRAYS = 1'b1,
  parameter bit RESET_WR_PIPE_DATA = 1'b1,
  parameter bit FACT_AREA_TRIM_CTRL = 1'b1,
  parameter bit FACT_AREA_TRIM_CORE_DATA = FACT_AREA_TRIM_CTRL,
  parameter bit FACT_AREA_TRIM_STEP_DATA = FACT_AREA_TRIM_CTRL,
  parameter string DIRECT_STAGE0_RAM_STYLE = "block",
  parameter int unsigned CIN_MAX = 4,
  parameter int unsigned COUT_MAX = 4,
  parameter int unsigned GROUP_W = $clog2(R / LANES),
  parameter int unsigned PAIR_W = $clog2((2 * R) / (2 * LANES)),
  parameter int unsigned OUT_BATCHES = R / (2 * LANES)
) (
  input  logic                            clk,
  input  logic                            rst,
  input  logic [8:0]                      cfg_nh,
  input  logic [2:0]                      cfg_cin_tile,
  input  logic [2:0]                      cfg_cout_tile,
  // Dual LANES-wide preload ports (simultaneous X + H)
  input  logic                            x_preload_valid,
  input  logic [1:0]                      x_preload_cin,
  input  logic [GROUP_W-1:0]              x_preload_group,
  input  logic [LANES*IN_W-1:0]           x_preload_data_vec,
  input  logic                            h_preload_valid,
  input  logic [1:0]                      h_preload_cin,
  input  logic [1:0]                      h_preload_cout,
  input  logic [GROUP_W-1:0]              h_preload_group,
  input  logic [LANES*IN_W-1:0]           h_preload_data_vec,
  input  logic [3:0]                      h_cout_ready,
  input  logic                            start,
  output logic                            busy,
  output logic                            done,
  output logic                            cfg_error,
  output logic [3:0]                      error_code,
  output logic [31:0]                     wall_cycles,
  output logic [31:0]                     core_compute_cycles,
  // 2*LANES-wide contiguous readout port (signed 32b when OUTPUT_RESIDUE_ONLY=0, or 19b residue when 1)
  input  logic                            y_read_en,
  input  logic [1:0]                      y_read_cout,
  input  logic [PAIR_W-1:0]               y_read_pair,
  output logic                            y_read_valid,
  output logic [2*LANES*32-1:0]           y_read_data_vec,
  output logic [2*LANES*19-1:0]           y_read_res_vec,
  output logic [3:0][OUT_BATCHES-1:0]     out_batch_ready
);

  import ntt46_p520_ntt46_mrec_arith_pkg::*;
  import ntt46_p520_ntt46_mrec_params_pkg::*;

  localparam int unsigned N = 2 * R;
  localparam int unsigned CIN_SLOTS = (CIN_MAX <= 1) ? 1 : ((CIN_MAX <= 2) ? 2 : 4);
  localparam int unsigned COUT_SLOTS = (COUT_MAX <= 1) ? 1 : ((COUT_MAX <= 2) ? 2 : 4);
  localparam int unsigned Y_DEPTH = COUT_SLOTS * OUT_BATCHES;
  localparam int unsigned Y_HALF_DEPTH = Y_DEPTH / 2;
  localparam int unsigned LOAD16_BATCHES = R / LANES;
  localparam int unsigned LOG2_R = $clog2(R);
  localparam bit HAS_RADIX2_FIRST = LOG2_R[0];
  localparam int unsigned EXT_STAGE0_STORE_DEPTH = HAS_RADIX2_FIRST ? (R / (2 * LANES)) : (R / (4 * LANES));
  localparam int unsigned X_STAGE0_DEPTH = CIN_SLOTS * EXT_STAGE0_STORE_DEPTH;
  localparam int unsigned H_STAGE0_DEPTH = COUT_SLOTS * CIN_SLOTS * EXT_STAGE0_STORE_DEPTH;
  localparam int unsigned X_STAGE0_ADDR_W = $clog2(X_STAGE0_DEPTH);
  localparam int unsigned H_STAGE0_ADDR_W = $clog2(H_STAGE0_DEPTH);
  localparam int unsigned OUT_BATCH_W = $clog2(OUT_BATCHES);
  localparam int unsigned PRELOAD_TWIST_META_LAT = 4;
  localparam int unsigned RES_W = $bits(mrec_res_t);
  localparam int unsigned OUT_WORD_W = LANES * RES_W;
  localparam int unsigned STAGE_WORD_W = 4 * RES_W;
  localparam int unsigned K_NINV = (MREC_P - 1) / R;
  localparam int unsigned OMEGA_N = (R == 512) ? MREC_OMEGA_1024 :
                                    ((R == 256) ? MREC_OMEGA_512 : MREC_OMEGA_256);

  typedef logic [OUT_WORD_W-1:0] out_word_t;

  typedef enum logic [4:0] {
    S_IDLE,
    S_START_EVEN,
    S_WAIT_EVEN,
    S_DRAIN_AFTER_EVEN,
    S_START_ODD,
    S_WAIT_ODD,
    S_DRAIN_NEXT_CH,
    S_DRAIN_TAIL,
    S_START_INV,
    S_WAIT_INV,
    S_NEXT_COUT,
    S_DONE
  } state_t;

  state_t state_q, state_d;

  logic [7:0] wait_q, wait_d;
  logic [1:0] ch_q, ch_d;
  logic [1:0] cout_q, cout_d;
  logic [2:0] cfg_cin_q, cfg_cin_d;
  logic [2:0] cfg_cout_q, cfg_cout_d;
  logic [8:0] cfg_nh_q, cfg_nh_d;
  logic cfg_error_q, cfg_error_d;
  logic [3:0] error_code_q, error_code_d;
  logic [31:0] total_cycles_q, total_cycles_d;
  logic [31:0] core_compute_cycles_q, core_compute_cycles_d;
  logic [4:0] final_count_q;
  logic [3:0][OUT_BATCHES-1:0] batch_ready_q;

  (* ram_style = "distributed" *) out_word_t out_low0_even_mem  [0:Y_HALF_DEPTH-1];
  (* ram_style = "distributed" *) out_word_t out_low0_odd_mem   [0:Y_HALF_DEPTH-1];
  (* ram_style = "distributed" *) out_word_t out_low1_even_mem  [0:Y_HALF_DEPTH-1];
  (* ram_style = "distributed" *) out_word_t out_low1_odd_mem   [0:Y_HALF_DEPTH-1];
  (* ram_style = "distributed" *) out_word_t out_high0_even_mem [0:Y_HALF_DEPTH-1];
  (* ram_style = "distributed" *) out_word_t out_high0_odd_mem  [0:Y_HALF_DEPTH-1];
  (* ram_style = "distributed" *) out_word_t out_high1_even_mem [0:Y_HALF_DEPTH-1];
  (* ram_style = "distributed" *) out_word_t out_high1_odd_mem  [0:Y_HALF_DEPTH-1];

  (* rom_style = "distributed" *) mrec_res_t psi_lane_rom   [0:LANES-1][0:LOAD16_BATCHES-1];
  (* rom_style = "distributed" *) mrec_res_t psi_h_lane_rom [0:LANES-1][0:LOAD16_BATCHES-1];

  initial begin
    mrec_res_t cur;
    cur = mrec_res_t'(1);
    for (int i = 0; i < R; i++) begin
      psi_lane_rom[i % LANES][i / LANES]   = cur;
      psi_h_lane_rom[i % LANES][i / LANES] = cur;
      cur = mod_mul(cur, mrec_res_t'(OMEGA_N));
    end
  end

  function automatic logic valid_124(input logic [2:0] v);
    return (v == 3'd1) || (v == 3'd2) || (v == 3'd4);
  endfunction

  function automatic int unsigned y_half_addr(input logic [1:0] co, input int unsigned half_batch);
    return (int'(co) * (OUT_BATCHES / 2)) + half_batch;
  endfunction

  function automatic int unsigned x_stage0_addr(input logic [1:0] ch, input int unsigned batch_idx);
    return (int'(ch) * EXT_STAGE0_STORE_DEPTH) + batch_idx;
  endfunction

  function automatic int unsigned h_stage0_addr(input logic [1:0] co, input logic [1:0] ch, input int unsigned batch_idx);
    return (((int'(co) * CIN_SLOTS) + int'(ch)) * EXT_STAGE0_STORE_DEPTH) + batch_idx;
  endfunction

  // Exact signed IN_W-bit -> residue mod P (0 DSPs)
  function automatic mrec_res_t sin_to_res(input logic signed [IN_W-1:0] v);
    logic signed [RES_W:0] ext;
    ext = {{(RES_W + 1 - IN_W){v[IN_W-1]}}, v};
    if (v < 0) return mrec_res_t'(MREC_P + ext);
    return mrec_res_t'(ext);
  endfunction

  // Exact signed IN_W-bit * R^{-1} mod P using R^{-1} == -K_NINV (mod P)
  // Note: max |v| * K_NINV <= 128 * ((P-1)/128) = P - 1 < P -> ZERO modulo reduction, 0 DSPs!
  function automatic mrec_res_t sin_to_h_scaled_res(input logic signed [IN_W-1:0] v);
    logic [IN_W:0] mag;
    (* use_dsp = "no" *) logic [RES_W:0] prod;
    if (v == 0) begin
      return '0;
    end else if (v < 0) begin
      mag = -v;
      prod = mag * K_NINV;
      return prod[RES_W-1:0];
    end else begin
      mag = v;
      prod = mag * K_NINV;
      return mrec_res_t'(MREC_P - prod[RES_W-1:0]);
    end
  endfunction

  function automatic int unsigned drain_wait_for(input logic [2:0] cin_v);
    if (R == 512) return 18;
    if (R == 256) return 17;
    if (R == 128) return 16;
    return 32;
  endfunction

  function automatic int unsigned direct_even_wait(input logic [2:0] cin_v);
    if (R == 128) return 8;
    return 9;
  endfunction

  function automatic int unsigned direct_tail_wait(input logic [2:0] cin_v, input logic [2:0] cout_v);
    if (R == 128) begin
      if ((cout_v == 3'd1) && (cin_v <= 3'd2)) return 0;
      return 16;
    end
    if ((cout_v > 3'd1) && (cin_v == 3'd1)) return drain_wait_for(cin_v);
    return 0;
  endfunction

  function automatic logic last_channel(input logic [1:0] ch, input logic [2:0] cin_v);
    return ({1'b0, ch} + 3'd1) >= cin_v;
  endfunction

  function automatic logic last_cout(input logic [1:0] co, input logic [2:0] cout_v);
    return ({1'b0, co} + 3'd1) >= cout_v;
  endfunction

  logic core_ext_stage0_rd_en;
  logic [OUT_BATCH_W-1:0] core_ext_stage0_rd_batch;
  mrec_res_t core_plus16_zero [0:LANES-1];
  mrec_res_t core_ext_plus_y0 [0:LANES-1], core_ext_plus_y1 [0:LANES-1], core_ext_plus_y2 [0:LANES-1], core_ext_plus_y3 [0:LANES-1];
  mrec_res_t core_ext_minus_y0 [0:LANES-1], core_ext_minus_y1 [0:LANES-1], core_ext_minus_y2 [0:LANES-1], core_ext_minus_y3 [0:LANES-1];
  logic core_start, core_run_forward, core_fwd_odd, core_clear;
  logic core_busy, core_done, core_out_valid;
  logic [OUT_BATCH_W-1:0] core_out_batch;
  logic [15:0] core_cycles;
  mrec_res_t low_y0 [0:LANES-1], high_y0 [0:LANES-1], low_y1 [0:LANES-1], high_y1 [0:LANES-1];

  for (genvar z = 0; z < LANES; z++) begin : g_zero_load16
    assign core_plus16_zero[z] = '0;
  end

  ntt46_p520_ntt46_fact_top_prod_load16 #(
    .R(R),
    .LANES(LANES),
    .PRODUCT_STORE_DEPTH8(PRODUCT_STORE_DEPTH8),
    .USE_PRODUCT32_STREAM(USE_PRODUCT32_STREAM),
    .PRODUCT32_USE_PACKED_FIFO(PRODUCT32_USE_PACKED_FIFO),
    .PRODUCT32_RESET_DATA_ARRAYS(PRODUCT32_RESET_DATA_ARRAYS),
    .PRODUCT32_INPUT_PIPELINE(PRODUCT32_INPUT_PIPELINE),
    .PRODUCT_READY_CLEAR_ON_ACCUM(PRODUCT_READY_CLEAR_ON_ACCUM),
    .TRANSFORM_J_USE_DSP(1'b1),
    .TRANSFORM_J_MUL_TIGHT(TRANSFORM_J_MUL_TIGHT),
    .TRANSFORM_TWIDDLE_PREFETCH_STAGE(TRANSFORM_TWIDDLE_PREFETCH_STAGE),
    .TERMINAL_INPUT_PIPELINE(TERMINAL_INPUT_PIPELINE),
    .TERMINAL_RESET_DATA_ARRAYS(TERMINAL_RESET_DATA_ARRAYS),
    .RESET_WR_PIPE_DATA(RESET_WR_PIPE_DATA),
    .FACT_AREA_TRIM_CTRL(FACT_AREA_TRIM_CTRL),
    .FACT_AREA_TRIM_CORE_DATA(FACT_AREA_TRIM_CORE_DATA),
    .FACT_AREA_TRIM_STEP_DATA(FACT_AREA_TRIM_STEP_DATA),
    .FACT_EXT_STAGE0_ENABLE(1'b1),
    .ENABLE_DEBUG_OUTPUTS(1'b0)
  ) u_prod (
    .clk(clk), .rst(rst),
    .load_en(1'b0), .load_idx('0), .plus_load_data('0), .minus_load_data('0),
    .load16_en(1'b0), .load16_idx('0), .plus_load16_data(core_plus16_zero), .minus_load16_data(core_plus16_zero),
    .ext_stage0_rd_en(core_ext_stage0_rd_en),
    .ext_stage0_rd_batch(core_ext_stage0_rd_batch),
    .ext_stage0_plus_y0(core_ext_plus_y0), .ext_stage0_plus_y1(core_ext_plus_y1),
    .ext_stage0_plus_y2(core_ext_plus_y2), .ext_stage0_plus_y3(core_ext_plus_y3),
    .ext_stage0_minus_y0(core_ext_minus_y0), .ext_stage0_minus_y1(core_ext_minus_y1),
    .ext_stage0_minus_y2(core_ext_minus_y2), .ext_stage0_minus_y3(core_ext_minus_y3),
    .start(core_start), .run_forward(core_run_forward),
    .forward_product_odd(core_fwd_odd), .forward_clear_accum(core_clear),
    .busy(core_busy), .done(core_done), .compute_cycles(core_cycles),
    .out_valid(core_out_valid), .out_batch(core_out_batch),
    .low_y0(low_y0), .high_y0(high_y0), .low_y1(low_y1), .high_y1(high_y1)
  );

  logic [3:0] x_stage0_wr_en_c [0:LANES-1], h_stage0_wr_en_c [0:LANES-1];
  logic [X_STAGE0_ADDR_W-1:0] x_stage0_wr_addr_c [0:LANES-1], x_stage0_rd_addr_c [0:LANES-1];
  logic [H_STAGE0_ADDR_W-1:0] h_stage0_wr_addr_c [0:LANES-1], h_stage0_rd_addr_c [0:LANES-1];
  mrec_res_t x_stage0_wr_data_c [0:LANES-1][0:3], x_stage0_odd_wr_data_c [0:LANES-1][0:3];
  mrec_res_t h_stage0_wr_data_c [0:LANES-1][0:3], h_stage0_odd_wr_data_c [0:LANES-1][0:3];
  logic [STAGE_WORD_W-1:0] x_stage0_rd_word [0:LANES-1], x_stage0_odd_rd_word [0:LANES-1];
  logic [STAGE_WORD_W-1:0] h_stage0_rd_word [0:LANES-1], h_stage0_odd_rd_word [0:LANES-1];

  ntt46_p520_ntt46_zest_slot16_store_sameaddr #(.DEPTH(X_STAGE0_DEPTH), .ADDR_W(X_STAGE0_ADDR_W), .LANES(LANES), .RAM_STYLE(DIRECT_STAGE0_RAM_STYLE)) u_x_stage0_even (
    .clk(clk), .wr_en(x_stage0_wr_en_c), .wr_addr(x_stage0_wr_addr_c), .wr_data(x_stage0_wr_data_c),
    .rd_en(core_ext_stage0_rd_en), .rd_addr(x_stage0_rd_addr_c), .rd_word(x_stage0_rd_word)
  );
  ntt46_p520_ntt46_zest_slot16_store_sameaddr #(.DEPTH(X_STAGE0_DEPTH), .ADDR_W(X_STAGE0_ADDR_W), .LANES(LANES), .RAM_STYLE(DIRECT_STAGE0_RAM_STYLE)) u_x_stage0_odd (
    .clk(clk), .wr_en(x_stage0_wr_en_c), .wr_addr(x_stage0_wr_addr_c), .wr_data(x_stage0_odd_wr_data_c),
    .rd_en(core_ext_stage0_rd_en), .rd_addr(x_stage0_rd_addr_c), .rd_word(x_stage0_odd_rd_word)
  );
  ntt46_p520_ntt46_zest_slot16_store_sameaddr #(.DEPTH(H_STAGE0_DEPTH), .ADDR_W(H_STAGE0_ADDR_W), .LANES(LANES), .RAM_STYLE(DIRECT_STAGE0_RAM_STYLE)) u_h_stage0_even (
    .clk(clk), .wr_en(h_stage0_wr_en_c), .wr_addr(h_stage0_wr_addr_c), .wr_data(h_stage0_wr_data_c),
    .rd_en(core_ext_stage0_rd_en), .rd_addr(h_stage0_rd_addr_c), .rd_word(h_stage0_rd_word)
  );
  ntt46_p520_ntt46_zest_slot16_store_sameaddr #(.DEPTH(H_STAGE0_DEPTH), .ADDR_W(H_STAGE0_ADDR_W), .LANES(LANES), .RAM_STYLE(DIRECT_STAGE0_RAM_STYLE)) u_h_stage0_odd (
    .clk(clk), .wr_en(h_stage0_wr_en_c), .wr_addr(h_stage0_wr_addr_c), .wr_data(h_stage0_odd_wr_data_c),
    .rd_en(core_ext_stage0_rd_en), .rd_addr(h_stage0_rd_addr_c), .rd_word(h_stage0_odd_rd_word)
  );

  logic x_preload_accept_c, h_preload_accept_c;
  mrec_res_t x_preload_res_c [0:LANES-1], h_preload_res_c [0:LANES-1];
  logic x_preload_twist_valid [0:LANES-1], h_preload_twist_valid [0:LANES-1];
  mrec_res_t x_preload_twist_res [0:LANES-1], h_preload_twist_res [0:LANES-1];

  logic x_meta_valid_q [0:PRELOAD_TWIST_META_LAT], h_meta_valid_q [0:PRELOAD_TWIST_META_LAT];
  logic [1:0] x_meta_cin_q [0:PRELOAD_TWIST_META_LAT], h_meta_cin_q [0:PRELOAD_TWIST_META_LAT], h_meta_cout_q [0:PRELOAD_TWIST_META_LAT];
  logic [GROUP_W-1:0] x_meta_group_q [0:PRELOAD_TWIST_META_LAT], h_meta_group_q [0:PRELOAD_TWIST_META_LAT];
  mrec_res_t x_meta_res_q [0:PRELOAD_TWIST_META_LAT][0:LANES-1], h_meta_res_q [0:PRELOAD_TWIST_META_LAT][0:LANES-1];
  mrec_res_t x_pre_psi_q [0:LANES-1], h_pre_psi_q [0:LANES-1];

  assign x_preload_accept_c = x_preload_valid && !busy && (int'(x_preload_cin) < CIN_SLOTS);
  assign h_preload_accept_c = h_preload_valid && (!busy || (h_preload_cout > cout_q)) &&
                              (int'(h_preload_cin) < CIN_SLOTS) && (int'(h_preload_cout) < COUT_SLOTS);

  for (genvar lane = 0; lane < LANES; lane++) begin : g_preload_twist
    logic signed [IN_W-1:0] x_sin_c, h_sin_c;
    assign x_sin_c = $signed(x_preload_data_vec[(lane * IN_W) +: IN_W]);
    assign h_sin_c = $signed(h_preload_data_vec[(lane * IN_W) +: IN_W]);
    assign x_preload_res_c[lane] = sin_to_res(x_sin_c);
    assign h_preload_res_c[lane] = sin_to_h_scaled_res(h_sin_c);

    ntt46_p520_ntt46_mrec_modmul_pipe #(.EXTRA_STAGE(1'b1)) u_x_preload_twist_mul (
      .clk(clk), .rst(rst), .in_valid(x_meta_valid_q[0]),
      .a_in(x_meta_res_q[0][lane]), .b_in(x_pre_psi_q[lane]),
      .out_valid(x_preload_twist_valid[lane]), .p_out(x_preload_twist_res[lane])
    );
    ntt46_p520_ntt46_mrec_modmul_pipe #(.EXTRA_STAGE(1'b1)) u_h_preload_twist_mul (
      .clk(clk), .rst(rst), .in_valid(h_meta_valid_q[0]),
      .a_in(h_meta_res_q[0][lane]), .b_in(h_pre_psi_q[lane]),
      .out_valid(h_preload_twist_valid[lane]), .p_out(h_preload_twist_res[lane])
    );
  end

  logic x_store_valid_c, h_store_valid_c;
  out_word_t out_low0_pack_c, out_low1_pack_c, out_high0_pack_c, out_high1_pack_c;
  out_word_t out_word_even_c, out_word_odd_c;
  out_word_t out_word_even_q, out_word_odd_q;
  logic y_read_valid_c, y_rd_v0_q, y_rd_v1_q, y_read_valid_q;
  logic [1:0] y_rd_cout_q;
  logic [PAIR_W-1:0] y_rd_pair_q;
  logic [2*LANES*32-1:0] y_read_data_vec_q;
  logic [2*LANES*19-1:0] y_read_res_vec_q;

  always_comb begin
    int unsigned x_addr_i, x_slot_i, h_addr_i, h_slot_i;
    x_store_valid_c = x_meta_valid_q[PRELOAD_TWIST_META_LAT] && x_preload_twist_valid[0];
    h_store_valid_c = h_meta_valid_q[PRELOAD_TWIST_META_LAT] && h_preload_twist_valid[0];
    x_addr_i = int'(x_meta_group_q[PRELOAD_TWIST_META_LAT]) % EXT_STAGE0_STORE_DEPTH;
    x_slot_i = int'(x_meta_group_q[PRELOAD_TWIST_META_LAT]) / EXT_STAGE0_STORE_DEPTH;
    h_addr_i = int'(h_meta_group_q[PRELOAD_TWIST_META_LAT]) % EXT_STAGE0_STORE_DEPTH;
    h_slot_i = int'(h_meta_group_q[PRELOAD_TWIST_META_LAT]) / EXT_STAGE0_STORE_DEPTH;

    for (int lane = 0; lane < LANES; lane++) begin
      x_stage0_wr_en_c[lane] = 4'b0000;
      h_stage0_wr_en_c[lane] = 4'b0000;
      x_stage0_wr_addr_c[lane] = X_STAGE0_ADDR_W'(x_stage0_addr(x_meta_cin_q[PRELOAD_TWIST_META_LAT], x_addr_i));
      h_stage0_wr_addr_c[lane] = H_STAGE0_ADDR_W'(h_stage0_addr(h_meta_cout_q[PRELOAD_TWIST_META_LAT], h_meta_cin_q[PRELOAD_TWIST_META_LAT], h_addr_i));
      x_stage0_rd_addr_c[lane] = X_STAGE0_ADDR_W'(x_stage0_addr(ch_q, int'(core_ext_stage0_rd_batch)));
      h_stage0_rd_addr_c[lane] = H_STAGE0_ADDR_W'(h_stage0_addr(cout_q, ch_q, int'(core_ext_stage0_rd_batch)));
      for (int slot = 0; slot < 4; slot++) begin
        x_stage0_wr_data_c[lane][slot] = '0;
        x_stage0_odd_wr_data_c[lane][slot] = '0;
        h_stage0_wr_data_c[lane][slot] = '0;
        h_stage0_odd_wr_data_c[lane][slot] = '0;
      end
      if (x_store_valid_c) begin
        x_stage0_wr_en_c[lane][x_slot_i] = 1'b1;
        x_stage0_wr_data_c[lane][x_slot_i] = x_meta_res_q[PRELOAD_TWIST_META_LAT][lane];
        x_stage0_odd_wr_data_c[lane][x_slot_i] = x_preload_twist_res[lane];
      end
      if (h_store_valid_c) begin
        h_stage0_wr_en_c[lane][h_slot_i] = 1'b1;
        h_stage0_wr_data_c[lane][h_slot_i] = h_meta_res_q[PRELOAD_TWIST_META_LAT][lane];
        h_stage0_odd_wr_data_c[lane][h_slot_i] = h_preload_twist_res[lane];
      end
    end

    for (int lane = 0; lane < LANES; lane++) begin
      logic [STAGE_WORD_W-1:0] x_word_c, h_word_c;
      x_word_c = core_fwd_odd ? x_stage0_odd_rd_word[lane] : x_stage0_rd_word[lane];
      h_word_c = core_fwd_odd ? h_stage0_odd_rd_word[lane] : h_stage0_rd_word[lane];
      core_ext_plus_y0[lane]  = mrec_res_t'(x_word_c[0 +: RES_W]);
      core_ext_plus_y1[lane]  = mrec_res_t'(x_word_c[RES_W +: RES_W]);
      core_ext_plus_y2[lane]  = HAS_RADIX2_FIRST ? '0 : mrec_res_t'(x_word_c[(2 * RES_W) +: RES_W]);
      core_ext_plus_y3[lane]  = HAS_RADIX2_FIRST ? '0 : mrec_res_t'(x_word_c[(3 * RES_W) +: RES_W]);
      core_ext_minus_y0[lane] = mrec_res_t'(h_word_c[0 +: RES_W]);
      core_ext_minus_y1[lane] = mrec_res_t'(h_word_c[RES_W +: RES_W]);
      core_ext_minus_y2[lane] = HAS_RADIX2_FIRST ? '0 : mrec_res_t'(h_word_c[(2 * RES_W) +: RES_W]);
      core_ext_minus_y3[lane] = HAS_RADIX2_FIRST ? '0 : mrec_res_t'(h_word_c[(3 * RES_W) +: RES_W]);
    end

    y_read_valid_c = y_read_en && ({1'b0, y_read_cout} < cfg_cout_q);
    out_word_even_c = '0;
    out_word_odd_c  = '0;
    if (y_rd_v0_q) begin
      unique case (y_rd_pair_q[PAIR_W-1:PAIR_W-2])
        2'd0: begin
          out_word_even_c = out_low0_even_mem[y_half_addr(y_rd_cout_q, int'(y_rd_pair_q[PAIR_W-3:0]))];
          out_word_odd_c  = out_low0_odd_mem[y_half_addr(y_rd_cout_q, int'(y_rd_pair_q[PAIR_W-3:0]))];
        end
        2'd1: begin
          out_word_even_c = out_low1_even_mem[y_half_addr(y_rd_cout_q, int'(y_rd_pair_q[PAIR_W-3:0]))];
          out_word_odd_c  = out_low1_odd_mem[y_half_addr(y_rd_cout_q, int'(y_rd_pair_q[PAIR_W-3:0]))];
        end
        2'd2: begin
          out_word_even_c = out_high0_even_mem[y_half_addr(y_rd_cout_q, int'(y_rd_pair_q[PAIR_W-3:0]))];
          out_word_odd_c  = out_high0_odd_mem[y_half_addr(y_rd_cout_q, int'(y_rd_pair_q[PAIR_W-3:0]))];
        end
        2'd3: begin
          out_word_even_c = out_high1_even_mem[y_half_addr(y_rd_cout_q, int'(y_rd_pair_q[PAIR_W-3:0]))];
          out_word_odd_c  = out_high1_odd_mem[y_half_addr(y_rd_cout_q, int'(y_rd_pair_q[PAIR_W-3:0]))];
        end
      endcase
    end

    out_low0_pack_c = '0; out_low1_pack_c = '0; out_high0_pack_c = '0; out_high1_pack_c = '0;
    for (int lane = 0; lane < LANES; lane++) begin
      out_low0_pack_c[(lane * RES_W) +: RES_W]  = low_y0[lane];
      out_low1_pack_c[(lane * RES_W) +: RES_W]  = low_y1[lane];
      out_high0_pack_c[(lane * RES_W) +: RES_W] = high_y0[lane];
      out_high1_pack_c[(lane * RES_W) +: RES_W] = high_y1[lane];
    end

    state_d = state_q; wait_d = wait_q; ch_d = ch_q; cout_d = cout_q;
    cfg_cin_d = cfg_cin_q; cfg_cout_d = cfg_cout_q; cfg_nh_d = cfg_nh_q;
    cfg_error_d = cfg_error_q; error_code_d = error_code_q;
    total_cycles_d = total_cycles_q; core_compute_cycles_d = core_compute_cycles_q;
    core_start = 1'b0; core_run_forward = 1'b1; core_fwd_odd = 1'b0; core_clear = 1'b0; done = 1'b0;

    if ((state_q != S_IDLE) && (state_q != S_DONE) && (total_cycles_q != 32'hffff_ffff))
      total_cycles_d = total_cycles_q + 32'd1;

    unique case (state_q)
      S_IDLE: begin
        wait_d = '0; ch_d = '0; cout_d = '0;
        if (start) begin
          total_cycles_d = '0; core_compute_cycles_d = '0;
          cfg_error_d = 1'b0; error_code_d = 4'd0;
          cfg_nh_d = cfg_nh; cfg_cin_d = cfg_cin_tile; cfg_cout_d = cfg_cout_tile;
          if ((cfg_nh == 9'd0) || (int'(cfg_nh) >= R) || !valid_124(cfg_cin_tile) || !valid_124(cfg_cout_tile)) begin
            cfg_error_d = 1'b1; error_code_d = 4'd1; state_d = S_DONE;
          end else begin
            state_d = S_START_EVEN;
          end
        end
      end
      S_START_EVEN: begin core_start = 1'b1; core_clear = (ch_q == 2'd0); state_d = S_WAIT_EVEN; end
      S_WAIT_EVEN: begin
        core_clear = (ch_q == 2'd0);
        if (core_done) begin core_compute_cycles_d = core_compute_cycles_q + core_cycles; wait_d = '0; state_d = S_DRAIN_AFTER_EVEN; end
      end
      S_DRAIN_AFTER_EVEN: begin
        core_clear = (ch_q == 2'd0);
        if (wait_q >= (direct_even_wait(cfg_cin_q) - 1)) begin wait_d = '0; state_d = S_START_ODD; end
        else wait_d = wait_q + 1'b1;
      end
      S_START_ODD: begin core_start = 1'b1; core_fwd_odd = 1'b1; core_clear = (ch_q == 2'd0); state_d = S_WAIT_ODD; end
      S_WAIT_ODD: begin
        core_fwd_odd = 1'b1; core_clear = (ch_q == 2'd0);
        if (core_done) begin
          core_compute_cycles_d = core_compute_cycles_q + core_cycles; wait_d = '0;
          if (last_channel(ch_q, cfg_cin_q))
            state_d = (direct_tail_wait(cfg_cin_q, cfg_cout_q) == 0) ? S_START_INV : S_DRAIN_TAIL;
          else state_d = S_DRAIN_NEXT_CH;
        end
      end
      S_DRAIN_NEXT_CH: begin
        core_fwd_odd = 1'b1; core_clear = (ch_q == 2'd0);
        if (wait_q >= (direct_even_wait(cfg_cin_q) - 1)) begin wait_d = '0; ch_d = ch_q + 1'b1; state_d = S_START_EVEN; end
        else wait_d = wait_q + 1'b1;
      end
      S_DRAIN_TAIL: begin
        core_fwd_odd = 1'b1; core_clear = (cfg_cin_q == 3'd1);
        if (wait_q >= (direct_tail_wait(cfg_cin_q, cfg_cout_q) - 1)) begin wait_d = '0; state_d = S_START_INV; end
        else wait_d = wait_q + 1'b1;
      end
      S_START_INV: begin core_start = 1'b1; core_run_forward = 1'b0; core_fwd_odd = 1'b1; core_clear = (cfg_cin_q == 3'd1); state_d = S_WAIT_INV; end
      S_WAIT_INV: begin
        core_run_forward = 1'b0; core_fwd_odd = 1'b1; core_clear = (cfg_cin_q == 3'd1);
        if (core_done && (final_count_q == OUT_BATCHES)) begin
          core_compute_cycles_d = core_compute_cycles_q + core_cycles;
          state_d = S_NEXT_COUT;
        end
      end
      S_NEXT_COUT: begin
        if (last_cout(cout_q, cfg_cout_q)) state_d = S_DONE;
        else if (h_cout_ready[cout_q + 2'd1]) begin cout_d = cout_q + 1'b1; ch_d = '0; state_d = S_START_EVEN; end
      end
      S_DONE: begin done = 1'b1; if (!start) state_d = S_IDLE; end
      default: state_d = S_IDLE;
    endcase
  end

  assign busy = (state_q != S_IDLE) && (state_q != S_DONE);
  assign cfg_error = cfg_error_q;
  assign error_code = error_code_q;
  assign wall_cycles = total_cycles_q;
  assign core_compute_cycles = core_compute_cycles_q;
  assign y_read_valid = y_read_valid_q;
  assign y_read_data_vec = y_read_data_vec_q;
  assign y_read_res_vec = y_read_res_vec_q;
  assign out_batch_ready = batch_ready_q;

  always_ff @(posedge clk) begin
    if (rst) begin
      state_q <= S_IDLE; wait_q <= '0; ch_q <= '0; cout_q <= '0;
      cfg_cin_q <= 3'd1; cfg_cout_q <= 3'd1; cfg_nh_q <= '0;
      cfg_error_q <= 1'b0; error_code_q <= '0; total_cycles_q <= '0; core_compute_cycles_q <= '0;
    end else begin
      state_q <= state_d; wait_q <= wait_d; ch_q <= ch_d; cout_q <= cout_d;
      cfg_cin_q <= cfg_cin_d; cfg_cout_q <= cfg_cout_d; cfg_nh_q <= cfg_nh_d;
      cfg_error_q <= cfg_error_d; error_code_q <= error_code_d;
      total_cycles_q <= total_cycles_d; core_compute_cycles_q <= core_compute_cycles_d;
    end
  end

  always_ff @(posedge clk) begin
    if (rst) begin
      for (int pidx = 0; pidx <= PRELOAD_TWIST_META_LAT; pidx++) begin
        x_meta_valid_q[pidx] <= 1'b0; h_meta_valid_q[pidx] <= 1'b0;
      end
    end else begin
      x_meta_valid_q[0] <= x_preload_accept_c; x_meta_cin_q[0] <= x_preload_cin; x_meta_group_q[0] <= x_preload_group;
      h_meta_valid_q[0] <= h_preload_accept_c; h_meta_cin_q[0] <= h_preload_cin; h_meta_cout_q[0] <= h_preload_cout; h_meta_group_q[0] <= h_preload_group;
      for (int lane = 0; lane < LANES; lane++) begin
        x_meta_res_q[0][lane] <= x_preload_res_c[lane];
        h_meta_res_q[0][lane] <= h_preload_res_c[lane];
        x_pre_psi_q[lane]     <= psi_lane_rom[lane][x_preload_group];
        h_pre_psi_q[lane]     <= psi_h_lane_rom[lane][h_preload_group];
      end
      for (int pidx = 1; pidx <= PRELOAD_TWIST_META_LAT; pidx++) begin
        x_meta_valid_q[pidx] <= x_meta_valid_q[pidx-1]; x_meta_cin_q[pidx] <= x_meta_cin_q[pidx-1]; x_meta_group_q[pidx] <= x_meta_group_q[pidx-1];
        h_meta_valid_q[pidx] <= h_meta_valid_q[pidx-1]; h_meta_cin_q[pidx] <= h_meta_cin_q[pidx-1]; h_meta_cout_q[pidx] <= h_meta_cout_q[pidx-1]; h_meta_group_q[pidx] <= h_meta_group_q[pidx-1];
        for (int lane = 0; lane < LANES; lane++) begin
          x_meta_res_q[pidx][lane] <= x_meta_res_q[pidx-1][lane];
          h_meta_res_q[pidx][lane] <= h_meta_res_q[pidx-1][lane];
        end
      end
    end
  end

  always_ff @(posedge clk) begin
    if (rst || ((state_q == S_IDLE) && start)) begin
      batch_ready_q <= '0;
    end else if (core_out_valid) begin
      batch_ready_q[cout_q][core_out_batch] <= 1'b1;
    end
  end

  always_ff @(posedge clk) begin
    if (rst || (state_q == S_START_INV)) begin
      final_count_q <= '0;
    end else if (core_out_valid) begin
      final_count_q <= final_count_q + 1'b1;
      if (!core_out_batch[0]) begin
        out_low0_even_mem[y_half_addr(cout_q, int'(core_out_batch[OUT_BATCH_W-1:1]))]  <= out_low0_pack_c;
        out_low1_even_mem[y_half_addr(cout_q, int'(core_out_batch[OUT_BATCH_W-1:1]))]  <= out_low1_pack_c;
        out_high0_even_mem[y_half_addr(cout_q, int'(core_out_batch[OUT_BATCH_W-1:1]))] <= out_high0_pack_c;
        out_high1_even_mem[y_half_addr(cout_q, int'(core_out_batch[OUT_BATCH_W-1:1]))] <= out_high1_pack_c;
      end else begin
        out_low0_odd_mem[y_half_addr(cout_q, int'(core_out_batch[OUT_BATCH_W-1:1]))]   <= out_low0_pack_c;
        out_low1_odd_mem[y_half_addr(cout_q, int'(core_out_batch[OUT_BATCH_W-1:1]))]   <= out_low1_pack_c;
        out_high0_odd_mem[y_half_addr(cout_q, int'(core_out_batch[OUT_BATCH_W-1:1]))]  <= out_high0_pack_c;
        out_high1_odd_mem[y_half_addr(cout_q, int'(core_out_batch[OUT_BATCH_W-1:1]))]  <= out_high1_pack_c;
      end
    end
  end

  always_ff @(posedge clk) begin
    if (rst) begin
      y_rd_v0_q <= 1'b0;
      y_rd_cout_q <= '0;
      y_rd_pair_q <= '0;
      y_rd_v1_q <= 1'b0;
      out_word_even_q <= '0;
      out_word_odd_q <= '0;
      y_read_valid_q <= 1'b0;
      y_read_data_vec_q <= '0;
      y_read_res_vec_q <= '0;
    end else begin
      y_rd_v0_q <= y_read_valid_c;
      y_rd_cout_q <= y_read_cout;
      y_rd_pair_q <= y_read_pair;

      y_rd_v1_q <= y_rd_v0_q;
      if (y_rd_v0_q) begin
        out_word_even_q <= out_word_even_c;
        out_word_odd_q  <= out_word_odd_c;
      end

      y_read_valid_q <= y_rd_v1_q;
      if (y_rd_v1_q) begin
        for (int lane = 0; lane < LANES; lane++) begin
          mrec_res_t re, ro;
          re = mrec_res_t'(out_word_even_q[(lane * RES_W) +: RES_W]);
          ro = mrec_res_t'(out_word_odd_q[(lane * RES_W) +: RES_W]);
          y_read_res_vec_q[(lane * 19) +: 19]           <= {{(19 - RES_W){1'b0}}, re};
          y_read_res_vec_q[((LANES + lane) * 19) +: 19] <= {{(19 - RES_W){1'b0}}, ro};
          if (!OUTPUT_RESIDUE_ONLY) begin
            logic signed [RES_W-1:0] se, so;
            se = residue_to_signed(re);
            so = residue_to_signed(ro);
            y_read_data_vec_q[(lane * 32) +: 32]           <= {{(32 - RES_W){se[RES_W-1]}}, se};
            y_read_data_vec_q[((LANES + lane) * 32) +: 32] <= {{(32 - RES_W){so[RES_W-1]}}, so};
          end
        end
      end
    end
  end
endmodule
