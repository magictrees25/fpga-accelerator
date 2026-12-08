`timescale 1ns / 1ps

// P8-B conv2-only OOC comparison. Keep the same host/data ports as reuse4.
// The P8-B host reloads weights on every activation-window request.
module p8b_layer4_0_conv2_ooc_top (
    input  logic clk, rst_n, start,
    input  logic [255:0] channel_bias, channel_multiplier,
    output logic load_req, load_weight_req,
    output logic [3:0] load_m_addr,
    output logic [2:0] load_c_tile,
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
    assign load_weight_req = load_req;

    fpga_system_top_p7g_layer4_0_tile #(.PIPELINED_POST(1'b1)) u_tile (
        .cfg_mode(2'd2), .*
    );
endmodule
