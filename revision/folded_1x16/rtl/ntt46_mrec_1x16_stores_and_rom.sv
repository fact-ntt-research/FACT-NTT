module ntt46_mrec_radix4_twiddle16_rom #(
  parameter int DEPTH = 80,
  parameter int ADDR_W = $clog2(DEPTH),
  parameter string MEM_FILE = ""
) (
  input  logic                                 clk,
  input  logic                                 rd_en,
  input  logic [ADDR_W-1:0]                    rd_addr,
  output ntt46_mrec_arith_pkg::mrec_res_t      w1_out [0:15],
  output ntt46_mrec_arith_pkg::mrec_res_t      w2_out [0:15],
  output ntt46_mrec_arith_pkg::mrec_res_t      w3_out [0:15]
);

  import ntt46_mrec_params_pkg::*;

  localparam int unsigned LANES = 16;
  localparam int unsigned TW_PER_LANE = 3;
  localparam int unsigned WORD_W = LANES * TW_PER_LANE * MREC_DATA_W;

  (* rom_style = "block" *) logic [WORD_W-1:0] rom [0:DEPTH-1];
  logic [WORD_W-1:0] rd_word_q;
  integer init_idx;

  initial begin
    for (init_idx = 0; init_idx < DEPTH; init_idx++) begin
      rom[init_idx] = '0;
    end
    if (MEM_FILE != "") begin
      $readmemh(MEM_FILE, rom);
    end
  end

  always_ff @(posedge clk) begin
    if (rd_en) begin
      rd_word_q <= rom[rd_addr];
    end
  end

  genvar lane;
  generate
    for (lane = 0; lane < LANES; lane++) begin : g_unpack
      localparam int unsigned BASE = lane * TW_PER_LANE * MREC_DATA_W;
      assign w1_out[lane] = rd_word_q[BASE +: MREC_DATA_W];
      assign w2_out[lane] = rd_word_q[BASE + MREC_DATA_W +: MREC_DATA_W];
      assign w3_out[lane] = rd_word_q[BASE + (2 * MREC_DATA_W) +: MREC_DATA_W];
    end
  endgenerate

endmodule

module ntt46_mrec_radix4_slot16_store_sameaddr #(
  parameter int DEPTH = 16,
  parameter int ADDR_W = $clog2(DEPTH)
) (
  input  logic                                 clk,
  input  logic [3:0]                           wr_en [0:15],
  input  logic [ADDR_W-1:0]                    wr_addr [0:15],
  input  ntt46_mrec_arith_pkg::mrec_res_t      wr_data [0:15][0:3],
  input  logic                                 rd_en,
  input  logic [ADDR_W-1:0]                    rd_addr [0:15],
  output logic [(4*ntt46_mrec_params_pkg::MREC_DATA_W)-1:0] rd_word [0:15]
);

  import ntt46_mrec_arith_pkg::*;
  import ntt46_mrec_params_pkg::*;

  localparam int WORD_W = 4 * MREC_DATA_W;

  genvar bank;
  generate
    for (bank = 0; bank < 16; bank++) begin : g_bank
      (* ram_style = "block" *) logic [WORD_W-1:0] mem [0:DEPTH-1];
      integer init_idx;

      initial begin
        for (init_idx = 0; init_idx < DEPTH; init_idx++) begin
          mem[init_idx] = '0;
        end
      end

      always_ff @(posedge clk) begin
        if (|wr_en[bank]) begin
          for (int wr_slot = 0; wr_slot < 4; wr_slot++) begin
            if (wr_en[bank][wr_slot]) begin
              mem[wr_addr[bank]][(wr_slot * MREC_DATA_W) +: MREC_DATA_W] <= wr_data[bank][wr_slot];
            end
          end
        end
        if (rd_en) begin
          rd_word[bank] <= mem[rd_addr[bank]];
        end
      end
    end
  endgenerate

endmodule

