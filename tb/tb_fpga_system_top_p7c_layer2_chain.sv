`timescale 1ns / 1ps

// Downstream-only check with the layer1.1 integer reference as input.
module tb_fpga_system_top_p7c_layer2_smoke;
    tb_fpga_system_top_p7b_layer2_block #(.CHAIN_MODE(1), .SMOKE_ONLY(1)) layer2();

    initial begin
        $display("INFO: P7-C smoke uses the software layer1.1 reference as input");
        wait (layer2.layer2_done);
        if (layer2.job!=148 || layer2.phase_reads[2]!=256)
            $fatal(1,"P7-C incomplete smoke coverage");
        $display("PASS: P7-C layer2.0 smoke, 2 final tiles, 256/256 INT8 outputs correct");
        $finish;
    end
endmodule

// The two existing DUTs run in sequence. The bridge passes HWC samples from
// the identity-block DUT's output RAM to both branches of the downsample DUT.
module tb_fpga_system_top_p7c_layer2_chain;
    localparam int CHAIN_INPUTS=56*56*64, FINAL_OUTPUTS=28*28*128;
    tb_fpga_system_top_p7c_layer1_chain #(.CHAIN_MODE(1)) layer1();
    tb_fpga_system_top_p7b_layer2_block #(.CHAIN_MODE(1)) layer2();

    initial begin
        wait (layer1.chain_done);
        for (int i=0; i<CHAIN_INPUTS; i++)
            layer2.accept_chain_sample(i,layer1.get_chain_sample(i));
        wait (layer2.layer2_done);

        if (layer2.chain_samples!=CHAIN_INPUTS || layer1.job+layer2.job!=3920 ||
            layer2.phase_reads[2]!=FINAL_OUTPUTS)
            $fatal(1,"P7-C incomplete three-block chain");
        $display("PASS: P7-C layer1.0 -> layer1.1 -> layer2.0, %0d Tiles, %0d/%0d final INT8 outputs correct",
                 layer1.job+layer2.job,layer2.phase_reads[2],FINAL_OUTPUTS);
        $finish;
    end
endmodule
