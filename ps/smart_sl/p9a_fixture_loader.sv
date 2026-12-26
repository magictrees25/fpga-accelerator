`timescale 1ns / 1ps

// P9A uses one fixed 4x4x8 Tile. ROM entries include the padded 3x3 windows.
module p9a_fixture_loader (
    input logic clk, rst_n, stall,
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
    (* rom_style = "block" *) logic [7:0] activations [0:16*8*K-1];
    (* rom_style = "block" *) logic [63:0] weights [0:8*K-1];
    logic [255:0] residuals [0:15];
    initial begin
        $readmemh("p9a_activation.mem", activations);
        $readmemh("p9a_weights.mem", weights);
        $readmemh("p9a_skip.mem", residuals);
    end

    // Preload the signed shortcut once while the Tile is idle.
    assign skip_wr_en = !skip_ready;
    assign skip_wr_data = residuals[skip_wr_addr];
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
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
    logic [16:0] act_address;
    logic [12:0] weight_address;

    // Synchronous ROM read. The delayed enables and address refer to the
    // same word as the data registered on this edge.
    always_ff @(posedge clk) begin
        if (state == ACT) fmap_wr_data <= activations[act_address];
        if (state == WEIGHT) weight_wr_data <= weights[weight_address];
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
                    act_address <= {load_m_addr, load_c_tile} * K;
                    weight_address <= load_c_tile * K;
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
