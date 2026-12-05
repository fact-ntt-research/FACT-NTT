module ntt46_zero_pad_n1024_1x32_folded_conv_tile #(
  parameter string TWIDDLE_FWD_MEM =
    "./rom/zero_pad_p520_schedule/twiddle_fwd_1024.mem",
  parameter string TWIDDLE_INV_MEM =
    "./rom/zero_pad_p520_schedule/twiddle_inv_1024.mem"
) (
  input  logic                                 clk,
  input  logic                                 rst,
  input  logic                                 start,
  input  logic [2:0]                           cfg_cin,
  input  logic                                 x0_batch_load_en,
  input  logic [2:0]                           x0_batch_load_idx,
  input  logic [(4*32*ntt46_mrec_params_pkg::MREC_DATA_W)-1:0] x0_batch_load_data,
  output logic                                 reload_batch_req_valid,
  output logic                                 reload_batch_req_is_h,
  output logic [1:0]                           reload_batch_req_chan,
  output logic [2:0]                           reload_batch_req_idx,
  input  logic [(4*32*ntt46_mrec_params_pkg::MREC_DATA_W)-1:0] reload_batch_data,
  output logic                                 final_batch_valid,
  output logic [2:0]                           final_batch_idx,
  output logic [(4*32*ntt46_mrec_params_pkg::MREC_DATA_W)-1:0] final_batch_data,
  output logic                                 busy,
  output logic                                 done,
  output logic [15:0]                          compute_cycles
);

  import ntt46_mrec_arith_pkg::*;
  import ntt46_mrec_params_pkg::*;

  localparam int WORD_W = 4 * MREC_DATA_W;
  localparam int VEC_W = 32 * MREC_DATA_W;
  localparam int BATCH_W = 4 * VEC_W;
  localparam int BATCHES = 8;
  localparam int MAC_LAT = 4;
  localparam int MAC_LANES = 16;
  localparam int MAC_OPS = BATCHES * 4 * (32 / MAC_LANES); // 64
  localparam logic [6:0] MAC_OPS_COUNT = MAC_OPS;

  typedef enum logic [3:0] {
    S_IDLE,
    S_FWD_X,
    S_LOAD_H_REQ,
    S_LOAD_H_CAP,
    S_START_FWD_H,
    S_FWD_H,
    S_MAC_READ,
    S_MAC_ISSUE,
    S_MAC_DRAIN,
    S_NEXT_X_REQ,
    S_NEXT_X_CAP,
    S_NEXT_X_START,
    S_INV
  } state_t;

  state_t state_q;
  logic done_q;
  logic [15:0] compute_cycles_q;
  logic [2:0] cin_count_q;
  logic [1:0] channel_q;
  logic [2:0] reload_batch_q;

  logic bidir_start_c;
  logic bidir_inverse_c;
  logic bidir_valid;
  logic [2:0] bidir_idx;
  logic [BATCH_W-1:0] bidir_data;
  logic bidir_done;
  logic inv_start_q;

  logic core_load_en_c;
  logic [2:0] core_load_idx_c;
  logic [BATCH_W-1:0] core_load_data_c;

  logic inv_slot_load_en_c;
  logic [2:0] inv_slot_load_idx_c;
  logic [1:0] inv_slot_load_slot_c;
  logic [VEC_W-1:0] inv_slot_load_data_c;

  logic [3:0] x_spec_wr_en [0:31];
  logic [2:0] x_spec_wr_addr [0:31];
  mrec_res_t x_spec_wr_data [0:31][0:3];
  logic x_spec_rd_en;
  logic [2:0] x_spec_rd_addr [0:31];
  logic [WORD_W-1:0] x_spec_rd_word [0:31];

  logic [3:0] h_spec_wr_en [0:31];
  logic [2:0] h_spec_wr_addr [0:31];
  mrec_res_t h_spec_wr_data [0:31][0:3];
  logic h_spec_rd_en;
  logic [2:0] h_spec_rd_addr [0:31];
  logic [WORD_W-1:0] h_spec_rd_word [0:31];

  logic [3:0] acc_spec_wr_en [0:31];
  logic [2:0] acc_spec_wr_addr [0:31];
  mrec_res_t acc_spec_wr_data [0:31][0:3];
  logic acc_spec_rd_en;
  logic [2:0] acc_spec_rd_addr [0:31];
  logic [WORD_W-1:0] acc_spec_rd_word [0:31];

  logic spec_rd_en_c;
  logic [2:0] spec_rd_batch_c;
  logic mac_in_valid_c;
  logic [2:0] mac_batch_q;
  logic [1:0] mac_slot_q;
  logic mac_half_q;
  logic [6:0] mac_issued_count_q;
  logic [6:0] mac_loaded_count_q;
  logic [2:0] mac_batch_pipe_q [0:MAC_LAT-1];
  logic [1:0] mac_slot_pipe_q [0:MAC_LAT-1];
  logic mac_half_pipe_q [0:MAC_LAT-1];
  logic [MAC_LAT-1:0] mac_tag_valid_q;
  logic mac_out_valid;
  logic mac_clear_accum_c;
  mrec_res_t mac_x_vec [0:MAC_LANES-1];
  mrec_res_t mac_h_vec [0:MAC_LANES-1];
  mrec_res_t mac_accum_in [0:MAC_LANES-1];
  mrec_res_t mac_accum_out [0:MAC_LANES-1];
  mrec_res_t inv_slot_half_data_q [0:31];

  assign busy = (state_q != S_IDLE);
  assign done = done_q;
  assign compute_cycles = compute_cycles_q;

  assign reload_batch_req_valid = (state_q == S_LOAD_H_REQ) || (state_q == S_NEXT_X_REQ);
  assign reload_batch_req_is_h  = (state_q == S_LOAD_H_REQ) || (state_q == S_LOAD_H_CAP);
  assign reload_batch_req_chan  = channel_q;
  assign reload_batch_req_idx   = reload_batch_q;

  assign bidir_start_c = ((state_q == S_IDLE) && start)
                       || (state_q == S_START_FWD_H)
                       || (state_q == S_NEXT_X_START)
                       || inv_start_q;
  assign bidir_inverse_c = (state_q == S_INV);
  assign final_batch_valid = (state_q == S_INV) && bidir_valid;
  assign final_batch_idx   = bidir_idx;
  assign final_batch_data  = bidir_data;

  assign core_load_en_c   = ((state_q == S_IDLE) && x0_batch_load_en)
                          || (state_q == S_LOAD_H_CAP)
                          || (state_q == S_NEXT_X_CAP);
  assign core_load_idx_c  = ((state_q == S_LOAD_H_CAP) || (state_q == S_NEXT_X_CAP))
                          ? reload_batch_q
                          : x0_batch_load_idx;
  assign core_load_data_c = ((state_q == S_LOAD_H_CAP) || (state_q == S_NEXT_X_CAP))
                          ? reload_batch_data
                          : x0_batch_load_data;
  assign mac_clear_accum_c = (channel_q == 2'd0);

  // Single 32-lane full-length N=1024 bidirectional engine (area-matched 32 lanes, shared sequentially by X, H, and P)
  ntt46_mrec_radix4_bidir_core_n1024 #(
    .TWIDDLE_FWD_MEM(TWIDDLE_FWD_MEM),
    .TWIDDLE_INV_MEM(TWIDDLE_INV_MEM)
  ) u_bidir32 (
    .clk(clk),
    .rst(rst),
    .start(bidir_start_c),
    .inverse(bidir_inverse_c),
    .batch_slot_load_en(inv_slot_load_en_c),
    .batch_slot_load_idx(inv_slot_load_idx_c),
    .batch_slot_load_slot(inv_slot_load_slot_c),
    .batch_slot_load_data(inv_slot_load_data_c),
    .batch_load_en(core_load_en_c),
    .batch_load_idx(core_load_idx_c),
    .batch_load_data(core_load_data_c),
    .final_batch_valid(bidir_valid),
    .final_batch_idx(bidir_idx),
    .final_batch_data(bidir_data),
    .busy(),
    .done(bidir_done)
  );

  ntt46_mrec_radix4_slot32_store_sameaddr #(.DEPTH(8)) u_x_spec_store (
    .clk(clk),
    .wr_en(x_spec_wr_en),
    .wr_addr(x_spec_wr_addr),
    .wr_data(x_spec_wr_data),
    .rd_en(x_spec_rd_en),
    .rd_addr(x_spec_rd_addr),
    .rd_word(x_spec_rd_word)
  );

  ntt46_mrec_radix4_slot32_store_sameaddr #(.DEPTH(8)) u_h_spec_store (
    .clk(clk),
    .wr_en(h_spec_wr_en),
    .wr_addr(h_spec_wr_addr),
    .wr_data(h_spec_wr_data),
    .rd_en(h_spec_rd_en),
    .rd_addr(h_spec_rd_addr),
    .rd_word(h_spec_rd_word)
  );

  ntt46_mrec_radix4_slot32_store_sameaddr #(.DEPTH(8)) u_acc_spec_store (
    .clk(clk),
    .wr_en(acc_spec_wr_en),
    .wr_addr(acc_spec_wr_addr),
    .wr_data(acc_spec_wr_data),
    .rd_en(acc_spec_rd_en),
    .rd_addr(acc_spec_rd_addr),
    .rd_word(acc_spec_rd_word)
  );

  ntt46_mrec_spectral_mac32_pipe #(
    .LANES(MAC_LANES)
  ) u_mac (
    .clk(clk),
    .rst(rst),
    .in_valid(mac_in_valid_c),
    .clear_accum(mac_clear_accum_c),
    .x_in(mac_x_vec),
    .h_in(mac_h_vec),
    .accum_in(mac_accum_in),
    .out_valid(mac_out_valid),
    .accum_out(mac_accum_out)
  );

  always_comb begin
    spec_rd_en_c = (state_q == S_MAC_READ)
                || ((state_q == S_MAC_ISSUE) && mac_half_q && (mac_slot_q == 2'd3) && (mac_batch_q != 3'd7));
    spec_rd_batch_c = (state_q == S_MAC_READ) ? mac_batch_q : (mac_batch_q + 3'd1);
    mac_in_valid_c = (state_q == S_MAC_ISSUE);

    x_spec_rd_en = spec_rd_en_c;
    h_spec_rd_en = spec_rd_en_c;
    acc_spec_rd_en = spec_rd_en_c && (channel_q != 2'd0);
    for (int bank = 0; bank < 32; bank++) begin
      x_spec_rd_addr[bank] = spec_rd_batch_c;
      h_spec_rd_addr[bank] = spec_rd_batch_c;
      acc_spec_rd_addr[bank] = spec_rd_batch_c;
    end

    for (int lane = 0; lane < MAC_LANES; lane++) begin
      int bank;
      bank = lane + (mac_half_q ? MAC_LANES : 0);
      mac_x_vec[lane] = x_spec_rd_word[bank][(mac_slot_q * MREC_DATA_W) +: MREC_DATA_W];
      mac_h_vec[lane] = h_spec_rd_word[bank][(mac_slot_q * MREC_DATA_W) +: MREC_DATA_W];
      mac_accum_in[lane] = (channel_q != 2'd0)
                          ? acc_spec_rd_word[bank][(mac_slot_q * MREC_DATA_W) +: MREC_DATA_W]
                          : '0;
    end

    for (int lane = 0; lane < 32; lane++) begin
      if (lane < MAC_LANES) begin
        inv_slot_load_data_c[(lane * MREC_DATA_W) +: MREC_DATA_W] = inv_slot_half_data_q[lane];
      end else begin
        inv_slot_load_data_c[(lane * MREC_DATA_W) +: MREC_DATA_W] = mac_accum_out[lane-MAC_LANES];
      end
    end

    inv_slot_load_en_c   = mac_out_valid && mac_half_pipe_q[MAC_LAT-1]
                         && ({1'b0, channel_q} == (cin_count_q - 3'd1));
    inv_slot_load_idx_c  = mac_batch_pipe_q[MAC_LAT-1];
    inv_slot_load_slot_c = mac_slot_pipe_q[MAC_LAT-1];
  end

  always_comb begin
    for (int bank = 0; bank < 32; bank++) begin
      x_spec_wr_en[bank] = '0;
      h_spec_wr_en[bank] = '0;
      x_spec_wr_addr[bank] = '0;
      h_spec_wr_addr[bank] = '0;
      for (int slot = 0; slot < 4; slot++) begin
        x_spec_wr_data[bank][slot] = '0;
        h_spec_wr_data[bank][slot] = '0;
      end

      if ((state_q == S_FWD_X) && bidir_valid) begin
        x_spec_wr_en[bank] = 4'b1111;
        x_spec_wr_addr[bank] = bidir_idx;
        for (int slot = 0; slot < 4; slot++) begin
          x_spec_wr_data[bank][slot] = bidir_data[((slot * 32 + bank) * MREC_DATA_W) +: MREC_DATA_W];
        end
      end

      if ((state_q == S_FWD_H) && bidir_valid) begin
        h_spec_wr_en[bank] = 4'b1111;
        h_spec_wr_addr[bank] = bidir_idx;
        for (int slot = 0; slot < 4; slot++) begin
          h_spec_wr_data[bank][slot] = bidir_data[((slot * 32 + bank) * MREC_DATA_W) +: MREC_DATA_W];
        end
      end
    end
  end

  always_comb begin
    for (int bank = 0; bank < 32; bank++) begin
      acc_spec_wr_en[bank] = '0;
      acc_spec_wr_addr[bank] = '0;
      for (int slot = 0; slot < 4; slot++) begin
        acc_spec_wr_data[bank][slot] = '0;
      end

      if (mac_out_valid && ({1'b0, channel_q} != (cin_count_q - 3'd1))) begin
        for (int lane = 0; lane < MAC_LANES; lane++) begin
          int wr_bank;
          wr_bank = lane + (mac_half_pipe_q[MAC_LAT-1] ? MAC_LANES : 0);
          if (bank == wr_bank) begin
            acc_spec_wr_en[bank][mac_slot_pipe_q[MAC_LAT-1]] = 1'b1;
            acc_spec_wr_addr[bank] = mac_batch_pipe_q[MAC_LAT-1];
            acc_spec_wr_data[bank][mac_slot_pipe_q[MAC_LAT-1]] = mac_accum_out[lane];
          end
        end
      end
    end
  end

  always_ff @(posedge clk) begin
    if (rst) begin
      state_q <= S_IDLE;
      done_q <= 1'b0;
      compute_cycles_q <= '0;
      cin_count_q <= 3'd1;
      channel_q <= 2'd0;
      reload_batch_q <= '0;
      inv_start_q <= 1'b0;
      mac_batch_q <= '0;
      mac_slot_q <= '0;
      mac_half_q <= 1'b0;
      mac_issued_count_q <= '0;
      mac_loaded_count_q <= '0;
      mac_tag_valid_q <= '0;
      for (int idx = 0; idx < MAC_LAT; idx++) begin
        mac_batch_pipe_q[idx] <= '0;
        mac_slot_pipe_q[idx] <= '0;
        mac_half_pipe_q[idx] <= 1'b0;
      end
      for (int lane = 0; lane < 32; lane++) begin
        inv_slot_half_data_q[lane] <= '0;
      end
    end else begin
      done_q <= 1'b0;
      inv_start_q <= 1'b0;

      if (state_q != S_IDLE) begin
        compute_cycles_q <= compute_cycles_q + 16'd1;
      end

      mac_tag_valid_q[0] <= mac_in_valid_c;
      mac_batch_pipe_q[0] <= mac_batch_q;
      mac_slot_pipe_q[0] <= mac_slot_q;
      mac_half_pipe_q[0] <= mac_half_q;
      for (int idx = 1; idx < MAC_LAT; idx++) begin
        mac_tag_valid_q[idx] <= mac_tag_valid_q[idx-1];
        mac_batch_pipe_q[idx] <= mac_batch_pipe_q[idx-1];
        mac_slot_pipe_q[idx] <= mac_slot_pipe_q[idx-1];
        mac_half_pipe_q[idx] <= mac_half_pipe_q[idx-1];
      end

      if (mac_in_valid_c) begin
        mac_issued_count_q <= mac_issued_count_q + 7'd1;
      end
      if (mac_out_valid) begin
        mac_loaded_count_q <= mac_loaded_count_q + 7'd1;
        for (int lane = 0; lane < MAC_LANES; lane++) begin
          int out_bank;
          out_bank = lane + (mac_half_pipe_q[MAC_LAT-1] ? MAC_LANES : 0);
          inv_slot_half_data_q[out_bank] <= mac_accum_out[lane];
        end
      end

      unique case (state_q)
        S_IDLE: begin
          mac_batch_q <= '0;
          mac_slot_q <= '0;
          mac_half_q <= 1'b0;
          mac_issued_count_q <= '0;
          mac_loaded_count_q <= '0;
          mac_tag_valid_q <= '0;
          if (start) begin
            compute_cycles_q <= '0;
            cin_count_q <= cfg_cin;
            channel_q <= 2'd0;
            reload_batch_q <= '0;
            state_q <= S_FWD_X;
          end
        end

        S_FWD_X: begin
          if (bidir_done) begin
            reload_batch_q <= '0;
            state_q <= S_LOAD_H_REQ;
          end
        end

        S_LOAD_H_REQ: begin
          state_q <= S_LOAD_H_CAP;
        end

        S_LOAD_H_CAP: begin
          if (reload_batch_q == 3'd7) begin
            reload_batch_q <= '0;
            state_q <= S_START_FWD_H;
          end else begin
            reload_batch_q <= reload_batch_q + 3'd1;
            state_q <= S_LOAD_H_REQ;
          end
        end

        S_START_FWD_H: begin
          state_q <= S_FWD_H;
        end

        S_FWD_H: begin
          if (bidir_done) begin
            state_q <= S_MAC_READ;
            mac_batch_q <= 3'd0;
            mac_slot_q <= 2'd0;
            mac_half_q <= 1'b0;
            mac_issued_count_q <= '0;
            mac_loaded_count_q <= '0;
          end
        end

        S_MAC_READ: begin
          state_q <= S_MAC_ISSUE;
          mac_slot_q <= 2'd0;
          mac_half_q <= 1'b0;
        end

        S_MAC_ISSUE: begin
          if ((mac_batch_q == 3'd7) && (mac_slot_q == 2'd3) && mac_half_q) begin
            state_q <= S_MAC_DRAIN;
          end else if (!mac_half_q) begin
            mac_half_q <= 1'b1;
          end else if (mac_slot_q == 2'd3) begin
            mac_batch_q <= mac_batch_q + 3'd1;
            mac_slot_q <= 2'd0;
            mac_half_q <= 1'b0;
          end else begin
            mac_slot_q <= mac_slot_q + 2'd1;
            mac_half_q <= 1'b0;
          end
        end

        S_MAC_DRAIN: begin
          if ((mac_loaded_count_q + (mac_out_valid ? 7'd1 : 7'd0)) == MAC_OPS_COUNT) begin
            if (({1'b0, channel_q} + 3'd1) < cin_count_q) begin
              channel_q <= channel_q + 2'd1;
              reload_batch_q <= '0;
              state_q <= S_NEXT_X_REQ;
            end else begin
              state_q <= S_INV;
              inv_start_q <= 1'b1;
            end
          end
        end

        S_NEXT_X_REQ: begin
          state_q <= S_NEXT_X_CAP;
        end

        S_NEXT_X_CAP: begin
          if (reload_batch_q == 3'd7) begin
            reload_batch_q <= '0;
            state_q <= S_NEXT_X_START;
          end else begin
            reload_batch_q <= reload_batch_q + 3'd1;
            state_q <= S_NEXT_X_REQ;
          end
        end

        S_NEXT_X_START: begin
          state_q <= S_FWD_X;
          mac_batch_q <= '0;
          mac_slot_q <= '0;
          mac_half_q <= 1'b0;
          mac_issued_count_q <= '0;
          mac_loaded_count_q <= '0;
          mac_tag_valid_q <= '0;
        end

        S_INV: begin
          if (bidir_done) begin
            state_q <= S_IDLE;
            done_q <= 1'b1;
          end
        end

        default: begin
          state_q <= S_IDLE;
        end
      endcase
    end
  end

endmodule


module ntt46_zero_pad_p520_n1024_1x32_folded_local_core (
  input  logic               clk,
  input  logic               rst,
  input  logic               start,
  input  logic [8:0]         cfg_nh,
  input  logic [2:0]         cfg_cin,
  input  logic               preload_valid,
  input  logic               preload_is_h,
  input  logic [1:0]         preload_cin,
  input  logic [8:0]         preload_idx,
  input  logic signed [18:0] preload_data,
  input  logic               y_read_en,
  input  logic [9:0]         y_read_idx,
  output logic               y_read_valid,
  output logic signed [31:0] y_read_data,
  output logic               busy,
  output logic               done,
  output logic               cfg_error,
  output logic [15:0]        compute_cycles
);

  import ntt46_mrec_params_pkg::*;
  import ntt46_mrec_arith_pkg::*;

  localparam int WORD_W = 32 * MREC_DATA_W;
  localparam int BATCH_W = 4 * WORD_W;

  typedef enum logic [1:0] {S_IDLE, S_LOAD_CH0, S_START_TILE, S_RUN} state_t;
  state_t state_q;
  logic [8:0] nh_q;
  logic [2:0] cin_q;
  logic [2:0] load_batch_q;
  logic tile_start;
  logic tile_done;
  logic [15:0] tile_compute_cycles;
  logic tile_final_valid;
  logic [2:0] tile_final_idx;
  logic [BATCH_W-1:0] tile_final_data;
  logic tile_reload_valid;
  logic tile_reload_is_h;
  logic [1:0] tile_reload_chan;
  logic [2:0] tile_reload_idx;

  logic [WORD_W-1:0] x_block0 [0:3];
  logic [WORD_W-1:0] x_block1 [0:3];
  logic [WORD_W-1:0] h_block0 [0:3];
  logic [WORD_W-1:0] h_block1 [0:3];
  logic [BATCH_W-1:0] ch0_x_batch;
  logic [BATCH_W-1:0] reload_batch_data;
  logic [2:0] store_rd_word_idx;
  mrec_res_t preload_residue;

  logic [WORD_W-1:0] result_word [0:3];
  logic [WORD_W-1:0] selected_result_word;
  logic [WORD_W-1:0] read_word_q;
  logic [4:0] read_lane_q;
  logic read_word_valid_q;
  mrec_res_t read_raw_q;
  logic read_raw_valid_q;
  mrec_res_t read_scaled;
  logic read_scaled_valid;

  assign busy = (state_q != S_IDLE);
  assign compute_cycles = tile_compute_cycles;
  assign tile_start = (state_q == S_START_TILE);
  assign store_rd_word_idx = (state_q == S_LOAD_CH0) ? load_batch_q : tile_reload_idx;
  assign preload_residue = preload_data[18] ? mrec_res_t'(MREC_P + preload_data) : mrec_res_t'(preload_data);

  generate
    for (genvar channel = 0; channel < 4; channel++) begin : g_input_store
      ntt46_mrec_direct_input_channel_store #(.WORDS(8)) u_x_store (
        .clk(clk),
        .rst(rst),
        .clear(1'b0),
        .wr_scalar_en(preload_valid && !preload_is_h && (preload_cin == channel[1:0])),
        .wr_block_idx(preload_idx[8]),
        .wr_word_idx(preload_idx[7:5]),
        .wr_lane_idx(preload_idx[4:0]),
        .wr_scalar_data(preload_residue),
        .rd_word_idx(store_rd_word_idx),
        .rd_block0_word(x_block0[channel]),
        .rd_block1_word(x_block1[channel])
      );

      ntt46_mrec_direct_input_channel_store #(.WORDS(8)) u_h_store (
        .clk(clk),
        .rst(rst),
        .clear(1'b0),
        .wr_scalar_en(preload_valid && preload_is_h && (preload_cin == channel[1:0])),
        .wr_block_idx(preload_idx[8]),
        .wr_word_idx(preload_idx[7:5]),
        .wr_lane_idx(preload_idx[4:0]),
        .wr_scalar_data(preload_residue),
        .rd_word_idx(store_rd_word_idx),
        .rd_block0_word(h_block0[channel]),
        .rd_block1_word(h_block1[channel])
      );
    end
  endgenerate

  function automatic logic [BATCH_W-1:0] make_x_batch(input logic [1:0] channel);
    logic [BATCH_W-1:0] value;
    begin
      value = '0;
      value[0 +: WORD_W] = x_block0[channel];
      value[WORD_W +: WORD_W] = x_block1[channel];
      return value;
    end
  endfunction

  function automatic logic [BATCH_W-1:0] make_h_batch(input logic [1:0] channel);
    logic [BATCH_W-1:0] value;
    int pos0;
    int pos1;
    begin
      value = '0;
      for (int lane = 0; lane < 32; lane++) begin
        pos0 = (store_rd_word_idx * 32) + lane;
        pos1 = 256 + (store_rd_word_idx * 32) + lane;
        if (pos0 < nh_q) value[(lane * MREC_DATA_W) +: MREC_DATA_W] = h_block0[channel][(lane * MREC_DATA_W) +: MREC_DATA_W];
        if (pos1 < nh_q) value[WORD_W + (lane * MREC_DATA_W) +: MREC_DATA_W] = h_block1[channel][(lane * MREC_DATA_W) +: MREC_DATA_W];
      end
      return value;
    end
  endfunction

  always_comb begin
    ch0_x_batch = make_x_batch(2'd0);
    reload_batch_data = tile_reload_is_h ? make_h_batch(tile_reload_chan) : make_x_batch(tile_reload_chan);
  end

  ntt46_zero_pad_n1024_1x32_folded_conv_tile u_tile (
    .clk(clk),
    .rst(rst),
    .start(tile_start),
    .cfg_cin(cin_q),
    .x0_batch_load_en(state_q == S_LOAD_CH0),
    .x0_batch_load_idx(load_batch_q),
    .x0_batch_load_data(ch0_x_batch),
    .reload_batch_req_valid(tile_reload_valid),
    .reload_batch_req_is_h(tile_reload_is_h),
    .reload_batch_req_chan(tile_reload_chan),
    .reload_batch_req_idx(tile_reload_idx),
    .reload_batch_data(reload_batch_data),
    .final_batch_valid(tile_final_valid),
    .final_batch_idx(tile_final_idx),
    .final_batch_data(tile_final_data),
    .busy(),
    .done(tile_done),
    .compute_cycles(tile_compute_cycles)
  );

  generate
    for (genvar slot = 0; slot < 4; slot++) begin : g_result_store
      ntt46_mrec_word_store #(
        .WORDS(8),
        .USE_VALID(1'b0)
      ) u_result_store (
        .clk(clk),
        .rst(rst),
        .clear(1'b0),
        .wr_en(tile_final_valid),
        .wr_word_idx(tile_final_idx),
        .wr_word_data(tile_final_data[(slot * WORD_W) +: WORD_W]),
        .rd_word_idx(y_read_idx[7:5]),
        .rd_word_data(result_word[slot])
      );
    end
  endgenerate

  always_comb begin
    selected_result_word = result_word[y_read_idx[9:8]];
  end

  ntt46_mrec_modmul_const_pipe #(
    .B_CONST(MREC_NINV_1024)
  ) u_read_scale (
    .clk(clk),
    .rst(rst),
    .in_valid(read_raw_valid_q),
    .a_in(read_raw_q),
    .out_valid(read_scaled_valid),
    .p_out(read_scaled)
  );

  always_ff @(posedge clk) begin
    if (rst) begin
      state_q <= S_IDLE;
      nh_q <= 9'd1;
      cin_q <= 3'd1;
      load_batch_q <= '0;
      done <= 1'b0;
      cfg_error <= 1'b0;
      y_read_valid <= 1'b0;
      y_read_data <= '0;
      read_word_q <= '0;
      read_lane_q <= '0;
      read_word_valid_q <= 1'b0;
      read_raw_q <= '0;
      read_raw_valid_q <= 1'b0;
    end else begin
      done <= 1'b0;
      read_word_valid_q <= y_read_en;
      if (y_read_en) begin
        read_word_q <= selected_result_word;
        read_lane_q <= y_read_idx[4:0];
      end
      read_raw_valid_q <= read_word_valid_q;
      if (read_word_valid_q) begin
        read_raw_q <= read_word_q[(read_lane_q * MREC_DATA_W) +: MREC_DATA_W];
      end
      y_read_valid <= read_scaled_valid;
      if (read_scaled_valid) begin
        y_read_data <= (read_scaled > (MREC_P / 2))
                     ? $signed({1'b0, read_scaled}) - $signed(MREC_P)
                     : $signed({1'b0, read_scaled});
      end

      unique case (state_q)
        S_IDLE: begin
          if (start) begin
            cfg_error <= !(cfg_cin inside {3'd1, 3'd2, 3'd4}) || (cfg_nh < 1) || (cfg_nh >= 512);
            if (!(cfg_cin inside {3'd1, 3'd2, 3'd4}) || (cfg_nh < 1) || (cfg_nh >= 512)) begin
              done <= 1'b1;
            end else begin
              nh_q <= cfg_nh;
              cin_q <= cfg_cin;
              load_batch_q <= 3'd0;
              state_q <= S_LOAD_CH0;
            end
          end
        end
        S_LOAD_CH0: begin
          if (load_batch_q == 3'd7) begin
            load_batch_q <= 3'd0;
            state_q <= S_START_TILE;
          end else begin
            load_batch_q <= load_batch_q + 3'd1;
          end
        end
        S_START_TILE: state_q <= S_RUN;
        S_RUN: begin
          if (tile_done) begin
            done <= 1'b1;
            state_q <= S_IDLE;
          end
        end
        default: state_q <= S_IDLE;
      endcase
    end
  end

endmodule
