`timescale 1ns / 1ps

// Rerun P7-K once to record its verified layer1.1 DUT output.
module tb_fpga_system_top_p7l_capture_layer1;
    tb_fpga_system_top_p7k_stem_layer1 #(.CAPTURE_LAYER1(1)) capture();
endmodule

module tb_fpga_system_top_p7l_layer2_replay;
    localparam int INPUTS=56*56*64, OUTPUTS=28*28*128;
    localparam int LAYER20_TILES=3*784, LAYER21_TILES=2*784;
    tb_fpga_system_top_p7b_layer2_block #(.CHAIN_MODE(1),.NETWORK_CHAIN(1)) layer20();
    tb_fpga_system_top_p7d_layer2_1_block #(.CHAIN_MODE(1)) layer21();

    logic signed [7:0] expected_input[0:INPUTS-1];

    // Keep captures beside the project when running from its XSim directory.
    function automatic string project_capture(input string name);
        int fd;
        fd=$fopen("../../../../fpga_ai_accelerator.xpr","r");
        if (fd==0) return name;
        $fclose(fd);
        return {"../../../../",name};
    endfunction

    task automatic load_capture;
        string path,tag;
        int fd,rc,h,w,c,samples;
        logic [31:0] word;
        if (!$value$plusargs("P7L_LAYER1_CAPTURE=%s",path)) path=project_capture("p7l_layer1_1_dut.txt");
        fd=$fopen(path,"r");
        if (fd==0) $fatal(1,"P7-L missing %s. Run tb_fpga_system_top_p7l_capture_layer1 first.",path);
        $readmemh({layer20.data_dir,"/input.mem"},expected_input);
        rc=$fscanf(fd,"%s %d %d %d",tag,h,w,c);
        if (rc!=4 || tag!="P7L_LAYER1_1_DUT_HWC" || h!=56 || w!=56 || c!=64)
            $fatal(1,"P7-L invalid layer1.1 capture header in %s",path);
        for (int i=0; i<INPUTS; i++) begin
            rc=$fscanf(fd,"%h",word);
            if (rc!=1 || $isunknown(word) || word>127 ||
                $isunknown(expected_input[i]) || word[7:0]!==expected_input[i])
                $fatal(1,"P7-L invalid or mismatched layer1.1 capture at HWC index %0d in %s",i,path);
            layer20.accept_chain_sample(i,$signed(word[7:0]));
        end
        rc=$fscanf(fd,"%s %d",tag,samples);
        if (rc!=2 || tag!="END_P7L_DUT" || samples!=INPUTS)
            $fatal(1,"P7-L incomplete capture footer in %s",path);
        if ($fscanf(fd,"%s",tag)==1) $fatal(1,"P7-L extra capture data in %s",path);
        $fclose(fd);
        $display("INFO: P7-L replayed %0d captured layer1.1 DUT samples from %s",layer20.chain_samples,path);
    endtask

    task automatic save_layer21;
        string path;
        int fd;
        logic signed [7:0] sample;
        if (!$value$plusargs("P7L_LAYER2_CAPTURE=%s",path)) path=project_capture("p7l_layer2_1_dut.txt");
        fd=$fopen(path,"w");
        if (fd==0) $fatal(1,"P7-L could not create %s",path);
        $fdisplay(fd,"P7L_LAYER2_1_DUT_HWC 28 28 128");
        for (int i=0; i<OUTPUTS; i++) begin
            sample=layer21.get_chain_sample(i);
            $fdisplay(fd,"%02h",sample);
        end
        $fdisplay(fd,"END_P7L_DUT %0d",OUTPUTS);
        $fclose(fd);
        $display("CAPTURE READY: P7-L %s, %0d layer2.1 DUT INT8 samples",path,OUTPUTS);
    endtask

    initial begin
        wait (layer20.vectors_ready && layer21.vectors_ready);
        load_capture();

        wait (layer20.layer2_done);
        if (layer20.job!=LAYER20_TILES || layer20.phase_reads[2]!=OUTPUTS ||
            layer20.chain_samples!=INPUTS)
            $fatal(1,"P7-L incomplete layer2.0 coverage");
        for (int i=0; i<OUTPUTS; i++)
            layer21.accept_chain_sample(i,layer20.get_chain_sample(i));
        $display("INFO: P7-L transferred %0d actual layer2.0 DUT samples to layer2.1",layer21.chain_samples);

        wait (layer21.chain_done);
        if (layer21.job!=LAYER21_TILES || layer21.chain_samples!=OUTPUTS ||
            layer21.reads_in_layer[0]!=OUTPUTS || layer21.reads_in_layer[1]!=OUTPUTS)
            $fatal(1,"P7-L incomplete layer2.1 coverage");
        save_layer21();
        $display("PASS: P7-L layer2.0 -> layer2.1 replay, %0d tiles, %0d/%0d final INT8 outputs correct",
                 layer20.job+layer21.job,layer21.reads_in_layer[1],OUTPUTS);
        $finish;
    end

    initial begin
        #2_000_000_000;
        $fatal(1,"P7-L timeout: layer2.0 tiles=%0d layer2.1 tiles=%0d",layer20.job,layer21.job);
    end
endmodule
