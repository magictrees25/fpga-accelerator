`timescale 1ns / 1ps

module tb_fpga_system_top_p7m_layer3_replay;
    localparam int INPUTS=28*28*128, OUTPUTS=14*14*256;
    localparam int LAYER30_TILES=3*512, LAYER31_TILES=2*512;
    tb_fpga_system_top_p7e_layer3_0_block #(.CHAIN_MODE(1)) layer30();
    tb_fpga_system_top_p7f_layer3_1_block #(.CHAIN_MODE(1)) layer31();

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
        if (!$value$plusargs("P7L_LAYER2_CAPTURE=%s",path)) path=project_capture("p7l_layer2_1_dut.txt");
        fd=$fopen(path,"r");
        if (fd==0) $fatal(1,"P7-M missing %s. Run the P7-L replay first.",path);
        rc=$fscanf(fd,"%s %d %d %d",tag,h,w,c);
        if (rc!=4 || tag!="P7L_LAYER2_1_DUT_HWC" || h!=28 || w!=28 || c!=128)
            $fatal(1,"P7-M invalid layer2.1 capture header in %s",path);
        for (int i=0; i<INPUTS; i++) begin
            rc=$fscanf(fd,"%h",word);
            if (rc!=1 || $isunknown(word) || word>127)
                $fatal(1,"P7-M invalid layer2.1 capture at HWC index %0d in %s",i,path);
            layer30.accept_chain_sample(i,$signed(word[7:0]));
        end
        rc=$fscanf(fd,"%s %d",tag,samples);
        if (rc!=2 || tag!="END_P7L_DUT" || samples!=INPUTS)
            $fatal(1,"P7-M incomplete capture footer in %s",path);
        if ($fscanf(fd,"%s",tag)==1) $fatal(1,"P7-M extra capture data in %s",path);
        $fclose(fd);
        $display("INFO: P7-M replayed %0d captured layer2.1 DUT samples from %s",layer30.chain_samples,path);
    endtask

    task automatic save_layer31;
        string path;
        int fd;
        logic signed [7:0] sample;
        if (!$value$plusargs("P7M_LAYER3_CAPTURE=%s",path)) path=project_capture("p7m_layer3_1_dut.txt");
        fd=$fopen(path,"w");
        if (fd==0) $fatal(1,"P7-M could not create %s",path);
        $fdisplay(fd,"P7M_LAYER3_1_DUT_HWC 14 14 256");
        for (int i=0; i<OUTPUTS; i++) begin
            sample=layer31.get_chain_sample(i);
            $fdisplay(fd,"%02h",sample);
        end
        $fdisplay(fd,"END_P7M_DUT %0d",OUTPUTS);
        $fclose(fd);
        $display("CAPTURE READY: P7-M %s, %0d layer3.1 DUT INT8 samples",path,OUTPUTS);
    endtask

    initial begin
        wait (layer30.vectors_ready && layer31.vectors_ready);
        load_capture();

        wait (layer30.chain_done);
        if (layer30.job!=LAYER30_TILES || layer30.phase_valid[2]!=OUTPUTS ||
            layer30.chain_samples!=INPUTS)
            $fatal(1,"P7-M incomplete layer3.0 coverage");
        for (int i=0; i<OUTPUTS; i++)
            layer31.accept_chain_sample(i,layer30.get_chain_sample(i));
        $display("INFO: P7-M transferred %0d actual layer3.0 DUT samples to layer3.1",layer31.chain_samples);

        wait (layer31.chain_done);
        if (layer31.job!=LAYER31_TILES || layer31.chain_samples!=OUTPUTS ||
            layer31.phase_valid[0]!=OUTPUTS || layer31.phase_valid[1]!=OUTPUTS)
            $fatal(1,"P7-M incomplete layer3.1 coverage");
        save_layer31();
        $display("PASS: P7-M layer3.0 -> layer3.1 replay, %0d tiles, %0d/%0d final INT8 outputs correct",
                 layer30.job+layer31.job,layer31.phase_valid[1],OUTPUTS);
        $finish;
    end

    initial begin
        #2_000_000_000;
        $fatal(1,"P7-M timeout: layer3.0 tiles=%0d layer3.1 tiles=%0d",layer30.job,layer31.job);
    end
endmodule
