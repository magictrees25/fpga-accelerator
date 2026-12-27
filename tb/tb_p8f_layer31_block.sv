`timescale 1ns / 1ps

// Each group completes conv1 and hands its synchronous HWC readback to conv2.
module tb_p8f_layer31_block;
    logic clk = 0;
    always #5 clk = ~clk;
    p8f_layer31_8tiles_test #(.FULL_LAYER(1), .RESIDUAL_BLOCK(1)) test (.clk(clk));
endmodule
