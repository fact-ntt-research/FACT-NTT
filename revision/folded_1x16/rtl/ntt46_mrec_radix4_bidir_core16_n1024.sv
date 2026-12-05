module ntt46_mrec_radix4_bidir_lane16_group #(
  parameter bit USE_STAGE0_MASK = 1'b1
) (
  input  logic                                clk,
  input  logic                                rst,
  input  logic                                in_valid,
  input  logic                                inverse,
  input  logic [3:0]                          stage0_active_mask,
  input  ntt46_mrec_arith_pkg::mrec_res_t     x0_in [0:15],
  input  ntt46_mrec_arith_pkg::mrec_res_t     x1_in [0:15],
  input  ntt46_mrec_arith_pkg::mrec_res_t     x2_in [0:15],
  input  ntt46_mrec_arith_pkg::mrec_res_t     x3_in [0:15],
  input  ntt46_mrec_arith_pkg::mrec_res_t     w1_in [0:15],
  input  ntt46_mrec_arith_pkg::mrec_res_t     w2_in [0:15],
  input  ntt46_mrec_arith_pkg::mrec_res_t     w3_in [0:15],
  input  ntt46_mrec_arith_pkg::mrec_res_t     j_in,
  output logic                                out_valid,
  output ntt46_mrec_arith_pkg::mrec_res_t     y0_out [0:15],
  output ntt46_mrec_arith_pkg::mrec_res_t     y1_out [0:15],
  output ntt46_mrec_arith_pkg::mrec_res_t     y2_out [0:15],
  output ntt46_mrec_arith_pkg::mrec_res_t     y3_out [0:15]
);

  logic lane0_valid;
  (* keep = "true" *) logic in_valid_grp [0:1];

  generate
    for (genvar grp = 0; grp < 2; grp++) begin : g_valid_grp
      assign in_valid_grp[grp] = in_valid;
    end
  endgenerate

  generate
    for (genvar lane = 0; lane < 16; lane++) begin : g_lane
      if (lane == 0) begin : g_lane0
        ntt46_mrec_radix4_bidir_bfly_lane_pipe #(
          .USE_STAGE0_MASK(USE_STAGE0_MASK)
        ) u_lane (
          .clk(clk),
          .rst(rst),
          .in_valid(in_valid_grp[lane >> 3]),
          .inverse(inverse),
          .stage0_active_mask(stage0_active_mask),
          .x0_in(x0_in[lane]),
          .x1_in(x1_in[lane]),
          .x2_in(x2_in[lane]),
          .x3_in(x3_in[lane]),
          .w1_in(w1_in[lane]),
          .w2_in(w2_in[lane]),
          .w3_in(w3_in[lane]),
          .j_in(j_in),
          .out_valid(lane0_valid),
          .y0_out(y0_out[lane]),
          .y1_out(y1_out[lane]),
          .y2_out(y2_out[lane]),
          .y3_out(y3_out[lane])
        );
      end else begin : g_lane_n
        ntt46_mrec_radix4_bidir_bfly_lane_pipe #(
          .USE_STAGE0_MASK(USE_STAGE0_MASK)
        ) u_lane (
          .clk(clk),
          .rst(rst),
          .in_valid(in_valid_grp[lane >> 3]),
          .inverse(inverse),
          .stage0_active_mask(stage0_active_mask),
          .x0_in(x0_in[lane]),
          .x1_in(x1_in[lane]),
          .x2_in(x2_in[lane]),
          .x3_in(x3_in[lane]),
          .w1_in(w1_in[lane]),
          .w2_in(w2_in[lane]),
          .w3_in(w3_in[lane]),
          .j_in(j_in),
          .out_valid(),
          .y0_out(y0_out[lane]),
          .y1_out(y1_out[lane]),
          .y2_out(y2_out[lane]),
          .y3_out(y3_out[lane])
        );
      end
    end
  endgenerate

  assign out_valid = lane0_valid;

endmodule

