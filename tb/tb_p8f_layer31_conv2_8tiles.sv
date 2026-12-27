`timescale 1ns / 1ps

// One full conv1 C readback supplies the same HWC feature map to all conv2 schedules.
module tb_p8f_layer31_conv2_8tiles;
    logic clk = 0;
    always #5 clk = ~clk;
    p8f_layer31_8tiles_test #(.CONV2_8TILES(1)) test (.clk(clk));
endmodule
