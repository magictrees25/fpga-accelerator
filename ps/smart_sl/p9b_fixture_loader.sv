`timescale 1ns / 1ps

// Shared P8C loading sequence. Select the PS staging buffer or the P9B ROMs.
module p9b_fixture_loader #(parameter integer DDR_INPUT = 0) (
    input logic input_wr,
    input logic [31:0] input_data,
    output logic [14:0] input_count,
    output logic input_ready,
    input logic clk, rst_n, stall, tile_start,
    input logic [2:0] tile_origin_y, tile_origin_x,
    input logic [8:0] tile_channel_base,
    input logic load_req, load_weight_req,
    input logic [3:0] load_m_addr,
    input logic [2:0] load_c_tile,
    output logic load_done,
    output logic fmap_wr_en, weight_wr_en, skip_wr_en,
    output logic [15:0] fmap_wr_addr, weight_wr_addr,
    output logic [3:0] skip_wr_addr,
    output logic [7:0] fmap_wr_data,
    output logic [63:0] weight_wr_data,
    output logic [255:0] skip_wr_data,
    output logic skip_ready
);
    localparam int K = 576;
    // P9B ROMs contain several Tiles. In DDR mode the PS has already
    // selected the origin and channels, so the buffer starts at zero.
    wire [1:0] spatial = DDR_INPUT ? 2'b00 : {tile_origin_y[2], tile_origin_x[2]};
    wire group_sel = !DDR_INPUT && tile_channel_base[8];
    // Prepare all 16 signed shortcut words for every accepted control write.
    assign skip_wr_en = !skip_ready;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            skip_wr_addr <= 0;
            skip_ready <= 1;
        end else if (tile_start) begin
            skip_wr_addr <= 0;
            skip_ready <= 0;
        end else if (!skip_ready) begin
            if (skip_wr_addr == 15) skip_ready <= 1;
            else skip_wr_addr <= skip_wr_addr + 1'b1;
        end
    end

    typedef enum logic [2:0] {IDLE, ACT, WEIGHT, DRAIN, ACK, RELEASE_REQ} state_t;
    state_t state;
    logic [9:0] k;
    logic [18:0] act_address;
    logic [13:0] weight_address;

    // Synchronous memory read. The delayed enables and address refer to the
    // same word as the data registered on this edge.
    if (DDR_INPUT) begin : ps_data
        p9c_input_buffer buffer (
            .act_address(act_address[16:0]), .weight_address(weight_address[12:0]), .*
        );
    end else begin : fixed_data
        (* rom_style = "block" *) logic [7:0] activations [0:4*16*8*K-1];
        (* rom_style = "block" *) logic [63:0] weights [0:2*8*K-1];
        logic [255:0] residuals [0:4*2*16-1];
        initial begin
            $readmemh("p9b_activation.mem", activations);
            $readmemh("p9b_weights.mem", weights);
            $readmemh("p9b_skip.mem", residuals);
        end
        assign input_count = 0;
        assign input_ready = 1;
        assign skip_wr_data = residuals[{spatial, group_sel, skip_wr_addr}];
        always_ff @(posedge clk) begin
            if (state == ACT) fmap_wr_data <= activations[act_address];
            if (state == WEIGHT) weight_wr_data <= weights[weight_address];
        end
    end
    assign load_done = (state == ACK);

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= IDLE;
            k <= 0;
            act_address <= 0;
            weight_address <= 0;
            fmap_wr_en <= 0;
            weight_wr_en <= 0;
            fmap_wr_addr <= 0;
            weight_wr_addr <= 0;
        end else begin
            fmap_wr_en <= (state == ACT);
            weight_wr_en <= (state == WEIGHT);
            fmap_wr_addr <= {6'd0, k};
            weight_wr_addr <= {6'd0, k};
            case (state)
                IDLE: if (load_req && !stall) begin
                    act_address <= {spatial, load_m_addr, load_c_tile} * K;
                    weight_address <= {group_sel, load_c_tile} * K;
                    k <= 0;
                    state <= ACT;
                end
                ACT: begin
                    act_address <= act_address + 1'b1;
                    if (k == K-1) begin
                        k <= 0;
                        state <= load_weight_req ? WEIGHT : DRAIN;
                    end else k <= k + 1'b1;
                end
                WEIGHT: begin
                    weight_address <= weight_address + 1'b1;
                    if (k == K-1) state <= DRAIN;
                    else k <= k + 1'b1;
                end
                DRAIN: state <= ACK;
                ACK: state <= RELEASE_REQ;
                RELEASE_REQ: if (!load_req) state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end
endmodule
