module fact_serial_82pin (
  input  logic        clk,
  input  logic        rst,
  input  logic        task_start,
  input  logic [8:0]  cfg_nh,
  input  logic [4:0]  cfg_cin,
  input  logic [4:0]  cfg_cout,
  output logic        tile_req_valid,
  output logic [4:0]  tile_ci_base,
  output logic [4:0]  tile_co_base,
  output logic [2:0]  tile_ci_cnt,
  output logic [2:0]  tile_co_cnt,
  input  logic        x_valid,
  output logic        x_ready,
  input  logic [3:0]  x_data,
  output logic        y_valid,
  input  logic        y_ready,
  output logic [31:0] y_data,
  output logic        task_busy,
  output logic        task_done,
  output logic        cfg_error
);
  logic        pack_ready, preload_valid, preload_ready;
  logic [63:0] preload_data_vec;
  logic        x_preload_ready, h_preload_ready;
  logic        preload_is_h;
  logic [1:0]  preload_cin, preload_cout;
  logic [4:0]  preload_group;

  logic        group_out_ready, group_out_done;
  logic [4:0]  group_co_base;
  logic [2:0]  group_co_cnt;
  logic        y_read_en, y_read_ready, y_read_valid, unpack_ready;
  logic [1023:0] y_read_data_vec;
  logic [1:0]  y_read_cout;
  logic [4:0]  y_read_pair;
  logic        pending_q, all_requested_q;
  logic [11:0] delivered_q;

  logic        bypass_active;
  logic [31:0] sum_core_cycles, sum_wall_cycles, accum_cycles;

  wire preload_end = (preload_group == 5'd31);
  wire last_input  = ({1'b0, preload_cin}  + 3'd1 == tile_ci_cnt);
  wire last_filter = ({1'b0, preload_cout} + 3'd1 == tile_co_cnt);
  assign preload_ready = preload_is_h ? h_preload_ready : x_preload_ready;
  wire packet_fire = preload_valid && preload_ready;
  assign x_ready   = tile_req_valid && preload_ready && pack_ready;

  pack16 #(.ITEM_W(4)) u_pack (
    .clk      (clk),
    .rst      (rst),
    .in_valid (x_valid && tile_req_valid && preload_ready),
    .in_ready (pack_ready),
    .in_data  (x_data),
    .out_valid(preload_valid),
    .out_ready(preload_ready),
    .out_data (preload_data_vec)
  );

  unpack32 #(.ITEM_W(32)) u_unpack (
    .clk      (clk),
    .rst      (rst),
    .in_valid (y_read_valid),
    .in_ready (unpack_ready),
    .in_data  (y_read_data_vec),
    .out_valid(y_valid),
    .out_ready(y_ready),
    .out_data (y_data)
  );

  assign y_read_en      = group_out_ready && y_read_ready && !all_requested_q && !pending_q && unpack_ready;
  assign group_out_done = group_out_ready && y_valid && y_ready &&
                          ({1'b0, delivered_q} + 13'd1 == {group_co_cnt, 10'd0});

  always_ff @(posedge clk) begin
    if (rst) begin
      preload_is_h  <= 1'b0;
      preload_cin   <= 2'd0;
      preload_cout  <= 2'd0;
      preload_group <= 5'd0;
    end else if (packet_fire) begin
      preload_group <= preload_group + 5'd1;
      if (preload_end) begin
        preload_cin <= last_input ? 2'd0 : (preload_cin + 2'd1);
        if (last_input) begin
          if (!preload_is_h) begin
            preload_is_h <= 1'b1;
          end else begin
            preload_cout <= last_filter ? 2'd0 : (preload_cout + 2'd1);
            if (last_filter) preload_is_h <= 1'b0;
          end
        end
      end
    end
  end

  always_ff @(posedge clk) begin
    if (rst || !group_out_ready || group_out_done) begin
      pending_q       <= 1'b0;
      all_requested_q <= 1'b0;
      y_read_cout     <= 2'd0;
      y_read_pair     <= 5'd0;
      delivered_q     <= 12'd0;
    end else begin
      if (y_read_valid) pending_q <= 1'b0;
      if (y_read_en) begin
        pending_q   <= 1'b1;
        y_read_pair <= y_read_pair + 5'd1;
        if (y_read_pair == 5'd31) begin
          if ({1'b0, y_read_cout} + 3'd1 == group_co_cnt) all_requested_q <= 1'b1;
          else y_read_cout <= y_read_cout + 2'd1;
        end
      end
      if (y_valid && y_ready) delivered_q <= delivered_q + 12'd1;
    end
  end

  fact_int4_wide_tiled_top u_wide_tiled (
    .clk                (clk),
    .rst                (rst),
    .task_start         (task_start),
    .cfg_nh             (cfg_nh),
    .cfg_cin            (cfg_cin),
    .cfg_cout           (cfg_cout),
    .cfg_r14_sep_mode   (1'b0),
    .tile_req_valid     (tile_req_valid),
    .tile_ci_base       (tile_ci_base),
    .tile_ci_cnt        (tile_ci_cnt),
    .tile_co_base       (tile_co_base),
    .tile_co_cnt        (tile_co_cnt),
    .x_preload_valid    (preload_valid && !preload_is_h),
    .x_preload_cin      (preload_cin),
    .x_preload_group    (preload_group),
    .x_preload_data_vec (preload_data_vec),
    .x_preload_ready    (x_preload_ready),
    .h_preload_valid    (preload_valid && preload_is_h),
    .h_preload_cin      (preload_cin),
    .h_preload_cout     (preload_cout),
    .h_preload_group    (preload_group),
    .h_preload_data_vec (preload_data_vec),
    .h_preload_ready    (h_preload_ready),
    .group_out_ready    (group_out_ready),
    .group_co_base      (group_co_base),
    .group_co_cnt       (group_co_cnt),
    .group_out_done     (group_out_done),
    .y_read_en          (y_read_en),
    .y_read_cout        (y_read_cout),
    .y_read_pair        (y_read_pair),
    .y_read_ready       (y_read_ready),
    .y_read_valid       (y_read_valid),
    .y_read_data_vec    (y_read_data_vec),
    .bypass_active      (bypass_active),
    .task_busy          (task_busy),
    .task_done          (task_done),
    .cfg_error          (cfg_error),
    .sum_core_cycles    (sum_core_cycles),
    .sum_wall_cycles    (sum_wall_cycles),
    .accum_cycles       (accum_cycles)
  );
endmodule
