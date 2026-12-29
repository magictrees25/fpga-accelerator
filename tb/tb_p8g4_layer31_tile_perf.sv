`timescale 1ns / 1ps

// Reuse the verified clocked driver for the two channel groups at (12,12).
module tb_p8g4_layer31_tile_perf;
    tb_p8g2_layer31_tile_perf #(.CORNER_ONLY(1'b1)) corner();
endmodule
