module fact_serial_base (
  input logic clk, rst, task_start,
  input logic [8:0] cfg_nh,
  input logic [4:0] cfg_cin, cfg_cout,
  output logic tile_req_valid,
  output logic [4:0] tile_ci_base, tile_co_base,
  output logic [2:0] tile_ci_cnt, tile_co_cnt,
  input logic x_valid,
  output logic x_ready,
  input logic [3:0] x_data,
  output logic y_valid,
  input logic y_ready,
  output logic [31:0] y_data,
  output logic task_busy, task_done, cfg_error
);
  logic pack_ready, preload_valid, preload_ready, tile_loaded;
  logic [63:0] preload_data_vec;
  logic preload_is_h;
  logic [1:0] preload_cin, preload_cout;
  logic [4:0] preload_group;
  logic group_out_ready, group_out_done;
  logic [4:0] group_co_base;
  logic [2:0] group_co_cnt;
  logic y_read_en, y_read_valid, unpack_ready;
  logic [511:0] y_read_data_vec;
  logic [1:0] y_read_cout;
  logic [5:0] y_read_group;
  logic pending_q, all_requested_q;
  logic [11:0] delivered_q;
  logic bypass_active;
  logic [31:0] sum_core_cycles, sum_wall_cycles, accum_cycles;

  wire preload_end = preload_group == 31;
  wire last_input = {1'b0, preload_cin} + 3'd1 == tile_ci_cnt;
  wire last_filter = {1'b0, preload_cout} + 3'd1 == tile_co_cnt;
  wire packet_fire = preload_valid && preload_ready;
  assign tile_loaded = packet_fire && preload_is_h && preload_end && last_input && last_filter;
  assign x_ready = tile_req_valid && pack_ready;

  pack16 u_pack (
    .clk, .rst, .in_valid(x_valid && tile_req_valid), .in_ready(pack_ready), .in_data(x_data),
    .out_valid(preload_valid), .out_ready(preload_ready), .out_data(preload_data_vec)
  );
  unpack16 u_unpack (
    .clk, .rst, .in_valid(y_read_valid), .in_ready(unpack_ready), .in_data(y_read_data_vec),
    .out_valid(y_valid), .out_ready(y_ready), .out_data(y_data)
  );

  // Reserve the serializer before issuing an unstallable native read response.
  assign y_read_en = group_out_ready && !all_requested_q && !pending_q && unpack_ready;
  assign group_out_done = group_out_ready && y_valid && y_ready &&
                          ({1'b0, delivered_q} + 13'd1 == {group_co_cnt, 10'd0});

  always_ff @(posedge clk) begin
    if (rst) begin
      preload_is_h <= 0;
      preload_cin <= 0;
      preload_cout <= 0;
      preload_group <= 0;
    end else if (packet_fire) begin
      preload_group <= preload_group + 1'b1;
      if (preload_end) begin
        preload_cin <= last_input ? 2'd0 : preload_cin + 1'b1;
        if (last_input) begin
          if (!preload_is_h) preload_is_h <= 1;
          else begin
            preload_cout <= last_filter ? 2'd0 : preload_cout + 1'b1;
            if (last_filter) preload_is_h <= 0;
          end
        end
      end
    end
  end

  always_ff @(posedge clk) begin
    if (rst || !group_out_ready || group_out_done) begin
      pending_q <= 0;
      all_requested_q <= 0;
      y_read_cout <= 0;
      y_read_group <= 0;
      delivered_q <= 0;
    end else begin
      if (y_read_valid) pending_q <= 0;
      if (y_read_en) begin
        pending_q <= 1;
        y_read_group <= y_read_group + 1'b1;
        if (y_read_group == 63) begin
          if ({1'b0, y_read_cout} + 3'd1 == group_co_cnt) all_requested_q <= 1;
          else y_read_cout <= y_read_cout + 1'b1;
        end
      end
      if (y_valid && y_ready) delivered_q <= delivered_q + 1'b1;
    end
  end

  ntt46_fact_int4_wide_tiling u_e3 (
    .cfg_r14_sep_mode(1'b0), .*
  );
endmodule
