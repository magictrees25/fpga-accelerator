`timescale 1ns / 1ps

// P8-F layer3.1.conv1 uses four 64-channel chunks per output position.
// Mode 2 reuses weights across four positions in each row. ACT_REUSE also
// shares a 3x6x64 activation window. Every segment still needs a load ack.
module fpga_system_top_p8f_layer3_1_reuse4_tile #(
    parameter bit ACT_REUSE = 1'b1,
    parameter bit MASK_TAIL_CENTERS = 1'b0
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
    localparam logic [1:0] PROJECTION = 2'd0, WINDOW_REUSE_MODE = 2'd2;
    localparam logic [1:0] LAST_CT = 2'd3;
    localparam int ACT_BYTES = ACT_REUSE ? 1152 : 576;
    typedef enum logic [2:0] {
        IDLE, LOAD, START_K, WAIT_K, SEND_POST, WAIT_POST, FINISH
    } state_t;
    state_t state;

    logic [1:0] mode_q, slot_idx;
    logic [1:0] chunk_idx;
    logic [2:0] rd_lane_q;
    logic [3:0] m_idx;
    logic reuse4, use_window;
    logic [15:0] k_len;
    logic [255:0] bias_q, mult_q;
    logic k_done, pair_req_en, feed_valid, array_enable;
    logic clear_acc, clear_pipe, valid_reset, data_valid_in, act_valid;
    logic [15:0] fetch_k_base, k_base, act_pair_packed, act_pair_mem, act_rd_pair;
    logic [4:0] kernel_pixel, row_gap, window_pixel;
    logic [1:0] wgt_rsp_valid;
    logic [63:0] act_in_packed;
    logic [127:0] wgt_pair_packed, wgt_pair_in_packed;
    logic [255:0] acc_out_packed, chunk_result;
    logic array_overflow, sum_wr_en, raw_valid;
    logic [255:0] partial_sum [0:3];
    logic [255:0] selected_sum, next_sum, post_input, post_data, rd_data;
    logic [7:0] post_valid, post_overflow, rd_mask;
    (* ram_style = "distributed" *) logic [255:0] skip_mem [0:15];

    assign reuse4 = (mode_q == WINDOW_REUSE_MODE);
    assign use_window = reuse4 && ACT_REUSE;
    assign k_len = (mode_q == PROJECTION) ? 16'd64 : 16'd576;
    assign slot_idx = m_idx[1:0];
    assign load_m_addr = m_idx;
    assign load_c_tile = chunk_idx;
    assign load_req = (state == LOAD);
    assign load_act_req = load_req && (!use_window || slot_idx == 2'd0);
    assign load_weight_req = load_req && (!reuse4 || slot_idx == 2'd0);
    assign busy = (state != IDLE && state != FINISH);
    assign done = (state == FINISH);
    assign sum_wr_en = reuse4 && (state == WAIT_K) && k_done;
    assign selected_sum = partial_sum[slot_idx];
    assign post_input = reuse4 ? selected_sum : chunk_result;
    assign raw_valid = (state == SEND_POST);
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
            mode_q <= PROJECTION;
            m_idx <= '0;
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
                    m_idx <= '0;
                    chunk_idx <= '0;
                    state <= LOAD;
                end
                LOAD: if (load_done && !fmap_wr_en && !weight_wr_en)
                    state <= START_K;
                START_K: state <= WAIT_K;
                WAIT_K: if (k_done) begin
                    if (reuse4) begin
                        // Finish all four slots of each chunk before advancing to the next chunk.
                        m_idx[1:0] <= slot_idx + 2'd1;
                        if (slot_idx == 2'd3 && chunk_idx == LAST_CT) state <= SEND_POST;
                        else begin
                            if (slot_idx == 2'd3) chunk_idx <= chunk_idx + 2'd1;
                            state <= LOAD;
                        end
                    end else if (chunk_idx == LAST_CT) state <= SEND_POST;
                    else begin
                        chunk_idx <= chunk_idx + 2'd1;
                        state <= LOAD;
                    end
                end
                SEND_POST: state <= WAIT_POST;
                WAIT_POST: if (post_valid[0]) begin
                    if (m_idx == 15) state <= FINISH;
                    else begin
                        m_idx <= m_idx + 4'd1;
                        if (reuse4 && slot_idx != 2'd3) state <= SEND_POST;
                        else begin
                            chunk_idx <= '0;
                            state <= LOAD;
                        end
                    end
                end
                FINISH: state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end

    // In mode 2, clear the PE each chunk and accumulate by position in partial_sum.
    k_tile_controller_p2 #(.K_ADDR_WIDTH(16), .USE_K_TILE_BASE(1'b0)) u_kctrl (
        .clk(clk), .rst_n(rst_n), .start(state == START_K),
        .clear_acc_on_start(reuse4 || chunk_idx == 0), .k_len(k_len), .k_tile_base(16'd0),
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
    // K has three pixels per kernel row. The shared window has six per row.
    // Every window pixel contributes 32 pairs of even and odd channels.
    assign kernel_pixel = {1'b0, fetch_k_base[9:6]};
    assign row_gap = (kernel_pixel < 5'd3) ? 5'd0 : (kernel_pixel < 5'd6) ? 5'd3 : 5'd6;
    assign window_pixel = kernel_pixel + row_gap + {3'b000, slot_idx};
    assign act_rd_pair = use_window ? {6'b0, window_pixel, fetch_k_base[5:1]} : (fetch_k_base >> 1);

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
        .clk(clk), .rst_n(rst_n), .n_base(16'd0), .k_len(k_len),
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
            .in_skip($signed(skip_mem[m_idx][lane*32 +: 32])), .in_residual_en(reuse4),
            .in_relu_en(mode_q != PROJECTION),
            .out_valid(post_valid[lane]), .out_overflow(post_overflow[lane]), .out_data(post_data[lane*32 +: 32])
        );
    end

    output_bram #(.ADDR_WIDTH(16), .DATA_WIDTH(32), .LANES(8), .DEPTH(16)) u_output (
        .clk(clk), .rst_n(rst_n), .wr_en(post_valid[0]), .wr_addr({12'd0, m_idx}),
        .wr_data(post_data), .wr_mask(8'hff), .rd_en(out_rd_en), .rd_addr(out_rd_addr),
        .rd_data(rd_data), .rd_mask(rd_mask), .rd_valid(out_rd_valid)
    );
    assign out_rd_data = $signed(rd_data[rd_lane_q*32 +: 32]);
    assign out_rd_lane_valid = out_rd_valid && rd_mask[rd_lane_q];

    // synthesis translate_off
    always @(posedge clk) if (rst_n) begin
        if (start && (state != IDLE || skip_wr_en || $isunknown(cfg_mode) || cfg_mode == 3))
            $fatal(1, "P8-F Tile: illegal Tile start or mode");
        if (start && MASK_TAIL_CENTERS && $isunknown(cfg_valid_positions))
            $fatal(1, "P8-F Tile: unknown valid-position mask");
        if ((fmap_wr_en || weight_wr_en || load_done) && !load_req)
            $fatal(1, "P8-F Tile: host write or ack outside load request");
        if ((fmap_wr_en && weight_wr_en) || (load_done && (fmap_wr_en || weight_wr_en)))
            $fatal(1, "P8-F Tile: overlapping host transfers");
        if (fmap_wr_en && (!load_act_req || $isunknown(fmap_wr_addr) ||
                           fmap_wr_addr >= (use_window ? 16'(ACT_BYTES) : k_len)))
            $fatal(1, "P8-F Tile: invalid activation write at M=%0d C=%0d addr=%0d",
                   m_idx, chunk_idx, fmap_wr_addr);
        if (weight_wr_en && (!load_weight_req || $isunknown(weight_wr_addr) || weight_wr_addr >= k_len))
            $fatal(1, "P8-F Tile: invalid weight write at M=%0d C=%0d", m_idx, chunk_idx);
        if (skip_wr_en && (state != IDLE || $isunknown(skip_wr_addr)))
            $fatal(1, "P8-F Tile: invalid skip preload");
        if (out_rd_en && (busy || $isunknown({out_rd_addr, out_rd_lane_sel}) || out_rd_addr >= 16))
            $fatal(1, "P8-F Tile: invalid output read");
        if (post_valid !== 8'h00 && (post_valid !== 8'hff || state != WAIT_POST))
            $fatal(1, "P8-F Tile: invalid postprocess write");
    end
    // synthesis translate_on
endmodule
