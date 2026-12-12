module ntt46_fact_ip_v1_crt2_reconstruct #(
  parameter longint unsigned P1 = 520193,
  parameter longint unsigned P2 = 254977,
  parameter longint unsigned P2_INV_MOD_P1 = 150637,
  parameter longint unsigned P1_INV_MOD_P2 = 181141
) (
  input  logic [18:0]        residue_p1,
  input  logic [18:0]        residue_p2,
  output logic signed [31:0] signed_value
);

  localparam longint unsigned PRODUCT = P1 * P2;
  localparam longint unsigned HALF_PRODUCT = PRODUCT >> 1;
  localparam logic [63:0] P1_U = P1[63:0];
  localparam logic [63:0] P2_U = P2[63:0];
  localparam logic [63:0] P2_INV_MOD_P1_U = P2_INV_MOD_P1[63:0];
  localparam logic [63:0] P1_INV_MOD_P2_U = P1_INV_MOD_P2[63:0];
  localparam logic [63:0] PRODUCT_U = PRODUCT[63:0];
  localparam logic [63:0] HALF_PRODUCT_U = HALF_PRODUCT[63:0];

  logic [63:0] term1_c;
  logic [63:0] term2_c;
  logic [63:0] sum_c;
  logic [63:0] mod_c;
  logic signed [63:0] signed_c;

  always_comb begin
    term1_c = {45'd0, residue_p1} * P2_U * P2_INV_MOD_P1_U;
    term2_c = {45'd0, residue_p2} * P1_U * P1_INV_MOD_P2_U;
    sum_c = term1_c + term2_c;
    mod_c = sum_c % PRODUCT_U;
    if (mod_c > HALF_PRODUCT_U) begin
      signed_c = $signed(mod_c) - $signed(PRODUCT_U);
    end else begin
      signed_c = $signed(mod_c);
    end
    signed_value = signed_c[31:0];
  end

endmodule

module ntt46_fact_ip_v1_crt2_reconstruct_pipe #(
  parameter longint unsigned P1 = 520193,
  parameter longint unsigned P2 = 254977,
  parameter longint unsigned P1_INV_MOD_P2 = 181141
) (
  input  logic               clk,
  input  logic               rst,
  input  logic               in_valid,
  input  logic [18:0]        residue_p1,
  input  logic [18:0]        residue_p2,
  input  logic [1:0]         in_cout,
  input  logic [9:0]         in_idx,
  output logic               out_valid,
  output logic signed [31:0] signed_value,
  output logic [1:0]         out_cout,
  output logic [9:0]         out_idx,
  output logic               pipe_busy
);

  import ntt46_mrec_params_pkg::*;
  import ntt46_mrec_arith_pkg::*;

  localparam longint unsigned PRODUCT = P1 * P2;
  localparam longint unsigned HALF_PRODUCT = PRODUCT >> 1;
  localparam logic [63:0] P1_U = P1[63:0];
  localparam logic [63:0] P2_U = P2[63:0];
  localparam logic [63:0] PRODUCT_U = PRODUCT[63:0];
  localparam logic [63:0] HALF_PRODUCT_U = HALF_PRODUCT[63:0];
  localparam logic [18:0] P1_19 = P1[18:0];
  localparam logic [18:0] P2_19 = P2[18:0];
  localparam logic [18:0] TWO_P2_19 = P2_19 + P2_19;
  localparam logic [MREC_DATA_W-1:0] P1_INV_MOD_P2_RES = P1_INV_MOD_P2[MREC_DATA_W-1:0];

  logic [18:0] r1_mod_p2_c;
  logic [18:0] delta_c;

  // Virtex-7 DSP48E1-tuned 8-stage CRT reconstruction pipeline (1 single DSP48E1 per multiply, zero cascade!)
  logic valid_s0, valid_s1, valid_s1b, valid_s2, valid_s3, valid_s4a, valid_s4b;
  logic [18:0] r1_s0, r1_s1, r1_s1b, r1_s2, r1_s3, r1_s4a;
  logic [MREC_DATA_W-1:0] delta_s0;
  logic [1:0] cout_s0, cout_s1, cout_s1b, cout_s2, cout_s3, cout_s4a, cout_s4b;
  logic [9:0] idx_s0, idx_s1, idx_s1b, idx_s2, idx_s3, idx_s4a, idx_s4b;

  (* use_dsp = "yes" *) logic [34:0] prod_lo_s1;
  (* use_dsp = "no"  *) logic [17:0] prod_hi_s1;
  logic [MREC_REDUCE_W-1:0] fold1_s1b;
  logic [MREC_REDUCE_W-1:0] fold23_s2;
  logic [MREC_DATA_W-1:0] t_s3;
  logic [MREC_PROD_W-1:0] product_s1_c;
  (* use_dsp = "yes" *) logic [35:0] p1t_lo_s4a;
  (* use_dsp = "no"  *) logic [18:0] p1t_hi_s4a;
  (* use_dsp = "no"  *) logic [63:0] full_x_s4b;
  logic signed [63:0] signed_s4_c;

  always_comb begin
    if (residue_p1 >= TWO_P2_19) begin
      r1_mod_p2_c = residue_p1 - TWO_P2_19;
    end else if (residue_p1 >= P2_19) begin
      r1_mod_p2_c = residue_p1 - P2_19;
    end else begin
      r1_mod_p2_c = residue_p1;
    end

    if (residue_p2 >= r1_mod_p2_c) begin
      delta_c = residue_p2 - r1_mod_p2_c;
    end else begin
      delta_c = residue_p2 + P2_19 - r1_mod_p2_c;
    end

    product_s1_c = {({1'b0, prod_lo_s1[34:17]} + {1'b0, prod_hi_s1}), prod_lo_s1[16:0]};

    if (full_x_s4b > HALF_PRODUCT_U) begin
      signed_s4_c = $signed(full_x_s4b) - $signed(PRODUCT_U);
    end else begin
      signed_s4_c = $signed(full_x_s4b);
    end
  end

  always_ff @(posedge clk) begin
    if (rst) begin
      valid_s0 <= 1'b0;
      valid_s1 <= 1'b0;
      valid_s1b <= 1'b0;
      valid_s2 <= 1'b0;
      valid_s3 <= 1'b0;
      valid_s4a <= 1'b0;
      valid_s4b <= 1'b0;
      out_valid <= 1'b0;
      r1_s0 <= '0; r1_s1 <= '0; r1_s1b <= '0; r1_s2 <= '0; r1_s3 <= '0; r1_s4a <= '0;
      delta_s0 <= '0;
      cout_s0 <= '0; cout_s1 <= '0; cout_s1b <= '0; cout_s2 <= '0; cout_s3 <= '0; cout_s4a <= '0; cout_s4b <= '0;
      idx_s0 <= '0; idx_s1 <= '0; idx_s1b <= '0; idx_s2 <= '0; idx_s3 <= '0; idx_s4a <= '0; idx_s4b <= '0;
      prod_lo_s1 <= '0; prod_hi_s1 <= '0; fold1_s1b <= '0;
      fold23_s2 <= '0; t_s3 <= '0;
      p1t_lo_s4a <= '0; p1t_hi_s4a <= '0; full_x_s4b <= '0;
      signed_value <= '0;
      out_cout <= '0;
      out_idx <= '0;
    end else begin
      valid_s0  <= in_valid;
      valid_s1  <= valid_s0;
      valid_s1b <= valid_s1;
      valid_s2  <= valid_s1b;
      valid_s3  <= valid_s2;
      valid_s4a <= valid_s3;
      valid_s4b <= valid_s4a;
      out_valid <= valid_s4b;

      r1_s0  <= residue_p1;
      r1_s1  <= r1_s0;
      r1_s1b <= r1_s1;
      r1_s2  <= r1_s1b;
      r1_s3  <= r1_s2;
      r1_s4a <= r1_s3;

      delta_s0 <= mrec_res_t'(delta_c[MREC_DATA_W-1:0]);

      cout_s0 <= in_cout; cout_s1 <= cout_s0; cout_s1b <= cout_s1; cout_s2 <= cout_s1b;
      cout_s3 <= cout_s2; cout_s4a <= cout_s3; cout_s4b <= cout_s4a; out_cout <= cout_s4b;

      idx_s0 <= in_idx; idx_s1 <= idx_s0; idx_s1b <= idx_s1; idx_s2 <= idx_s1b;
      idx_s3 <= idx_s2; idx_s4a <= idx_s3; idx_s4b <= idx_s4a; out_idx <= idx_s4b;

      // s1: delta_s0 (18b) * P1_INV_MOD_P2_RES (18b) split into 18x17 (1 DSP48E1) + 18x1 (LUT)
      prod_lo_s1  <= delta_s0 * P1_INV_MOD_P2_RES[16:0];
      prod_hi_s1  <= P1_INV_MOD_P2_RES[17] ? delta_s0 : 18'd0;
      fold1_s1b   <= pseudo_mersenne_fold_product(product_s1_c);
      fold23_s2   <= pseudo_mersenne_fold_reduced(pseudo_mersenne_fold_reduced(fold1_s1b));
      t_s3        <= pseudo_mersenne_normalize(pseudo_mersenne_fold_reduced(fold23_s2));
      // s4a: P1_19 (19b) * t_s3 (18b) split into 19x17 (1 DSP48E1) + 19x1 (LUT)
      p1t_lo_s4a  <= P1_19 * t_s3[16:0];
      p1t_hi_s4a  <= t_s3[17] ? P1_19 : 19'd0;
      full_x_s4b  <= {28'd0, p1t_lo_s4a} + {28'd0, p1t_hi_s4a, 17'd0} + {45'd0, r1_s4a};
      signed_value <= signed_s4_c[31:0];
    end
  end

  assign pipe_busy = valid_s0 || valid_s1 || valid_s1b || valid_s2 || valid_s3 || valid_s4a || valid_s4b || out_valid;

endmodule
