`timescale 1ns / 1ps

module tb_fpga_system_top_p7o_full_network;
    localparam int FEATURES1=56*56*64, FEATURES2=28*28*128;
    localparam int FEATURES3=14*14*256, FEATURES4=7*7*512;
    localparam int STEM_TILES=1568, LAYER1_TILES=4*392;
    localparam int LAYER20_TILES=3*784, LAYER21_TILES=2*784;
    localparam int LAYER30_TILES=3*512, LAYER31_TILES=2*512;
    localparam int LAYER40_TILES=3*256, LAYER41_TILES=2*256;
    localparam int CLASSES=1000, POOLED=512;

    tb_fpga_system_top_p7j_stem #(.CHAIN_MODE(1)) stem();
    tb_fpga_system_top_p7c_layer1_chain #(.CHAIN_MODE(1),.EXTERNAL_STEM(1)) layer1();
    tb_fpga_system_top_p7b_layer2_block #(.CHAIN_MODE(1),.NETWORK_CHAIN(1)) layer20();
    tb_fpga_system_top_p7d_layer2_1_block #(.CHAIN_MODE(1)) layer21();
    tb_fpga_system_top_p7e_layer3_0_block #(.CHAIN_MODE(1)) layer30();
    tb_fpga_system_top_p7f_layer3_1_block #(.CHAIN_MODE(1)) layer31();
    tb_fpga_system_top_p7g_layer4_0_block #(.CHAIN_MODE(1)) layer40();
    tb_fpga_system_top_p7h_layer4_1_block #(.CHAIN_MODE(1)) layer41();
    tb_fpga_system_top_p7i_classification_head #(.CHAIN_MODE(1)) head();

    logic signed [7:0] layer20_input_ref[0:FEATURES1-1];
    int handoffs=0, samples_transferred=0;

    task automatic record_handoff(input string from_stage, to_stage, input int count);
        handoffs++;
        samples_transferred+=count;
        $display("INFO: P7-O %s -> %s, %0d live DUT INT8 samples in HWC order (%0d/8 handoffs)",
                 from_stage,to_stage,count,handoffs);
    endtask

    task automatic save_logits;
        string path;
        int fd;
        logic signed [31:0] logit;
        if (!$value$plusargs("P7O_LOGITS_FILE=%s",path)) begin
            path="p7o_logits_dut.txt";
            fd=$fopen("../../../../fpga_ai_accelerator.xpr","r");
            if (fd!=0) begin
                $fclose(fd);
                path={"../../../../",path};
            end
        end
        fd=$fopen(path,"w");
        if (fd==0) $fatal(1,"P7-O could not create %s",path);
        $fdisplay(fd,"P7O_RESNET18_LOGITS_INT32 %0d",CLASSES);
        for (int i=0; i<CLASSES; i++) begin
            logit=head.get_chain_logit(i);
            $fdisplay(fd,"%08h",logit);
        end
        $fdisplay(fd,"END_P7O_DUT %0d",CLASSES);
        $fclose(fd);
        $display("CAPTURE READY: P7-O %s, %0d signed INT32 logits in class order",path,CLASSES);
    endtask

    initial begin
        int fd, conv_tiles;
        string input_reference;
        logic signed [7:0] sample;
        wait (layer1.vectors_ready && layer20.vectors_ready && layer21.vectors_ready &&
              layer30.vectors_ready && layer31.vectors_ready && layer40.vectors_ready &&
              layer41.vectors_ready && head.vectors_ready);
        input_reference={layer20.data_dir,"/input.mem"};
        fd=$fopen(input_reference,"r");
        if (fd==0) $fatal(1,"P7-O missing layer2.0 input reference %s",input_reference);
        $fclose(fd);
        $readmemh(input_reference,layer20_input_ref);
        for (int i=0; i<FEATURES1; i++)
            if ($isunknown(layer20_input_ref[i]) || layer20_input_ref[i]<0)
                $fatal(1,"P7-O invalid layer2.0 input reference at HWC index %0d",i);
        $display("INFO: P7-O one simulation from quantized 224x224x3 RGB to 1000 logits");

        wait (stem.chain_done);
        if (stem.stem_tiles!=STEM_TILES || stem.pool_checked!=FEATURES1)
            $fatal(1,"P7-O incomplete Stem coverage");
        for (int i=0; i<FEATURES1; i++)
            layer1.accept_stem_sample(i,stem.get_pooled_sample(i));
        record_handoff("Stem","layer1.0",layer1.stem_samples);

        wait (layer1.chain_done);
        if (layer1.job!=LAYER1_TILES || layer1.stem_samples!=FEATURES1 ||
            layer1.total_raw*8!=4*FEATURES1 || layer1.total_reads!=4*FEATURES1)
            $fatal(1,"P7-O incomplete layer1 coverage");
        for (int i=0; i<FEATURES1; i++) begin
            sample=layer1.get_chain_sample(i);
            if ($isunknown(sample) || sample!==layer20_input_ref[i])
                $fatal(1,"P7-O layer1.1 -> layer2.0 mismatch at HWC index %0d",i);
            layer20.accept_chain_sample(i,sample);
        end
        record_handoff("layer1.1","layer2.0",layer20.chain_samples);

        wait (layer20.layer2_done);
        if (layer20.job!=LAYER20_TILES || layer20.phase_reads[2]!=FEATURES2 ||
            layer20.chain_samples!=FEATURES1)
            $fatal(1,"P7-O incomplete layer2.0 coverage");
        for (int i=0; i<FEATURES2; i++)
            layer21.accept_chain_sample(i,layer20.get_chain_sample(i));
        record_handoff("layer2.0","layer2.1",layer21.chain_samples);

        wait (layer21.chain_done);
        if (layer21.job!=LAYER21_TILES || layer21.chain_samples!=FEATURES2 ||
            layer21.reads_in_layer[0]!=FEATURES2 || layer21.reads_in_layer[1]!=FEATURES2)
            $fatal(1,"P7-O incomplete layer2.1 coverage");
        for (int i=0; i<FEATURES2; i++)
            layer30.accept_chain_sample(i,layer21.get_chain_sample(i));
        record_handoff("layer2.1","layer3.0",layer30.chain_samples);

        wait (layer30.chain_done);
        if (layer30.job!=LAYER30_TILES || layer30.phase_valid[2]!=FEATURES3 ||
            layer30.chain_samples!=FEATURES2)
            $fatal(1,"P7-O incomplete layer3.0 coverage");
        for (int i=0; i<FEATURES3; i++)
            layer31.accept_chain_sample(i,layer30.get_chain_sample(i));
        record_handoff("layer3.0","layer3.1",layer31.chain_samples);

        wait (layer31.chain_done);
        if (layer31.job!=LAYER31_TILES || layer31.chain_samples!=FEATURES3 ||
            layer31.phase_valid[0]!=FEATURES3 || layer31.phase_valid[1]!=FEATURES3)
            $fatal(1,"P7-O incomplete layer3.1 coverage");
        for (int i=0; i<FEATURES3; i++)
            layer40.accept_chain_sample(i,layer31.get_chain_sample(i));
        record_handoff("layer3.1","layer4.0",layer40.chain_samples);

        wait (layer40.chain_done);
        if (layer40.job!=LAYER40_TILES || layer40.phase_valid[2]!=FEATURES4 ||
            layer40.chain_samples!=FEATURES3)
            $fatal(1,"P7-O incomplete layer4.0 coverage");
        for (int i=0; i<FEATURES4; i++)
            layer41.accept_chain_sample(i,layer40.get_chain_sample(i));
        record_handoff("layer4.0","layer4.1",layer41.chain_samples);

        wait (layer41.chain_done);
        if (layer41.job!=LAYER41_TILES || layer41.chain_samples!=FEATURES4 ||
            layer41.phase_valid[0]!=FEATURES4 || layer41.phase_valid[1]!=FEATURES4)
            $fatal(1,"P7-O incomplete layer4.1 coverage");
        for (int i=0; i<FEATURES4; i++)
            head.accept_chain_sample(i,layer41.get_chain_sample(i));
        record_handoff("layer4.1","GAP + FC",head.chain_samples);

        wait (head.chain_done);
        if (handoffs!=8 || samples_transferred!=2*(FEATURES1+FEATURES2+FEATURES3+FEATURES4) ||
            head.chain_samples!=FEATURES4 || head.done_count!=1 || head.pool_count!=POOLED ||
            head.group_count!=CLASSES/8 || head.logits_checked!=CLASSES)
            $fatal(1,"P7-O incomplete network or classification coverage");
        conv_tiles=stem.stem_tiles+layer1.job+layer20.job+layer21.job+
                   layer30.job+layer31.job+layer40.job+layer41.job;
        save_logits();
        $display("PASS: P7-O ResNet18 full chain, %0d convolution tiles, %0d live handoffs, %0d/%0d logits, Top-1/Top-5 correct",
                 conv_tiles,handoffs,head.logits_checked,CLASSES);
        $finish;
    end

    initial begin
        #(64'd8000000000);
        $fatal(1,"P7-O timeout: completed handoffs=%0d/8, checked logits=%0d/%0d",handoffs,head.logits_checked,CLASSES);
    end
endmodule
