`timescale 1ns / 1ps

module tb_fpga_system_top_p7k_stem_layer1 #(parameter bit CAPTURE_LAYER1=0);
    localparam int ELEMENTS=56*56*64, STEM_TILES=1568, LAYER1_TILES=4*392;
    tb_fpga_system_top_p7j_stem #(.CHAIN_MODE(1)) stem();
    tb_fpga_system_top_p7c_layer1_chain #(.CHAIN_MODE(1),.EXTERNAL_STEM(1)) layer1();

    task automatic capture_layer1;
        string path;
        int fd;
        logic signed [7:0] value;
        if (!$value$plusargs("P7L_LAYER1_CAPTURE=%s",path)) begin
            path="p7l_layer1_1_dut.txt";
            fd=$fopen("../../../../fpga_ai_accelerator.xpr","r");
            if (fd!=0) begin
                $fclose(fd);
                path={"../../../../",path};
            end
        end
        fd=$fopen(path,"w");
        if (fd==0) $fatal(1,"P7-L could not create %s",path);
        $fdisplay(fd,"P7L_LAYER1_1_DUT_HWC 56 56 64");
        for (int i=0; i<ELEMENTS; i++) begin
            value=layer1.get_chain_sample(i);
            $fdisplay(fd,"%02h",value);
        end
        $fdisplay(fd,"END_P7L_DUT %0d",ELEMENTS);
        $fclose(fd);
        $display("CAPTURE READY: P7-L %s, %0d layer1.1 DUT INT8 samples",path,ELEMENTS);
    endtask

    initial begin
        wait (stem.chain_done && layer1.vectors_ready);
        for (int i=0; i<ELEMENTS; i++)
            layer1.accept_stem_sample(i,stem.get_pooled_sample(i));
        $display("INFO: P7-K transferred %0d live Stem INT8 samples in HWC order",layer1.stem_samples);

        wait (layer1.chain_done);
        if (stem.stem_tiles!=STEM_TILES || stem.pool_checked!=ELEMENTS ||
            layer1.stem_samples!=ELEMENTS || layer1.job!=LAYER1_TILES ||
            layer1.total_raw*8!=4*ELEMENTS || layer1.total_reads!=4*ELEMENTS)
            $fatal(1,"P7-K incomplete Stem to layer1.1 coverage");

        if (CAPTURE_LAYER1) capture_layer1();
        $display("PASS: P7-K RGB -> Stem -> layer1.1, %0d tiles, %0d/%0d final INT8 outputs correct",
                 stem.stem_tiles+layer1.job,ELEMENTS,ELEMENTS);
        $finish;
    end

    initial begin
        #1_500_000_000;
        $fatal(1,"P7-K timeout: Stem tiles=%0d, live samples=%0d, layer1 tiles=%0d",
               stem.stem_tiles,layer1.stem_samples,layer1.job);
    end
endmodule
