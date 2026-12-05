module pack16 #(
  parameter int ITEM_W = 4
) (
  input  logic                 clk,
  input  logic                 rst,
  input  logic                 in_valid,
  output logic                 in_ready,
  input  logic [ITEM_W-1:0]    in_data,
  output logic                 out_valid,
  input  logic                 out_ready,
  output logic [16*ITEM_W-1:0] out_data
);
  logic [16*ITEM_W-1:0] buffer_q;
  logic [3:0] index_q;
  logic full_q;

  assign in_ready = !rst && (!full_q || out_ready);
  assign out_valid = !rst && (full_q || (index_q == 4'd15 && in_valid));
  assign out_data = full_q ? buffer_q : {in_data, buffer_q[15*ITEM_W-1:0]};

  always_ff @(posedge clk) begin
    if (rst) begin
      index_q <= '0;
      full_q <= 1'b0;
    end else if (full_q) begin
      if (out_ready) begin
        full_q <= 1'b0;
        index_q <= 4'd0;
        if (in_valid) begin
          buffer_q[0 +: ITEM_W] <= in_data;
          index_q <= 4'd1;
        end
      end
    end else if (in_valid) begin
      buffer_q[index_q*ITEM_W +: ITEM_W] <= in_data;
      index_q <= index_q + 4'd1;
      if (index_q == 4'd15) full_q <= !out_ready;
    end
  end
endmodule