module ntt46_mrec_direct_input_channel_store16 #(
  parameter int WORDS = 16
) (
  input  logic                                               clk,
  input  logic                                               rst,
  input  logic                                               clear,
  input  logic                                               wr_scalar_en,
  input  logic                                               wr_block_idx,
  input  logic [$clog2(WORDS)-1:0]                           wr_word_idx,
  input  logic [3:0]                                         wr_lane_idx,
  input  logic [ntt46_mrec_params_pkg::MREC_DATA_W-1:0]      wr_scalar_data,
  input  logic [$clog2(WORDS)-1:0]                           rd_word_idx,
  output logic [(16*ntt46_mrec_params_pkg::MREC_DATA_W)-1:0] rd_block0_word,
  output logic [(16*ntt46_mrec_params_pkg::MREC_DATA_W)-1:0] rd_block1_word
);

  import ntt46_mrec_params_pkg::*;

  localparam int LANES16 = 16;
  localparam int WORD_W = LANES16 * MREC_DATA_W;
  localparam int AW = $clog2(WORDS);

  (* ram_style = "distributed" *) logic [WORD_W-1:0] mem0_q [0:WORDS-1];
  (* ram_style = "distributed" *) logic [WORD_W-1:0] mem1_q [0:WORDS-1];
  logic [WORDS-1:0] valid0_q;
  logic [WORDS-1:0] valid1_q;

  logic [WORD_W-1:0] assemble_word_q;
  logic assemble_valid_q;
  logic assemble_block_q;
  logic [AW-1:0] assemble_word_idx_q;

  function automatic logic [WORD_W-1:0] merged_word(
    input logic [WORD_W-1:0] base_word,
    input logic [3:0] lane_idx,
    input logic [MREC_DATA_W-1:0] scalar_data
  );
    logic [WORD_W-1:0] tmp;
    begin
      tmp = base_word;
      for (int lane = 0; lane < LANES16; lane++) begin
        if (lane_idx == lane[3:0]) begin
          tmp[(lane * MREC_DATA_W) +: MREC_DATA_W] = scalar_data;
        end
      end
      merged_word = tmp;
    end
  endfunction

  always_comb begin
    rd_block0_word = valid0_q[rd_word_idx] ? mem0_q[rd_word_idx] : '0;
    rd_block1_word = valid1_q[rd_word_idx] ? mem1_q[rd_word_idx] : '0;

    if (assemble_valid_q && (assemble_word_idx_q == rd_word_idx)) begin
      if (!assemble_block_q) begin
        rd_block0_word = assemble_word_q;
      end else begin
        rd_block1_word = assemble_word_q;
      end
    end
  end

  always_ff @(posedge clk) begin
    if (rst || clear) begin
      valid0_q <= '0;
      valid1_q <= '0;
      assemble_word_q <= '0;
      assemble_valid_q <= 1'b0;
      assemble_block_q <= 1'b0;
      assemble_word_idx_q <= '0;
    end else if (wr_scalar_en) begin
      logic same_word;
      logic [WORD_W-1:0] next_word;

      same_word = assemble_valid_q &&
                  (assemble_block_q == wr_block_idx) &&
                  (assemble_word_idx_q == wr_word_idx);
      next_word = merged_word(same_word ? assemble_word_q : '0,
                              wr_lane_idx,
                              wr_scalar_data);

      assemble_word_q <= next_word;
      assemble_block_q <= wr_block_idx;
      assemble_word_idx_q <= wr_word_idx;
      assemble_valid_q <= (wr_lane_idx != 4'd15);

      if (wr_lane_idx == 4'd15) begin
        if (wr_block_idx) begin
          mem1_q[wr_word_idx] <= next_word;
          valid1_q[wr_word_idx] <= 1'b1;
        end else begin
          mem0_q[wr_word_idx] <= next_word;
          valid0_q[wr_word_idx] <= 1'b1;
        end
      end
    end
  end

endmodule

module ntt46_mrec_word_store16 #(
  parameter int WORDS = 16,
  parameter bit USE_VALID = 1'b1
) (
  input  logic                                               clk,
  input  logic                                               rst,
  input  logic                                               clear,
  input  logic                                               wr_en,
  input  logic [$clog2(WORDS)-1:0]                           wr_word_idx,
  input  logic [(16*ntt46_mrec_params_pkg::MREC_DATA_W)-1:0] wr_word_data,
  input  logic [$clog2(WORDS)-1:0]                           rd_word_idx,
  output logic [(16*ntt46_mrec_params_pkg::MREC_DATA_W)-1:0] rd_word_data
);

  import ntt46_mrec_params_pkg::*;

  localparam int LANES16 = 16;

  (* ram_style = "distributed" *) logic [MREC_DATA_W-1:0] mem_q [0:LANES16-1][0:WORDS-1];
  generate
    if (USE_VALID) begin : g_valid
      logic [WORDS-1:0] valid_q;

      always_comb begin
        rd_word_data = '0;
        if (valid_q[rd_word_idx]) begin
          for (int lane = 0; lane < LANES16; lane++) begin
            rd_word_data[(lane * MREC_DATA_W) +: MREC_DATA_W] = mem_q[lane][rd_word_idx];
          end
        end
      end

      always_ff @(posedge clk) begin
        if (rst || clear) begin
          valid_q <= '0;
        end else if (wr_en) begin
          valid_q[wr_word_idx] <= 1'b1;
          for (int lane = 0; lane < LANES16; lane++) begin
            mem_q[lane][wr_word_idx] <= wr_word_data[(lane * MREC_DATA_W) +: MREC_DATA_W];
          end
        end
      end
    end else begin : g_no_valid
      always_comb begin
        for (int lane = 0; lane < LANES16; lane++) begin
          rd_word_data[(lane * MREC_DATA_W) +: MREC_DATA_W] = mem_q[lane][rd_word_idx];
        end
      end

      always_ff @(posedge clk) begin
        if (wr_en) begin
          for (int lane = 0; lane < LANES16; lane++) begin
            mem_q[lane][wr_word_idx] <= wr_word_data[(lane * MREC_DATA_W) +: MREC_DATA_W];
          end
        end
      end
    end
  endgenerate

endmodule
