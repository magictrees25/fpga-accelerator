`timescale 1ns / 1ps

// Single outstanding 32-bit access; keep request and payload stable through
// ready. A board bus adapter can translate one AXI4-Lite access at a time.
module p9a_tile_regs (
    input  logic clk, rst_n,
    input  logic reg_req, reg_write,
    input  logic [9:0] reg_addr,
    input  logic [31:0] reg_wdata,
    output logic reg_ready, reg_error,
    output logic [31:0] reg_rdata,

    output logic tile_start,
    output logic [1:0] tile_mode,
    output logic [2:0] tile_origin_y, tile_origin_x,
    output logic [8:0] tile_channel_base,
    output logic [255:0] tile_bias, tile_multiplier,
    input  logic tile_done, tile_overflow,
    output logic tile_rd_en,
    output logic [15:0] tile_rd_addr,
    output logic [2:0] tile_rd_lane,
    input  logic tile_rd_valid, tile_rd_lane_valid,
    input  logic [31:0] tile_rd_data
);
    localparam logic [9:0] CONTROL = 10'h000, STATUS = 10'h004, MODE = 10'h008;
    localparam logic [9:0] ORIGIN_Y = 10'h00c, ORIGIN_X = 10'h010, CHANNEL_BASE = 10'h014;
    localparam logic [9:0] BIAS = 10'h020, MULTIPLIER = 10'h040, PARAM_END = 10'h060;
    localparam logic [9:0] RESULT_BASE = 10'h100, RESULT_END = 10'h300;
    localparam logic [31:0] START = 32'd1, CONV2 = 32'd2;

    logic running, done_sticky, overflow_sticky, result_pending;
    logic [6:0] result_index;
    assign result_index = 7'((reg_addr - RESULT_BASE) >> 2);

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            running <= 1'b0;
            done_sticky <= 1'b0;
            overflow_sticky <= 1'b0;
            result_pending <= 1'b0;
            reg_ready <= 1'b0;
            reg_error <= 1'b0;
            reg_rdata <= '0;
            tile_start <= 1'b0;
            tile_mode <= '0;
            tile_origin_y <= '0;
            tile_origin_x <= '0;
            tile_channel_base <= '0;
            tile_bias <= '0;
            tile_multiplier <= '0;
            tile_rd_en <= 1'b0;
            tile_rd_addr <= '0;
            tile_rd_lane <= '0;
        end else begin
            reg_ready <= 1'b0;
            tile_start <= 1'b0;
            tile_rd_en <= 1'b0;
            if (running && tile_overflow)
                overflow_sticky <= 1'b1;
            if (tile_done) begin
                done_sticky <= 1'b1;
                running <= 1'b0;
            end

            if (result_pending) begin
                if (tile_rd_valid) begin
                    reg_rdata <= tile_rd_data;
                    reg_error <= !tile_rd_lane_valid;
                    reg_ready <= 1'b1;
                    result_pending <= 1'b0;
                end
            end else if (reg_req && !reg_ready) begin
                reg_rdata <= '0;
                reg_ready <= 1'b1;
                reg_error <= 1'b0;
                if (reg_addr[1:0] != 0) begin
                    reg_error <= 1'b1;
                end else if (reg_write) begin
                    if (running) begin
                        reg_error <= 1'b1;
                    end else if (reg_addr == CONTROL && reg_wdata == START && tile_mode == 2'd2) begin
                        tile_start <= 1'b1;
                        running <= 1'b1;
                        done_sticky <= 1'b0;
                        overflow_sticky <= 1'b0;
                    end else if (reg_addr == MODE && reg_wdata == CONV2) begin
                        tile_mode <= reg_wdata[1:0];
                    end else if (reg_addr == ORIGIN_Y && reg_wdata < 7) begin
                        tile_origin_y <= reg_wdata[2:0];
                    end else if (reg_addr == ORIGIN_X && reg_wdata < 7) begin
                        tile_origin_x <= reg_wdata[2:0];
                    end else if (reg_addr == CHANNEL_BASE && reg_wdata <= 504 && reg_wdata[2:0] == 0) begin
                        tile_channel_base <= reg_wdata[8:0];
                    end else if (reg_addr >= BIAS && reg_addr < MULTIPLIER) begin
                        tile_bias[reg_addr[4:2]*32 +: 32] <= reg_wdata;
                    end else if (reg_addr >= MULTIPLIER && reg_addr < PARAM_END) begin
                        tile_multiplier[reg_addr[4:2]*32 +: 32] <= reg_wdata;
                    end else begin
                        reg_error <= 1'b1;
                    end
                end else if (reg_addr == STATUS) begin
                    reg_rdata <= {29'd0, overflow_sticky, done_sticky, running};
                end else if (reg_addr >= RESULT_BASE && reg_addr < RESULT_END && done_sticky) begin
                    tile_rd_addr <= {12'd0, result_index[6:3]};
                    tile_rd_lane <= result_index[2:0];
                    tile_rd_en <= 1'b1;
                    result_pending <= 1'b1;
                    reg_ready <= 1'b0;
                end else begin
                    reg_error <= 1'b1;
                end
            end
        end
    end
endmodule
