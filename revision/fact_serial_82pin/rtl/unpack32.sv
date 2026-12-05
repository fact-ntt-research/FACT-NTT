module unpack32 #(
  parameter int ITEM_W = 32
) (
  input  logic                 clk,
  input  logic                 rst,
  input  logic                 in_valid,
  output logic                 in_ready,
  input  logic [32*ITEM_W-1:0] in_data,
  output logic                 out_valid,
  input  logic                 out_ready,
  output logic [ITEM_W-1:0]    out_data
);
  logic [32*ITEM_W-1:0] word_q;
  logic [4:0] lane_q;
  logic valid_q;

  assign in_ready  = !rst && (!valid_q || (out_ready && lane_q == 5'd31));
  assign out_valid = !rst && valid_q;
  assign out_data  = word_q[lane_q*ITEM_W +: ITEM_W];

  always_ff @(posedge clk) begin
    if (rst) begin
      valid_q <= 1'b0;
      lane_q  <= 5'd0;
    end else if (in_valid && in_ready) begin
      word_q  <= in_data;
      lane_q  <= 5'd0;
      valid_q <= 1'b1;
    end else if (out_valid && out_ready) begin
      lane_q <= lane_q + 5'd1;
      if (lane_q == 5'd31) valid_q <= 1'b0;
    end
  end
endmodule
