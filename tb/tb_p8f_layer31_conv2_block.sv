`timescale 1ns / 1ps

// Run conv1 C independently in each group, then compare the three conv2 schedules.
module tb_p8f_layer31_conv2_block;
    logic clk = 0;
    always #5 clk = ~clk;
    p8f_layer31_8tiles_test #(
        .FULL_LAYER(1), .RESIDUAL_BLOCK(1), .CONV2_BLOCK(1)
    ) test (.clk(clk));
endmodule