module ntt46_mrec_radix4_bidir_step16_n1024 #(
  parameter string TWIDDLE_FWD_MEM = "./rom/zero_pad_p520_1x16_schedule/twiddle_fwd_1024_l16.mem",
  parameter string TWIDDLE_INV_MEM = "./rom/zero_pad_p520_1x16_schedule/twiddle_inv_1024_l16.mem"
) (
  input  logic                                clk,
  input  logic                                rst,
  input  logic                                in_valid,
  input  logic                                inverse,
  input  logic [3:0]                          stage0_active_mask,
  input  logic [6:0]                          twiddle_addr,
  input  ntt46_mrec_arith_pkg::mrec_res_t     x0_in [0:15],
  input  ntt46_mrec_arith_pkg::mrec_res_t     x1_in [0:15],
  input  ntt46_mrec_arith_pkg::mrec_res_t     x2_in [0:15],
  input  ntt46_mrec_arith_pkg::mrec_res_t     x3_in [0:15],
  output logic                                out_valid,
  output ntt46_mrec_arith_pkg::mrec_res_t     y0_out [0:15],
  output ntt46_mrec_arith_pkg::mrec_res_t     y1_out [0:15],
  output ntt46_mrec_arith_pkg::mrec_res_t     y2_out [0:15],
  output ntt46_mrec_arith_pkg::mrec_res_t     y3_out [0:15]
);

  import ntt46_mrec_arith_pkg::*;
  import ntt46_mrec_params_pkg::*;

  logic       valid_q;
  logic       inverse_q;
  logic [3:0] stage0_active_mask_q;
  mrec_res_t  x0_q [0:15];
  mrec_res_t  x1_q [0:15];
  mrec_res_t  x2_q [0:15];
  mrec_res_t  x3_q [0:15];

  mrec_res_t fwd_w1 [0:15];
  mrec_res_t fwd_w2 [0:15];
  mrec_res_t fwd_w3 [0:15];
  mrec_res_t inv_w1 [0:15];
  mrec_res_t inv_w2 [0:15];
  mrec_res_t inv_w3 [0:15];
  mrec_res_t sel_w1 [0:15];
  mrec_res_t sel_w2 [0:15];
  mrec_res_t sel_w3 [0:15];
  mrec_res_t j_root_c;

  ntt46_mrec_radix4_twiddle16_rom #(
    .DEPTH(80),
    .MEM_FILE(TWIDDLE_FWD_MEM)
  ) u_tw_fwd1024 (
    .clk(clk),
    .rd_en(in_valid),
    .rd_addr(twiddle_addr),
    .w1_out(fwd_w1),
    .w2_out(fwd_w2),
    .w3_out(fwd_w3)
  );

  ntt46_mrec_radix4_twiddle16_rom #(
    .DEPTH(80),
    .MEM_FILE(TWIDDLE_INV_MEM)
  ) u_tw_inv1024 (
    .clk(clk),
    .rd_en(in_valid),
    .rd_addr(twiddle_addr),
    .w1_out(inv_w1),
    .w2_out(inv_w2),
    .w3_out(inv_w3)
  );

  always_comb begin
    for (int lane = 0; lane < 16; lane++) begin
      sel_w1[lane] = inverse_q ? inv_w1[lane] : fwd_w1[lane];
      sel_w2[lane] = inverse_q ? inv_w2[lane] : fwd_w2[lane];
      sel_w3[lane] = inverse_q ? inv_w3[lane] : fwd_w3[lane];
    end
  end

  assign j_root_c = inverse_q ? mrec_res_t'(MREC_J_INV) : mrec_res_t'(MREC_J);

  ntt46_mrec_radix4_bidir_lane16_group #(
    .USE_STAGE0_MASK(1'b1)
  ) u_lane_group (
    .clk(clk),
    .rst(rst),
    .in_valid(valid_q),
    .inverse(inverse_q),
    .stage0_active_mask(stage0_active_mask_q),
    .x0_in(x0_q),
    .x1_in(x1_q),
    .x2_in(x2_q),
    .x3_in(x3_q),
    .w1_in(sel_w1),
    .w2_in(sel_w2),
    .w3_in(sel_w3),
    .j_in(j_root_c),
    .out_valid(out_valid),
    .y0_out(y0_out),
    .y1_out(y1_out),
    .y2_out(y2_out),
    .y3_out(y3_out)
  );

  always_ff @(posedge clk) begin
    if (rst) begin
      valid_q <= 1'b0;
      inverse_q <= 1'b0;
      stage0_active_mask_q <= 4'b1111;
      for (int lane = 0; lane < 16; lane++) begin
        x0_q[lane] <= '0;
        x1_q[lane] <= '0;
        x2_q[lane] <= '0;
        x3_q[lane] <= '0;
      end
    end else begin
      valid_q <= in_valid;
      if (in_valid) begin
        inverse_q <= inverse;
        stage0_active_mask_q <= stage0_active_mask;
        for (int lane = 0; lane < 16; lane++) begin
          x0_q[lane] <= x0_in[lane];
          x1_q[lane] <= x1_in[lane];
          x2_q[lane] <= x2_in[lane];
          x3_q[lane] <= x3_in[lane];
        end
      end
    end
  end

