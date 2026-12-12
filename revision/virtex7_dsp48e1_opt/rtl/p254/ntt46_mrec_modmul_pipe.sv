module ntt46_mrec_modmul_pipe #(
  parameter bit EXTRA_STAGE = 1'b0
) (
  input  logic                                clk,
  input  logic                                rst,
  input  logic                                in_valid,
  input  ntt46_mrec_arith_pkg::mrec_res_t     a_in,
  input  ntt46_mrec_arith_pkg::mrec_res_t     b_in,
  output logic                                out_valid,
  output ntt46_mrec_arith_pkg::mrec_res_t     p_out
);

  import ntt46_mrec_arith_pkg::*;
  import ntt46_mrec_params_pkg::*;

  logic valid_s1;
  logic valid_s2;
  (* use_dsp = "yes" *) logic [MREC_PROD_W-1:0] product_s1;
  logic [MREC_REDUCE_W-1:0] fold12_s2;

  generate
    if (EXTRA_STAGE) begin : g_extra_stage
      // Virtex-7 DSP48E1-tuned 4-cycle modular multiplier WITH AREG/BREG=1 + PREG=1
      // and shallow Stage-4 reduction (fold12_s3 < 48,861,571 < 2^26).
      logic valid_s3;
      mrec_res_t a_s1, b_s1;
      (* use_dsp = "yes" *) logic [34:0] prod_lo_s2;
      (* use_dsp = "no"  *) logic [17:0] prod_hi_s2;
      logic [25:0] fold12_s3;
      logic [MREC_PROD_W-1:0]   product_s2_c;
      logic [MREC_REDUCE_W-1:0] fold12_s2_c;

      logic [17:0] s4_lo3;
      logic [7:0]  s4_hi3;
      logic [7:0]  s4_t1_hi;
      logic [20:0] s4_t1;
      logic [20:0] s4_fold3;
      logic [2:0]  s4_hi4;
      logic [15:0] s4_d_pos;
      logic [18:0] s4_d_mp;
      logic [18:0] s4_fold4;
      logic [18:0] s4_fold4_mp;
      mrec_res_t   s4_p_out_c;

      always_comb begin
        product_s2_c = {({1'b0, prod_lo_s2[34:17]} + {1'b0, prod_hi_s2}), prod_lo_s2[16:0]};
        fold12_s2_c  = pseudo_mersenne_fold_reduced(pseudo_mersenne_fold_product(product_s2_c));

        s4_lo3   = fold12_s3[17:0];
        s4_hi3   = fold12_s3[25:18];
        s4_t1_hi = {3'b0, s4_lo3[17:13]} + s4_hi3;
        s4_t1    = {s4_t1_hi, s4_lo3[12:0]};
        s4_fold3 = s4_t1 - {3'b0, s4_hi3, 2'b00, s4_hi3};
        s4_hi4   = s4_fold3[20:18];
        case (s4_hi4)
          3'd0:    begin s4_d_pos = 16'd0;     s4_d_mp = 19'd269311; end
          3'd1:    begin s4_d_pos = 16'd7167;  s4_d_mp = 19'd276478; end
          3'd2:    begin s4_d_pos = 16'd14334; s4_d_mp = 19'd283645; end
          3'd3:    begin s4_d_pos = 16'd21501; s4_d_mp = 19'd290812; end
          3'd4:    begin s4_d_pos = 16'd28668; s4_d_mp = 19'd297979; end
          3'd5:    begin s4_d_pos = 16'd35835; s4_d_mp = 19'd305146; end
          3'd6:    begin s4_d_pos = 16'd43002; s4_d_mp = 19'd312313; end
          default: begin s4_d_pos = 16'd50169; s4_d_mp = 19'd319480; end
        endcase
        s4_fold4    = {1'b0, s4_fold3[17:0]} + {3'b0, s4_d_pos};
        s4_fold4_mp = {1'b0, s4_fold3[17:0]} + s4_d_mp;
        s4_p_out_c  = s4_fold4_mp[18] ? s4_fold4[17:0] : s4_fold4_mp[17:0];
      end

      always_ff @(posedge clk) begin
        if (rst) begin
          valid_s1 <= 1'b0;
          valid_s2 <= 1'b0;
          valid_s3 <= 1'b0;
          a_s1 <= '0;
          b_s1 <= '0;
          prod_lo_s2 <= '0;
          prod_hi_s2 <= '0;
          fold12_s3 <= '0;
          out_valid <= 1'b0;
          p_out <= '0;
        end else begin
          valid_s1 <= in_valid;
          valid_s2 <= valid_s1;
          valid_s3 <= valid_s2;
          out_valid <= valid_s3;

          a_s1 <= a_in;
          b_s1 <= b_in;
          prod_lo_s2 <= a_s1 * b_s1[16:0];
          prod_hi_s2 <= b_s1[17] ? a_s1 : 18'd0;
          fold12_s3  <= fold12_s2_c[25:0];
          p_out      <= s4_p_out_c;
        end
      end
    end else begin : g_base_stage
      always_ff @(posedge clk) begin
        if (rst) begin
          valid_s1 <= 1'b0;
          valid_s2 <= 1'b0;
          product_s1 <= '0;
          fold12_s2 <= '0;
          out_valid <= 1'b0;
          p_out <= '0;
        end else begin
          valid_s1 <= in_valid;
          valid_s2 <= valid_s1;
          out_valid <= valid_s2;

          product_s1 <= a_in * b_in;
          fold12_s2 <= pseudo_mersenne_fold_reduced(pseudo_mersenne_fold_product(product_s1));
          p_out <= pseudo_mersenne_normalize(
            pseudo_mersenne_fold_reduced(pseudo_mersenne_fold_reduced(fold12_s2))
          );
        end
      end
    end
  endgenerate

endmodule

module ntt46_mrec_modmul_const_pipe #(
  parameter int unsigned B_CONST = 1
) (
  input  logic                                clk,
  input  logic                                rst,
  input  logic                                in_valid,
  input  ntt46_mrec_arith_pkg::mrec_res_t     a_in,
  output logic                                out_valid,
  output ntt46_mrec_arith_pkg::mrec_res_t     p_out
);

  import ntt46_mrec_arith_pkg::*;

  ntt46_mrec_modmul_pipe u_mul (
    .clk(clk),
    .rst(rst),
    .in_valid(in_valid),
    .a_in(a_in),
    .b_in(mrec_res_t'(B_CONST)),
    .out_valid(out_valid),
    .p_out(p_out)
  );

endmodule
