`timescale 1ns / 1ps

// GP0 writes one complete Tile before START. Lane 0 is in the low bits.
// Activation order: position, input chunk, tap, channel.
// Weight order: input chunk, tap, channel, output lane.
module p9c_input_buffer (
    input logic clk, rst_n, tile_start, input_wr,
    input logic [31:0] input_data,
    output logic [14:0] input_count,
    output logic input_ready,
    input logic [16:0] act_address,
    input logic [12:0] weight_address,
    input logic [3:0] skip_wr_addr,
    output logic [7:0] fmap_wr_data,
    output logic [63:0] weight_wr_data,
    output logic [255:0] skip_wr_data
);
    localparam int ACT_WORDS = 16*8*576/4;
    localparam int WEIGHT_WORDS = 8*576*2;
    localparam int SKIP_WORDS = 16*8;
    localparam int TOTAL_WORDS = ACT_WORDS + WEIGHT_WORDS + SKIP_WORDS;
    (* ram_style = "block" *) logic [31:0] acts [0:ACT_WORDS-1];
    (* ram_style = "block" *) logic [31:0] weight_low [0:WEIGHT_WORDS/2-1];
    (* ram_style = "block" *) logic [31:0] weight_high [0:WEIGHT_WORDS/2-1];
    logic [255:0] residuals [0:15];
    logic [31:0] act_word;
    logic [1:0] byte_index;

    assign input_ready = input_count == TOTAL_WORDS;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) input_count <= 0;
        else if (tile_start) input_count <= 0;
        else if (input_wr && !input_ready) input_count <= input_count + 1'b1;
    end

    // All three regions are aligned to 128 words. Local addresses reset at
    // each boundary. Low and high halves are written on successive transfers.
    wire [14:0] weight_offset = input_count - ACT_WORDS;
    always_ff @(posedge clk) begin
        if (input_wr && !input_ready) begin
            if (input_count < ACT_WORDS)
                acts[input_count] <= input_data;
            else if (input_count < ACT_WORDS + WEIGHT_WORDS) begin
                if (weight_offset[0])
                    weight_high[weight_offset[13:1]] <= input_data;
                else
                    weight_low[weight_offset[13:1]] <= input_data;
            end else
                residuals[input_count[6:3]][input_count[2:0]*32 +: 32] <= input_data;
        end
        act_word <= acts[act_address[16:2]];
        byte_index <= act_address[1:0];
        weight_wr_data <= {weight_high[weight_address], weight_low[weight_address]};
    end
    assign fmap_wr_data = act_word[byte_index*8 +: 8];
    assign skip_wr_data = residuals[skip_wr_addr];
endmodule
