`timescale 1ns / 1ps

// Reuse the verified eight-Tile host and scoreboards with the full HWC sweep.
module tb_p8f_layer31_conv1_full;
    logic clk = 0;
    always #5 clk = ~clk;
    p8f_layer31_8tiles_test #(.FULL_LAYER(1)) test (.clk(clk));
endmodule
