`timescale 1ns / 1ps

module tb_fpga_system_top_p8b_layer4_0_smoke;
    tb_fpga_system_top_p7g_layer4_0_block #(.SMOKE_ONLY(1),.PIPELINED_POST(1)) verify_layer40();

    initial $display("INFO: P8-B layer4.0 smoke uses the 5-stage requant pipeline");
endmodule
