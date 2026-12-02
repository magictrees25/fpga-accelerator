`timescale 1ns / 1ps

// P1 conv1 tile with the existing Q24 postprocess and an INT8 max-pool window
// port. Host supplies the convolution halo and assembles pool windows from
// quantized readbacks. Pool padding lanes use signed INT8 -128.
module fpga_system_top_p7j_stem_tile (
    input  logic clk, rst_n, start,
    input  logic [255:0] channel_bias, channel_multiplier,
    input  logic fmap_wr_en, weight_wr_en,
    input  logic [15:0] fmap_wr_addr, weight_wr_addr,
    input  logic [7:0] fmap_wr_data,
    input  logic [63:0] weight_wr_data,
    input  logic out_rd_en,
    input  logic [15:0] out_rd_addr,
    input  logic [2:0] out_rd_lane_sel,
    output logic raw_valid,
    output logic signed [31:0] raw_data,
    output logic quant_valid,
    output logic signed [7:0] quant_data,
    output logic busy, done, any_overflow,
    input  logic pool_in_valid,
    input  logic [71:0] pool_window,
    output logic pool_valid,
    output logic signed [7:0] pool_data
);
    logic accepted_start, raw_word_valid, raw_lane_valid;
    logic [255:0] bias_q, multiplier_q;
    logic [2:0] lane_q;
    logic signed [7:0] pool_max;

    assign accepted_start=start && !busy && !done;
    assign raw_valid=raw_word_valid && raw_lane_valid;
    fpga_system_top_conv1_7x7_tile_p1 u_conv (
        .clk(clk),.rst_n(rst_n),.start(accepted_start),
        .fmap_wr_en(fmap_wr_en && !busy),.fmap_wr_addr(fmap_wr_addr),.fmap_wr_data(fmap_wr_data),
        .weight_wr_en(weight_wr_en && !busy),.weight_wr_addr(weight_wr_addr),.weight_wr_data(weight_wr_data),
        .out_rd_en(out_rd_en && !busy),.out_rd_addr(out_rd_addr),.out_rd_lane_sel(out_rd_lane_sel),
        .out_rd_data(raw_data),.out_rd_valid(raw_word_valid),.out_rd_lane_valid(raw_lane_valid),
        .busy(busy),.done(done),.any_overflow(any_overflow)
    );
    requant_residual_p7 u_post (
        .clk(clk),.rst_n(rst_n),.in_valid(raw_valid),.in_acc(raw_data),
        .in_bias($signed(bias_q[lane_q*32+:32])),.in_multiplier($signed(multiplier_q[lane_q*32+:32])),
        .in_skip(8'sd0),.in_residual_en(1'b0),.out_valid(quant_valid),.out_data(quant_data)
    );

    always_comb begin
        pool_max=$signed(pool_window[7:0]);
        for (int i=1; i<9; i++)
            if ($signed(pool_window[i*8+:8])>pool_max) pool_max=$signed(pool_window[i*8+:8]);
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            bias_q <= '0;
            multiplier_q <= '0;
            lane_q <= '0;
            pool_valid <= 1'b0;
            pool_data <= '0;
        end else begin
            if (accepted_start) begin
                bias_q <= channel_bias;
                multiplier_q <= channel_multiplier;
            end
            if (out_rd_en && !busy) lane_q <= out_rd_lane_sel;
            pool_valid <= pool_in_valid;
            if (pool_in_valid) pool_data <= pool_max;
        end
    end

    // synthesis translate_off
    always @(posedge clk) if (rst_n) begin
        if (busy && (start || out_rd_en || fmap_wr_en || weight_wr_en))
            $fatal(1,"P7-J wait for the convolution tile before loading or reading");
        if (raw_word_valid && raw_lane_valid!==1'b1)
            $fatal(1,"P7-J invalid convolution lane readback");
    end
    // synthesis translate_on
endmodule
