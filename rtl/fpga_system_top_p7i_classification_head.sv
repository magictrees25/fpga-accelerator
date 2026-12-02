`timescale 1ns / 1ps

module fpga_system_top_p7i_classification_head (
    input  logic clk, rst_n, start,
    output logic busy, done, error,

    // Feed 49 sets of 512 channels in HWC order. Values are post-ReLU INT8.
    input  logic fmap_valid,
    output logic fmap_ready,
    input  logic [7:0] fmap_data,

    // For each group, send one parameter vector and then 512 weight words.
    output logic [6:0] group_index,
    input  logic params_valid,
    output logic params_ready,
    input  logic [255:0] group_bias, group_multiplier,
    input  logic weight_valid,
    output logic weight_ready,
    input  logic [63:0] weight_data,

    // Scores retain their sign and share the model's logits scale.
    output logic logits_valid,
    input  logic logits_ready,
    output logic [9:0] logits_class_base,
    output logic [255:0] logits_data
);
    localparam int CHANNELS = 512, AREA = 49, GROUPS = 125;
    localparam logic [8:0] LAST_CHANNEL = 9'(CHANNELS-1);
    localparam logic [5:0] LAST_PIXEL = 6'(AREA-1);
    localparam logic [6:0] LAST_GROUP = 7'(GROUPS-1);

    typedef enum logic [3:0] {
        IDLE, GAP_READ, GAP_FLUSH, PARAMETERS, WEIGHTS,
        FC_START, FC_WAIT, REQUANT_START, REQUANT_WAIT, SCORES, FINISHED
    } state_t;
    state_t state;

    logic [5:0] pixel;
    logic [8:0] fmap_channel, gap_channel_q, weight_channel;
    logic gap_valid_q, gap_first_q, gap_last_q, fmap_fire, weight_fire;
    logic [6:0] gap_value_q, gap_average;
    logic [12:0] gap_prior_q, gap_sum;
    (* ram_style = "block" *) logic [12:0] gap_sums[0:CHANNELS-1];
    logic gap_write;
    logic [255:0] bias_q, multiplier_q;

    logic [15:0] k_base, fetch_k_base;
    logic k_start, k_done, pair_req_en, feed_valid;
    logic [15:0] act_pair;
    logic [127:0] weight_pair, weight_array;
    logic act_rsp_valid, weight_pair_read;
    logic [1:0] weight_rsp_valid;
    logic array_enable, clear_acc, clear_pipe, valid_reset, data_valid_in, array_overflow;
    logic [63:0] act_array;
    logic [255:0] array_sum, fc_result, post_data;
    logic post_start;
    logic [7:0] post_valid, post_overflow;

    assign busy = state != IDLE && state != FINISHED;
    assign done = state == FINISHED;
    assign fmap_ready = state == GAP_READ;
    assign params_ready = state == PARAMETERS;
    assign weight_ready = state == WEIGHTS;
    assign logits_valid = state == SCORES;
    assign logits_class_base = {group_index,3'b000};
    assign fmap_fire = fmap_valid && fmap_ready;
    assign weight_fire = weight_valid && weight_ready;
    assign k_start = state == FC_START;
    assign post_start = state == REQUANT_START;

    // The next accepted HWC byte has a different channel address from the
    // pending write, including at row/pixel boundaries. Pixel 0 starts a new sum.
    always_ff @(posedge clk) begin
        if (fmap_fire) gap_prior_q <= gap_sums[fmap_channel];
        if (gap_valid_q) gap_sums[gap_channel_q] <= gap_sum;
    end
    assign gap_sum = (gap_first_q ? 13'd0 : gap_prior_q) + {6'd0,gap_value_q};
    // All activations are nonnegative. 49*127 fits in 13 bits.
    assign gap_average = 7'(({1'b0,gap_sum}+14'd24)/14'd49);
    assign gap_write = gap_valid_q && gap_last_q;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= IDLE;
            error <= 1'b0;
            pixel <= '0;
            fmap_channel <= '0;
            gap_channel_q <= '0;
            gap_valid_q <= 1'b0;
            gap_first_q <= 1'b0;
            gap_last_q <= 1'b0;
            gap_value_q <= '0;
            weight_channel <= '0;
            group_index <= '0;
            bias_q <= '0;
            multiplier_q <= '0;
            logits_data <= '0;
        end else begin
            gap_valid_q <= fmap_fire;
            if (fmap_fire) begin
                gap_channel_q <= fmap_channel;
                gap_first_q <= pixel == 0;
                gap_last_q <= pixel == LAST_PIXEL;
                gap_value_q <= fmap_data[6:0];
                if (fmap_data[7]) error <= 1'b1;
                if (fmap_channel == LAST_CHANNEL) begin
                    fmap_channel <= '0;
                    if (pixel != LAST_PIXEL) pixel <= pixel + 1'b1;
                end else fmap_channel <= fmap_channel + 1'b1;
            end
            if ((k_done && array_overflow) || |(post_valid & post_overflow)) error <= 1'b1;

            case (state)
                IDLE: if (start) begin
                    error <= 1'b0;
                    pixel <= '0;
                    fmap_channel <= '0;
                    group_index <= '0;
                    state <= GAP_READ;
                end
                GAP_READ: if (fmap_fire && pixel == LAST_PIXEL && fmap_channel == LAST_CHANNEL)
                    state <= GAP_FLUSH;
                GAP_FLUSH: state <= PARAMETERS;
                PARAMETERS: if (params_valid) begin
                    bias_q <= group_bias;
                    multiplier_q <= group_multiplier;
                    weight_channel <= '0;
                    state <= WEIGHTS;
                end
                WEIGHTS: if (weight_fire) begin
                    if (weight_channel == LAST_CHANNEL) state <= FC_START;
                    else weight_channel <= weight_channel + 1'b1;
                end
                FC_START: state <= FC_WAIT;
                FC_WAIT: if (k_done) state <= REQUANT_START;
                REQUANT_START: state <= REQUANT_WAIT;
                REQUANT_WAIT: if (&post_valid) begin
                    logits_data <= post_data;
                    state <= SCORES;
                end
                SCORES: if (logits_ready) begin
                    if (group_index == LAST_GROUP) state <= FINISHED;
                    else begin
                        group_index <= group_index + 1'b1;
                        state <= PARAMETERS;
                    end
                end
                FINISHED: state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end

    conv_activation_bram_shared_p5 #(.ADDR_WIDTH(16),.MAX_BYTES(CHANNELS)) u_pooled (
        .clk(clk),.rst_n(rst_n),.wr_en(gap_write),.wr_addr(16'(gap_channel_q)),
        .wr_data({1'b0,gap_average}),.rd_en(pair_req_en),.rd_addr(fetch_k_base >> 1),
        .rd_data(act_pair),.rd_valid(act_rsp_valid)
    );
    // The convolution reader has a fixed K=64/576 contract. FC needs all
    // 512 input channels, using the same even/odd layout and read latency.
    assign weight_pair_read = pair_req_en && !weight_fire &&
                              !fetch_k_base[0] && fetch_k_base < 16'(CHANNELS);
    for (genvar bank=0; bank<2; bank++) begin : gen_fc_weight
        sync_weight_bram #(.DEPTH(CHANNELS/2),.WORD_WIDTH(64),.ADDR_WIDTH(8)) u_weight (
            .clk(clk),.wr_en(weight_fire && weight_channel[0]==1'(bank)),
            .wr_addr(weight_channel[8:1]),.wr_data(weight_data),
            .rd_en(weight_pair_read),.rd_addr(fetch_k_base[8:1]),
            .rd_data(weight_pair[bank*64+:64])
        );
    end
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) weight_rsp_valid <= '0;
        else weight_rsp_valid <= {2{weight_pair_read}};
    end
    // synthesis translate_off
    always @(posedge clk) begin
        if (rst_n && pair_req_en && weight_pair_read!==1'b1)
            $fatal(1,"P7-I invalid FC weight pair request K=%0d",fetch_k_base);
    end
    // synthesis translate_on
    k_tile_controller_p2 #(.K_ADDR_WIDTH(16)) u_kctrl (
        .clk(clk),.rst_n(rst_n),.start(k_start),.clear_acc_on_start(1'b1),
        .k_len(16'(CHANNELS)),.k_tile_base(16'd0),
        .act_pair_packed(act_pair),.act_rsp_valid({2{act_rsp_valid}}),
        .wgt_pair_packed(weight_pair),.wgt_rsp_valid(weight_rsp_valid),
        .pair_req_en(pair_req_en),.fetch_k_base(fetch_k_base),.k_base(k_base),
        .array_enable(array_enable),.feed_valid(feed_valid),.clear_acc(clear_acc),
        .clear_pipe(clear_pipe),.valid_reset(valid_reset),.data_valid_in(data_valid_in),
        .act_in_packed(act_array),.wgt_pair_in_packed(weight_array),.acc_out_packed(array_sum),
        .busy(),.done(k_done),.result_packed(fc_result)
    );
    systolic_array_p2 u_array (
        .clk(clk),.rst_n(rst_n),.enable(array_enable),.clear_acc(clear_acc),
        .clear_pipe(clear_pipe),.valid_reset(valid_reset),.act_in_packed(act_array),
        .wgt_pair_in_packed(weight_array),.data_valid_in(data_valid_in),
        .data_valid_out(),.acc_out_packed(array_sum),.any_overflow(array_overflow)
    );
    for (genvar lane=0; lane<8; lane++) begin : gen_requant
        requant_branch_p7b u_post (
            .clk(clk),.rst_n(rst_n),.in_valid(post_start),
            .in_acc($signed(fc_result[lane*32+:32])),.in_bias($signed(bias_q[lane*32+:32])),
            .in_multiplier($signed(multiplier_q[lane*32+:32])),.in_skip(32'sd0),
            .in_residual_en(1'b0),.in_relu_en(1'b0),.out_valid(post_valid[lane]),
            .out_overflow(post_overflow[lane]),.out_data(post_data[lane*32+:32])
        );
    end
endmodule
