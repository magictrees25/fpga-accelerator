`timescale 1ns / 1ps

// P8-G6 layer3.1.conv1, mode 2 only. Both shapes share the same control,
// datapath and runtime inputs. Each group uses four slots per channel chunk.
module fpga_system_top_p8g6_layer31_shape_tile #(
    parameter bit ACT_REUSE = 1'b1,
    parameter bit MASK_TAIL_CENTERS = 1'b1,
    parameter bit SQUARE = 1'b1
) (
    input  logic clk, rst_n, start,
    input  logic [1:0] cfg_mode,
    input  logic [15:0] cfg_valid_positions,
    input  logic [255:0] channel_bias, channel_multiplier,
    output logic load_req, load_act_req, load_weight_req,
    output logic [3:0] load_m_addr,
    output logic [1:0] load_c_tile,
    input  logic load_done,
    input  logic fmap_wr_en,
    input  logic [15:0] fmap_wr_addr,
    input  logic [7:0] fmap_wr_data,
    input  logic weight_wr_en,
    input  logic [15:0] weight_wr_addr,
    input  logic [63:0] weight_wr_data,
    input  logic skip_wr_en,
    input  logic [3:0] skip_wr_addr,
    input  logic [255:0] skip_wr_data,
    input  logic out_rd_en,
    input  logic [15:0] out_rd_addr,
    input  logic [2:0] out_rd_lane_sel,
    output logic signed [31:0] out_rd_data,
    output logic out_rd_valid, out_rd_lane_valid, busy, done, any_overflow
);
    localparam logic [1:0] WINDOW_REUSE_MODE = 2'd2;
    localparam logic [1:0] LAST_CT = 2'd3;
    localparam int ACT_BYTES = SQUARE ? 1024 : 1152;
    localparam logic [15:0] K_LEN = 16'd576;
    typedef enum logic [2:0] {
        IDLE, LOAD, START_K, WAIT_K, SEND_POST, WAIT_POST, FINISH
    } state_t;
    state_t state;

    logic [1:0] mode_q, group_id, slot_idx, chunk_idx;
    logic [3:0] seq_idx, m_idx;
    logic [2:0] rd_lane_q;
    logic [255:0] bias_q, mult_q;
    logic k_done, pair_req_en, feed_valid, array_enable;
    logic clear_acc, clear_pipe, valid_reset, data_valid_in, act_valid;
    logic [15:0] fetch_k_base, k_base, act_pair_packed, act_pair_mem, act_rd_pair;
    logic [4:0] kernel_pixel, row_gap, window_pixel;
    logic [1:0] wgt_rsp_valid;
    logic [63:0] act_in_packed;
    logic [127:0] wgt_pair_packed, wgt_pair_in_packed;
    logic [255:0] acc_out_packed, chunk_result;
    logic array_overflow, sum_wr_en, raw_valid, post_write;
    logic [255:0] partial_sum [0:3];
    logic [255:0] selected_sum, next_sum, post_input, post_data, rd_data;
    logic [7:0] post_valid, post_overflow, rd_mask;
    (* ram_style = "distributed" *) logic [255:0] skip_mem [0:15];

    // Schedule by group and slot. The output address is row-major {y, x}.
    assign group_id = seq_idx[3:2];
    assign slot_idx = seq_idx[1:0];
    assign m_idx = SQUARE ? {group_id[1], slot_idx[1], group_id[0], slot_idx[0]} : seq_idx;
    assign load_m_addr = m_idx;
    assign load_c_tile = chunk_idx;
    assign load_req = (state == LOAD);
    assign load_act_req = load_req && slot_idx == 2'd0;
    assign load_weight_req = load_req && slot_idx == 2'd0;
    assign busy = (state != IDLE && state != FINISH);
    assign done = (state == FINISH);
    assign sum_wr_en = (state == WAIT_K) && k_done;
    assign selected_sum = partial_sum[slot_idx];
    assign post_input = selected_sum;
    assign raw_valid = (state == SEND_POST);
    assign post_write = (state == WAIT_POST) && (&post_valid);
    assign any_overflow = array_overflow || (|(post_overflow & post_valid));

    always_ff @(posedge clk) begin
        if (skip_wr_en && state == IDLE)
            skip_mem[skip_wr_addr] <= skip_wr_data;
        if (sum_wr_en)
            partial_sum[slot_idx] <= next_sum;
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= IDLE;
            mode_q <= '0;
            seq_idx <= '0;
            chunk_idx <= '0;
            bias_q <= '0;
            mult_q <= '0;
            rd_lane_q <= '0;
        end else begin
            if (out_rd_en) rd_lane_q <= out_rd_lane_sel;
            case (state)
                IDLE: if (start) begin
                    mode_q <= cfg_mode;
                    bias_q <= channel_bias;
                    mult_q <= channel_multiplier;
                    seq_idx <= '0;
                    chunk_idx <= '0;
                    state <= LOAD;
                end
                LOAD: if (load_done && !fmap_wr_en && !weight_wr_en)
                    state <= START_K;
                START_K: state <= WAIT_K;
                WAIT_K: if (k_done) begin
                    // Wrap to slot 0 after each chunk. Keep the group until
                    // all four completed sums have been written to output BRAM.
                    seq_idx[1:0] <= slot_idx + 2'd1;
                    if (slot_idx == 2'd3 && chunk_idx == LAST_CT) begin
                        state <= SEND_POST;
                    end else begin
                        if (slot_idx == 2'd3) chunk_idx <= chunk_idx + 2'd1;
                        state <= LOAD;
                    end
                end
                SEND_POST: state <= WAIT_POST;
                WAIT_POST: if (post_write) begin
                    if (slot_idx != 2'd3) begin
                        seq_idx[1:0] <= slot_idx + 2'd1;
                        state <= SEND_POST;
                    end else if (group_id == 2'd3) begin
                        state <= FINISH;
                    end else begin
                        seq_idx <= {group_id + 2'd1, 2'd0};
                        chunk_idx <= '0;
                        state <= LOAD;
                    end
                end
                FINISH: state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end

    // Clear the PE on every segment. Only the slot sums persist across chunks.
    k_tile_controller_p2 #(.K_ADDR_WIDTH(16), .USE_K_TILE_BASE(1'b0)) u_kctrl (
        .clk(clk), .rst_n(rst_n), .start(state == START_K),
        .clear_acc_on_start(1'b1), .k_len(K_LEN), .k_tile_base(16'd0),
        .act_pair_packed(act_pair_packed), .act_rsp_valid({2{act_valid}}),
        .wgt_pair_packed(wgt_pair_packed), .wgt_rsp_valid(wgt_rsp_valid),
        .pair_req_en(pair_req_en), .fetch_k_base(fetch_k_base), .k_base(k_base),
        .array_enable(array_enable), .feed_valid(feed_valid), .clear_acc(clear_acc),
        .clear_pipe(clear_pipe), .valid_reset(valid_reset), .data_valid_in(data_valid_in),
        .act_in_packed(act_in_packed), .wgt_pair_in_packed(wgt_pair_in_packed),
        .acc_out_packed(acc_out_packed), .busy(), .done(k_done), .result_packed(chunk_result)
    );
    systolic_array_p2 u_array (
        .clk(clk), .rst_n(rst_n), .enable(array_enable), .clear_acc(clear_acc),
        .clear_pipe(clear_pipe), .valid_reset(valid_reset), .act_in_packed(act_in_packed),
        .wgt_pair_in_packed(wgt_pair_in_packed), .data_valid_in(data_valid_in),
        .data_valid_out(), .acc_out_packed(acc_out_packed), .any_overflow(array_overflow)
    );
    // The three kernel rows span window rows of four or six pixels.
    // Keep both the row gap and the slot offset at five bits.
    assign kernel_pixel = {1'b0, fetch_k_base[9:6]};
    assign row_gap = (kernel_pixel < 5'd3) ? 5'd0 :
                     (kernel_pixel < 5'd6) ? (SQUARE ? 5'd1 : 5'd3) :
                                               (SQUARE ? 5'd2 : 5'd6);
    assign window_pixel = kernel_pixel + row_gap
                        + (SQUARE ? {2'b00, slot_idx[1], 1'b0, slot_idx[0]} : {3'b000, slot_idx});
    assign act_rd_pair = {6'b0, window_pixel, fetch_k_base[5:1]};

    conv_activation_bram_shared_p5 #(.ADDR_WIDTH(16), .MAX_BYTES(ACT_BYTES)) u_activation (
        .clk(clk), .rst_n(rst_n), .wr_en(fmap_wr_en && load_act_req),
        .wr_addr(fmap_wr_addr), .wr_data(fmap_wr_data), .rd_en(pair_req_en),
        .rd_addr(act_rd_pair), .rd_data(act_pair_mem), .rd_valid(act_valid)
    );
    if (MASK_TAIL_CENTERS) begin : gen_tail_mask
        logic [15:0] valid_positions_q;
        logic valid_center_q;

        // Capture the Tile mask at start and select the center before issuing
        // the segment's first BRAM read. Keep all request and FEED cycles.
        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n) begin
                valid_positions_q <= '0;
                valid_center_q <= 1'b0;
            end else begin
                if (state == IDLE && start) valid_positions_q <= cfg_valid_positions;
                if (state == START_K) valid_center_q <= valid_positions_q[m_idx];
            end
        end
        assign act_pair_packed = valid_center_q ? act_pair_mem : 16'd0;
    end else begin : gen_all_centers
        assign act_pair_packed = act_pair_mem;
    end

    conv_weight_bram_reader_p5_shared #(.ADDR_WIDTH(16), .K_MAX(576)) u_weight (
        .clk(clk), .rst_n(rst_n), .n_base(16'd0), .k_len(K_LEN),
        .pair_req_en(pair_req_en), .fetch_k_base(fetch_k_base),
        .wr_en(weight_wr_en && load_weight_req), .wr_addr(weight_wr_addr), .wr_data(weight_wr_data),
        .wgt_pair_packed(wgt_pair_packed), .wgt_rsp_valid(wgt_rsp_valid)
    );

    for (genvar lane = 0; lane < 8; lane++) begin : gen_lane
        logic signed [31:0] chunk_lane, saved_lane;
        assign chunk_lane = $signed(chunk_result[lane*32 +: 32]);
        assign saved_lane = $signed(selected_sum[lane*32 +: 32]);
        assign next_sum[lane*32 +: 32] = (chunk_idx == 2'd0) ? chunk_lane : saved_lane + chunk_lane;

        requant_branch_p8b u_post (
            .clk(clk), .rst_n(rst_n), .in_valid(raw_valid), .in_acc($signed(post_input[lane*32 +: 32])),
            .in_bias($signed(bias_q[lane*32 +: 32])), .in_multiplier($signed(mult_q[lane*32 +: 32])),
            .in_skip($signed(skip_mem[m_idx][lane*32 +: 32])),
            .in_residual_en(mode_q == WINDOW_REUSE_MODE), .in_relu_en(1'b1),
            .out_valid(post_valid[lane]), .out_overflow(post_overflow[lane]), .out_data(post_data[lane*32 +: 32])
        );
    end

    output_bram #(.ADDR_WIDTH(16), .DATA_WIDTH(32), .LANES(8), .DEPTH(16)) u_output (
        .clk(clk), .rst_n(rst_n), .wr_en(post_write), .wr_addr({12'd0, m_idx}),
        .wr_data(post_data), .wr_mask(8'hff), .rd_en(out_rd_en), .rd_addr(out_rd_addr),
        .rd_data(rd_data), .rd_mask(rd_mask), .rd_valid(out_rd_valid)
    );
    assign out_rd_data = $signed(rd_data[rd_lane_q*32 +: 32]);
    assign out_rd_lane_valid = out_rd_valid && rd_mask[rd_lane_q];

    // synthesis translate_off
    initial begin
        if (!ACT_REUSE) $fatal(1, "P8-G6 Tile: joint reuse requires ACT_REUSE");
    end

    always @(posedge clk) if (rst_n) begin
        if (start && (state != IDLE || skip_wr_en || cfg_mode !== WINDOW_REUSE_MODE))
            $fatal(1, "P8-G6 Tile: illegal start or mode other than 2");
        if (start && MASK_TAIL_CENTERS && $isunknown(cfg_valid_positions))
            $fatal(1, "P8-G6 Tile: unknown valid-position mask");
        if (load_act_req !== (load_req && slot_idx == 2'd0) ||
            load_weight_req !== (load_req && slot_idx == 2'd0))
            $fatal(1, "P8-G6 Tile: invalid load requests group=%0d slot=%0d", group_id, slot_idx);
        if (pair_req_en && ($isunknown(act_rd_pair) || act_rd_pair >= 16'(ACT_BYTES/2)))
            $fatal(1, "P8-G6 Tile: activation pair outside window addr=%0d", act_rd_pair);
        if ((fmap_wr_en || weight_wr_en || load_done) && !load_req)
            $fatal(1, "P8-G6 Tile: host write or ack outside load request");
        if ((fmap_wr_en && weight_wr_en) || (load_done && (fmap_wr_en || weight_wr_en)))
            $fatal(1, "P8-G6 Tile: overlapping host transfers");
        if (fmap_wr_en && (!load_act_req || $isunknown(fmap_wr_addr) ||
                           fmap_wr_addr >= 16'(ACT_BYTES)))
            $fatal(1, "P8-G6 Tile: invalid activation write at M=%0d C=%0d addr=%0d",
                   m_idx, chunk_idx, fmap_wr_addr);
        if (weight_wr_en && (!load_weight_req || $isunknown(weight_wr_addr) || weight_wr_addr >= K_LEN))
            $fatal(1, "P8-G6 Tile: invalid weight write at M=%0d C=%0d", m_idx, chunk_idx);
        if (skip_wr_en && (state != IDLE || $isunknown(skip_wr_addr)))
            $fatal(1, "P8-G6 Tile: invalid skip preload");
        if (out_rd_en && (busy || $isunknown({out_rd_addr, out_rd_lane_sel}) || out_rd_addr >= 16))
            $fatal(1, "P8-G6 Tile: invalid output read");
        if (post_valid !== 8'h00 && (post_valid !== 8'hff || state != WAIT_POST))
            $fatal(1, "P8-G6 Tile: invalid postprocess write");
    end
    // synthesis translate_on
endmodule
