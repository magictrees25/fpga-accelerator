`timescale 1ns / 1ps

module tb_fpga_system_top_p7n_layer4_head_replay;
    localparam int INPUTS=14*14*256, OUTPUTS=7*7*512, CLASSES=1000, POOLED=512;
    localparam int LAYER40_TILES=3*256, LAYER41_TILES=2*256;
    tb_fpga_system_top_p7g_layer4_0_block #(.CHAIN_MODE(1)) layer40();
    tb_fpga_system_top_p7h_layer4_1_block #(.CHAIN_MODE(1)) layer41();
    tb_fpga_system_top_p7i_classification_head #(.CHAIN_MODE(1)) head();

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
        if (!$value$plusargs("P7M_LAYER3_CAPTURE=%s",path)) path=project_capture("p7m_layer3_1_dut.txt");
        fd=$fopen(path,"r");
        if (fd==0) $fatal(1,"P7-N missing %s. Run the P7-M replay first.",path);
        rc=$fscanf(fd,"%s %d %d %d",tag,h,w,c);
        if (rc!=4 || tag!="P7M_LAYER3_1_DUT_HWC" || h!=14 || w!=14 || c!=256)
            $fatal(1,"P7-N invalid layer3.1 capture header in %s",path);
        for (int i=0; i<INPUTS; i++) begin
            rc=$fscanf(fd,"%h",word);
            if (rc!=1 || $isunknown(word) || word>127)
                $fatal(1,"P7-N invalid layer3.1 capture at HWC index %0d in %s",i,path);
            layer40.accept_chain_sample(i,$signed(word[7:0]));
        end
        rc=$fscanf(fd,"%s %d",tag,samples);
        if (rc!=2 || tag!="END_P7M_DUT" || samples!=INPUTS)
            $fatal(1,"P7-N incomplete capture footer in %s",path);
        if ($fscanf(fd,"%s",tag)==1) $fatal(1,"P7-N extra capture data in %s",path);
        $fclose(fd);
        $display("INFO: P7-N replayed %0d captured layer3.1 DUT samples from %s",layer40.chain_samples,path);
    endtask

    task automatic save_outputs;
        string path;
        int fd;
        logic signed [7:0] value;
        logic signed [31:0] logit;
        path=project_capture("p7n_layer4_1_dut.txt");
        fd=$fopen(path,"w");
        if (fd==0) $fatal(1,"P7-N could not create %s",path);
        $fdisplay(fd,"P7N_LAYER4_1_DUT_HWC 7 7 512");
        for (int i=0; i<OUTPUTS; i++) begin
            value=layer41.get_chain_sample(i);
            $fdisplay(fd,"%02h",value);
        end
        $fdisplay(fd,"END_P7N_DUT %0d",OUTPUTS);
        $fclose(fd);
        $display("CAPTURE READY: P7-N %s, %0d layer4.1 DUT INT8 samples",path,OUTPUTS);

        path=project_capture("p7n_logits_dut.txt");
        fd=$fopen(path,"w");
        if (fd==0) $fatal(1,"P7-N could not create %s",path);
        $fdisplay(fd,"P7N_RESNET18_LOGITS_INT32 %0d",CLASSES);
        for (int i=0; i<CLASSES; i++) begin
            logit=head.get_chain_logit(i);
            $fdisplay(fd,"%08h",logit);
        end
        $fdisplay(fd,"END_P7N_DUT %0d",CLASSES);
        $fclose(fd);
        $display("CAPTURE READY: P7-N %s, %0d signed INT32 logits in class order",path,CLASSES);
    endtask

    initial begin
        wait (layer40.vectors_ready && layer41.vectors_ready && head.vectors_ready);
        load_capture();

        wait (layer40.chain_done);
        if (layer40.job!=LAYER40_TILES || layer40.phase_valid[2]!=OUTPUTS || layer40.chain_samples!=INPUTS)
            $fatal(1,"P7-N incomplete layer4.0 coverage");
        for (int i=0; i<OUTPUTS; i++)
            layer41.accept_chain_sample(i,layer40.get_chain_sample(i));
        $display("INFO: P7-N transferred %0d actual layer4.0 DUT samples to layer4.1",layer41.chain_samples);

        wait (layer41.chain_done);
        if (layer41.job!=LAYER41_TILES || layer41.chain_samples!=OUTPUTS ||
            layer41.phase_valid[0]!=OUTPUTS || layer41.phase_valid[1]!=OUTPUTS)
            $fatal(1,"P7-N incomplete layer4.1 coverage");
        for (int i=0; i<OUTPUTS; i++)
            head.accept_chain_sample(i,layer41.get_chain_sample(i));
        $display("INFO: P7-N transferred %0d actual layer4.1 DUT samples to GAP + FC",head.chain_samples);

        wait (head.chain_done);
        if (head.chain_samples!=OUTPUTS || head.done_count!=1 || head.pool_count!=POOLED || head.logits_checked!=CLASSES)
            $fatal(1,"P7-N incomplete classification head coverage");
        save_outputs();
        $display("PASS: P7-N layer4.0 -> layer4.1 -> GAP + FC, %0d tiles, %0d/%0d logits, Top-1/Top-5 correct",
                 layer40.job+layer41.job,head.logits_checked,CLASSES);
        $finish;
    end

    initial begin
        #(64'd2500000000);
        $fatal(1,"P7-N timeout: layer4.0 tiles=%0d layer4.1 tiles=%0d head int8 samples=%0d",
               layer40.job,layer41.job,head.chain_samples);
    end
endmodule