endmodule

module ntt46_mrec_radix4_transpose_writer16_n1024 (
  input  logic                                 clk,
  input  logic                                 rst,
  input  logic                                 start,
  input  logic [2:0]                           stage_idx,
  input  logic [3:0]                           batch_idx,
  input  ntt46_mrec_arith_pkg::mrec_res_t      y0_in [0:15],
  input  ntt46_mrec_arith_pkg::mrec_res_t      y1_in [0:15],
  input  ntt46_mrec_arith_pkg::mrec_res_t      y2_in [0:15],
  input  ntt46_mrec_arith_pkg::mrec_res_t      y3_in [0:15],
  output logic                                 busy,
  output logic                                 done,
  output logic [3:0]                           wr_en [0:15],
  output logic [3:0]                           wr_addr [0:15],
  output ntt46_mrec_arith_pkg::mrec_res_t      wr_data [0:15][0:3]
);

  import ntt46_mrec_arith_pkg::*;

  logic busy_q;
  logic done_q;
  logic [2:0] stage_q;
  logic [3:0] batch_q;
  logic [3:0] phase_oh_q;
  logic [1:0] last_phase_q;
  mrec_res_t src_q [0:15][0:3];

  assign busy = busy_q;
  assign done = done_q;

  function automatic logic [1:0] phase_last_for_stage(input logic [2:0] stage);
    begin
      unique case (stage)
        3'd0: phase_last_for_stage = 2'd3;
        3'd1: phase_last_for_stage = 2'd3;
        default: phase_last_for_stage = 2'd0;
      endcase
    end
  endfunction

  generate
    for (genvar bank = 0; bank < 16; bank++) begin : g_bank
      localparam int unsigned BANK_I = bank;
      localparam int unsigned K2_I = (bank >> 2) & 3;
      localparam int unsigned D0_I = bank & 3;
      localparam int unsigned S2_SRC_LANE_0 = (0 << 2) | D0_I;
      localparam int unsigned S2_SRC_LANE_1 = (1 << 2) | D0_I;
      localparam int unsigned S2_SRC_LANE_2 = (2 << 2) | D0_I;
      localparam int unsigned S2_SRC_LANE_3 = (3 << 2) | D0_I;
      localparam int unsigned S3_SRC_LANE_0 = (K2_I << 2) | 0;
      localparam int unsigned S3_SRC_LANE_1 = (K2_I << 2) | 1;
      localparam int unsigned S3_SRC_LANE_2 = (K2_I << 2) | 2;
      localparam int unsigned S3_SRC_LANE_3 = (K2_I << 2) | 3;

      always_comb begin
        wr_en[BANK_I] = '0;
        wr_addr[BANK_I] = '0;
        for (int slot = 0; slot < 4; slot++) begin
          wr_data[BANK_I][slot] = '0;
        end

        if (busy_q) begin
          unique case (stage_q)
            3'd0: begin
              wr_en[BANK_I] = (4'b0001 << batch_q[3:2]);
              if (phase_oh_q[0]) begin
                wr_addr[BANK_I] = {2'd0, batch_q[1:0]};
                for (int s = 0; s < 4; s++) wr_data[BANK_I][s] = src_q[BANK_I][0];
              end else if (phase_oh_q[1]) begin
                wr_addr[BANK_I] = {2'd1, batch_q[1:0]};
                for (int s = 0; s < 4; s++) wr_data[BANK_I][s] = src_q[BANK_I][1];
              end else if (phase_oh_q[2]) begin
                wr_addr[BANK_I] = {2'd2, batch_q[1:0]};
                for (int s = 0; s < 4; s++) wr_data[BANK_I][s] = src_q[BANK_I][2];
              end else if (phase_oh_q[3]) begin
                wr_addr[BANK_I] = {2'd3, batch_q[1:0]};
                for (int s = 0; s < 4; s++) wr_data[BANK_I][s] = src_q[BANK_I][3];
              end
            end

            3'd1: begin
              wr_en[BANK_I] = (4'b0001 << batch_q[1:0]);
              if (phase_oh_q[0]) begin
                wr_addr[BANK_I] = {batch_q[3:2], 2'd0};
                for (int s = 0; s < 4; s++) wr_data[BANK_I][s] = src_q[BANK_I][0];
              end else if (phase_oh_q[1]) begin
                wr_addr[BANK_I] = {batch_q[3:2], 2'd1};
                for (int s = 0; s < 4; s++) wr_data[BANK_I][s] = src_q[BANK_I][1];
              end else if (phase_oh_q[2]) begin
                wr_addr[BANK_I] = {batch_q[3:2], 2'd2};
                for (int s = 0; s < 4; s++) wr_data[BANK_I][s] = src_q[BANK_I][2];
              end else if (phase_oh_q[3]) begin
                wr_addr[BANK_I] = {batch_q[3:2], 2'd3};
                for (int s = 0; s < 4; s++) wr_data[BANK_I][s] = src_q[BANK_I][3];
              end
            end

            3'd2: begin
              wr_en[BANK_I] = 4'b1111;
              wr_addr[BANK_I] = batch_q;
              wr_data[BANK_I][0] = src_q[S2_SRC_LANE_0][K2_I];
              wr_data[BANK_I][1] = src_q[S2_SRC_LANE_1][K2_I];
              wr_data[BANK_I][2] = src_q[S2_SRC_LANE_2][K2_I];
              wr_data[BANK_I][3] = src_q[S2_SRC_LANE_3][K2_I];
            end

            default: begin
              wr_en[BANK_I] = 4'b1111;
              wr_addr[BANK_I] = batch_q;
              wr_data[BANK_I][0] = src_q[S3_SRC_LANE_0][D0_I];
              wr_data[BANK_I][1] = src_q[S3_SRC_LANE_1][D0_I];
              wr_data[BANK_I][2] = src_q[S3_SRC_LANE_2][D0_I];
              wr_data[BANK_I][3] = src_q[S3_SRC_LANE_3][D0_I];
            end
          endcase
        end
      end
    end
  endgenerate

  always_ff @(posedge clk) begin
    if (rst) begin
      busy_q <= 1'b0;
      done_q <= 1'b0;
      stage_q <= '0;
      batch_q <= '0;
      phase_oh_q <= 4'b0001;
      last_phase_q <= 2'd0;
      for (int lane = 0; lane < 16; lane++) begin
        for (int slot = 0; slot < 4; slot++) begin
          src_q[lane][slot] <= '0;
        end
      end
    end else begin
      done_q <= busy_q && phase_oh_q[last_phase_q];

      if (busy_q) begin
        if (phase_oh_q[last_phase_q]) begin
          busy_q <= 1'b0;
          phase_oh_q <= 4'b0001;
        end else begin
          phase_oh_q <= {phase_oh_q[2:0], 1'b0};
        end
      end

      if (start) begin
        busy_q <= 1'b1;
        stage_q <= stage_idx;
        batch_q <= batch_idx;
        phase_oh_q <= 4'b0001;
        last_phase_q <= phase_last_for_stage(stage_idx);
        for (int lane = 0; lane < 16; lane++) begin
          src_q[lane][0] <= y0_in[lane];
          src_q[lane][1] <= y1_in[lane];
          src_q[lane][2] <= y2_in[lane];
          src_q[lane][3] <= y3_in[lane];
        end
      end
    end
  end

endmodule

module ntt46_mrec_radix4_bidir_core16_n1024 #(
  parameter string TWIDDLE_FWD_MEM = "./rom/zero_pad_p520_1x16_schedule/twiddle_fwd_1024_l16.mem",
  parameter string TWIDDLE_INV_MEM = "./rom/zero_pad_p520_1x16_schedule/twiddle_inv_1024_l16.mem"
) (
  input  logic                                 clk,
  input  logic                                 rst,
  input  logic                                 start,
  input  logic                                 inverse,
  input  logic                                 batch_slot_load_en,
  input  logic [3:0]                           batch_slot_load_idx,
  input  logic [1:0]                           batch_slot_load_slot,
  input  logic [(16*ntt46_mrec_params_pkg::MREC_DATA_W)-1:0] batch_slot_load_data,
  input  logic                                 batch_load_en,
  input  logic [3:0]                           batch_load_idx,
  input  logic [(4*16*ntt46_mrec_params_pkg::MREC_DATA_W)-1:0] batch_load_data,
  output logic                                 final_batch_valid,
  output logic [3:0]                           final_batch_idx,
  output logic [(4*16*ntt46_mrec_params_pkg::MREC_DATA_W)-1:0] final_batch_data,
  output logic                                 busy,
  output logic                                 done
);

  import ntt46_mrec_arith_pkg::*;
  import ntt46_mrec_params_pkg::*;

  localparam int WORD_W = 4 * MREC_DATA_W;
  localparam int TAG_DEPTH = 64;
  localparam int TAG_AW = 6;
  localparam int BATCHES = 16;
  localparam int LAST_STAGE = 4;

  logic busy_q;
  logic done_q;
  logic inverse_mode_q;
  logic read_store1_q;
  logic write_store1_q;
  logic [2:0] stage_q;
  logic [4:0] batch_issue_q;
  logic [4:0] out_count_q;
  logic [1:0] gap_q;
  logic read_issue_c;
  logic final_stage_c;
  logic [1:0] issue_gap_c;
  logic [2:0] transpose_stage_c;
  logic [2:0] writer_stage_c;

  logic read_valid_q;
  logic [2:0] read_stage_q;
  logic [3:0] read_batch_q;
  logic       read_final_q;
  logic [6:0] step_twiddle_addr;
  logic step_in_valid;
  logic step_out_valid;
  mrec_res_t step_x0 [0:15];
  mrec_res_t step_x1 [0:15];
  mrec_res_t step_x2 [0:15];
  mrec_res_t step_x3 [0:15];
  mrec_res_t step_y0 [0:15];
  mrec_res_t step_y1 [0:15];
  mrec_res_t step_y2 [0:15];
  mrec_res_t step_y3 [0:15];

  logic [7:0] tag_q [0:TAG_DEPTH-1];
  logic [TAG_AW-1:0] tag_wr_ptr_q;
  logic [TAG_AW-1:0] tag_rd_ptr_q;
  logic [2:0] out_stage_c;
  logic [3:0] out_batch_c;
  logic       out_final_c;

  logic writer_start;
  logic writer_busy;
  logic writer_done;
  logic [3:0] writer_wr_en [0:15];
  logic [3:0] writer_wr_addr [0:15];
  mrec_res_t writer_wr_data [0:15][0:3];

  logic [3:0] store0_wr_en [0:15];
  logic [3:0] store0_wr_addr [0:15];
  mrec_res_t store0_wr_data [0:15][0:3];
  logic store0_rd_en;
  logic [3:0] store0_rd_addr [0:15];
  logic [WORD_W-1:0] store0_rd_word [0:15];

  logic [3:0] store1_wr_en [0:15];
  logic [3:0] store1_wr_addr [0:15];
  mrec_res_t store1_wr_data [0:15][0:3];
  logic store1_rd_en;
  logic [3:0] store1_rd_addr [0:15];
  logic [WORD_W-1:0] store1_rd_word [0:15];

  logic final_wr_en;
  logic [3:0] final_wr_addr;
  mrec_res_t final_wr_data_words [0:15][0:3];

  assign busy = busy_q;
  assign done = done_q;
  assign final_stage_c = inverse_mode_q ? (stage_q == 3'd0) : (stage_q == LAST_STAGE[2:0]);
  assign transpose_stage_c = inverse_mode_q ? (stage_q - 3'd1) : stage_q;
  assign writer_stage_c = inverse_mode_q ? (out_stage_c - 3'd1) : out_stage_c;
  assign read_issue_c = busy_q && (batch_issue_q < BATCHES[4:0]) && (gap_q == 2'd0);
  assign step_in_valid = read_valid_q;
  assign step_twiddle_addr = (7'(read_stage_q) * 7'd16) + {3'd0, read_batch_q};
  assign {out_final_c, out_batch_c, out_stage_c} = tag_q[tag_rd_ptr_q];
  assign writer_start = step_out_valid && !out_final_c;
  assign final_wr_en = step_out_valid && out_final_c;
  assign final_wr_addr = out_batch_c;

  function automatic logic [1:0] phase_last_for_stage(input logic [2:0] stage);
    begin
      unique case (stage)
        3'd0: phase_last_for_stage = 2'd3;
        3'd1: phase_last_for_stage = 2'd3;
        default: phase_last_for_stage = 2'd0;
      endcase
    end
  endfunction

  always_comb begin
    issue_gap_c = final_stage_c ? 2'd0 : phase_last_for_stage(transpose_stage_c);
  end

  ntt46_mrec_radix4_slot16_store_sameaddr #(
    .DEPTH(16)
  ) u_store0 (
    .clk(clk),
    .wr_en(store0_wr_en),
    .wr_addr(store0_wr_addr),
    .wr_data(store0_wr_data),
    .rd_en(store0_rd_en),
    .rd_addr(store0_rd_addr),
    .rd_word(store0_rd_word)
  );

  ntt46_mrec_radix4_slot16_store_sameaddr #(
    .DEPTH(16)
  ) u_store1 (
    .clk(clk),
    .wr_en(store1_wr_en),
    .wr_addr(store1_wr_addr),
    .wr_data(store1_wr_data),
    .rd_en(store1_rd_en),
    .rd_addr(store1_rd_addr),
    .rd_word(store1_rd_word)
  );

  ntt46_mrec_radix4_bidir_step16_n1024 #(
    .TWIDDLE_FWD_MEM(TWIDDLE_FWD_MEM),
    .TWIDDLE_INV_MEM(TWIDDLE_INV_MEM)
  ) u_step (
    .clk(clk),
    .rst(rst),
    .in_valid(step_in_valid),
    .inverse(inverse_mode_q),
    .stage0_active_mask(4'b1111),
    .twiddle_addr(step_twiddle_addr),
    .x0_in(step_x0),
    .x1_in(step_x1),
    .x2_in(step_x2),
    .x3_in(step_x3),
    .out_valid(step_out_valid),
    .y0_out(step_y0),
    .y1_out(step_y1),
    .y2_out(step_y2),
    .y3_out(step_y3)
  );

  ntt46_mrec_radix4_transpose_writer16_n1024 u_writer (
    .clk(clk),
    .rst(rst),
    .start(writer_start),
    .stage_idx(writer_stage_c),
    .batch_idx(out_batch_c),
    .y0_in(step_y0),
    .y1_in(step_y1),
    .y2_in(step_y2),
    .y3_in(step_y3),
    .busy(writer_busy),
    .done(writer_done),
    .wr_en(writer_wr_en),
    .wr_addr(writer_wr_addr),
    .wr_data(writer_wr_data)
  );

  always_comb begin
    for (int lane = 0; lane < 16; lane++) begin
      logic [WORD_W-1:0] sel_word;
      sel_word = read_store1_q ? store1_rd_word[lane] : store0_rd_word[lane];
      step_x0[lane] = sel_word[0 +: MREC_DATA_W];
      step_x1[lane] = sel_word[MREC_DATA_W +: MREC_DATA_W];
      step_x2[lane] = sel_word[(2 * MREC_DATA_W) +: MREC_DATA_W];
      step_x3[lane] = sel_word[(3 * MREC_DATA_W) +: MREC_DATA_W];
      final_wr_data_words[lane][0] = step_y0[lane];
      final_wr_data_words[lane][1] = step_y1[lane];
      final_wr_data_words[lane][2] = step_y2[lane];
      final_wr_data_words[lane][3] = step_y3[lane];
    end
  end

  always_comb begin
    store0_rd_en = 1'b0;
    store1_rd_en = 1'b0;
    for (int bank = 0; bank < 16; bank++) begin
      store0_wr_en[bank] = '0;
      store1_wr_en[bank] = '0;
      store0_wr_addr[bank] = '0;
      store1_wr_addr[bank] = '0;
      store0_rd_addr[bank] = '0;
      store1_rd_addr[bank] = '0;
      for (int slot = 0; slot < 4; slot++) begin
        store0_wr_data[bank][slot] = '0;
        store1_wr_data[bank][slot] = '0;
      end
    end

    if (read_issue_c) begin
      if (!read_store1_q) begin
        store0_rd_en = 1'b1;
        for (int bank = 0; bank < 16; bank++) store0_rd_addr[bank] = batch_issue_q[3:0];
      end else begin
        store1_rd_en = 1'b1;
        for (int bank = 0; bank < 16; bank++) store1_rd_addr[bank] = batch_issue_q[3:0];
      end
    end

    if (!busy_q && batch_slot_load_en) begin
      for (int bank = 0; bank < 16; bank++) begin
        store0_wr_en[bank][batch_slot_load_slot] = 1'b1;
        store0_wr_addr[bank] = batch_slot_load_idx;
        store0_wr_data[bank][batch_slot_load_slot] = batch_slot_load_data[(bank * MREC_DATA_W) +: MREC_DATA_W];
      end
    end

    if (!busy_q && batch_load_en) begin
      for (int bank = 0; bank < 16; bank++) begin
        store0_wr_en[bank] = 4'b1111;
        store0_wr_addr[bank] = batch_load_idx;
        for (int slot = 0; slot < 4; slot++) begin
          store0_wr_data[bank][slot] = batch_load_data[((slot * 16 + bank) * MREC_DATA_W) +: MREC_DATA_W];
        end
      end
    end

    if (busy_q && !final_stage_c) begin
      if (!write_store1_q) begin
        for (int bank = 0; bank < 16; bank++) begin
          store0_wr_en[bank] = writer_wr_en[bank];
          store0_wr_addr[bank] = writer_wr_addr[bank];
          for (int slot = 0; slot < 4; slot++) store0_wr_data[bank][slot] = writer_wr_data[bank][slot];
        end
      end else begin
        for (int bank = 0; bank < 16; bank++) begin
          store1_wr_en[bank] = writer_wr_en[bank];
          store1_wr_addr[bank] = writer_wr_addr[bank];
          for (int slot = 0; slot < 4; slot++) store1_wr_data[bank][slot] = writer_wr_data[bank][slot];
        end
      end
    end

    if (busy_q && final_wr_en) begin
      if (!write_store1_q) begin
        for (int bank = 0; bank < 16; bank++) begin
          store0_wr_en[bank] = 4'b1111;
          store0_wr_addr[bank] = final_wr_addr;
          for (int slot = 0; slot < 4; slot++) store0_wr_data[bank][slot] = final_wr_data_words[bank][slot];
        end
      end else begin
        for (int bank = 0; bank < 16; bank++) begin
          store1_wr_en[bank] = 4'b1111;
          store1_wr_addr[bank] = final_wr_addr;
          for (int slot = 0; slot < 4; slot++) store1_wr_data[bank][slot] = final_wr_data_words[bank][slot];
        end
      end
    end
  end

  always_ff @(posedge clk) begin
    if (rst) begin
      busy_q <= 1'b0;
      done_q <= 1'b0;
      final_batch_valid <= 1'b0;
      final_batch_idx <= '0;
      final_batch_data <= '0;
      inverse_mode_q <= 1'b0;
      read_store1_q <= 1'b0;
      write_store1_q <= 1'b1;
      stage_q <= '0;
      batch_issue_q <= '0;
      out_count_q <= '0;
      gap_q <= '0;
      read_valid_q <= 1'b0;
      read_stage_q <= '0;
      read_batch_q <= '0;
      read_final_q <= 1'b0;
      tag_wr_ptr_q <= '0;
      tag_rd_ptr_q <= '0;
      for (int idx = 0; idx < TAG_DEPTH; idx++) tag_q[idx] <= '0;
    end else begin
      done_q <= 1'b0;
      final_batch_valid <= final_wr_en;
      if (final_wr_en) begin
        final_batch_idx <= final_wr_addr;
        for (int lane = 0; lane < 16; lane++) begin
          for (int slot = 0; slot < 4; slot++) begin
            final_batch_data[((slot * 16 + lane) * MREC_DATA_W) +: MREC_DATA_W] <= final_wr_data_words[lane][slot];
          end
        end
      end

      read_valid_q <= read_issue_c;
      if (read_issue_c) begin
        read_stage_q <= stage_q;
        read_batch_q <= batch_issue_q[3:0];
        read_final_q <= final_stage_c;
        batch_issue_q <= batch_issue_q + 5'd1;
        gap_q <= issue_gap_c;
      end else if (busy_q && (gap_q != 2'd0)) begin
        gap_q <= gap_q - 2'd1;
      end

      if (step_in_valid) begin
        tag_q[tag_wr_ptr_q] <= {read_final_q, read_batch_q, read_stage_q};
        tag_wr_ptr_q <= tag_wr_ptr_q + {{(TAG_AW-1){1'b0}}, 1'b1};
      end

      if (step_out_valid) begin
        tag_rd_ptr_q <= tag_rd_ptr_q + {{(TAG_AW-1){1'b0}}, 1'b1};
      end

      if (writer_done || final_wr_en) begin
        out_count_q <= out_count_q + 5'd1;
        if ((out_count_q + 5'd1) == BATCHES[4:0]) begin
          if (final_stage_c) begin
            busy_q <= 1'b0;
            done_q <= 1'b1;
          end else begin
            stage_q <= inverse_mode_q ? (stage_q - 3'd1) : (stage_q + 3'd1);
            read_store1_q <= !read_store1_q;
            write_store1_q <= !write_store1_q;
            batch_issue_q <= '0;
            out_count_q <= '0;
            gap_q <= '0;
            tag_wr_ptr_q <= '0;
            tag_rd_ptr_q <= '0;
          end
        end
      end

      if (start && !busy_q) begin
        busy_q <= 1'b1;
        done_q <= 1'b0;
        final_batch_valid <= 1'b0;
        inverse_mode_q <= inverse;
        read_store1_q <= 1'b0;
        write_store1_q <= 1'b1;
        stage_q <= inverse ? LAST_STAGE[2:0] : 3'd0;
        batch_issue_q <= '0;
        out_count_q <= '0;
        gap_q <= '0;
        read_valid_q <= 1'b0;
        tag_wr_ptr_q <= '0;
        tag_rd_ptr_q <= '0;
      end
    end
  end

endmodule
