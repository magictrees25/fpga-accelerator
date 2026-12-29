`timescale 1ns / 1ps

// F1 runs exactly one block. Both layers select reuse4 with per-position activations.
module tb_p8f_layer31_bb;
    logic clk = 0;
    always #5 clk = ~clk;
    p8f_layer31_8tiles_test #(
        .FULL_LAYER(1), .RESIDUAL_BLOCK(1), .SCHED1(1), .SCHED2(1), .CHAIN_MODE(0)
    ) test (.clk(clk));

    initial begin
        #(64'd3000000000);
        $fatal(1,"P8-F F1 global timeout");
    end
endmodule
