`timescale 1ns / 1ps

// The three hosts share the simulation time axis. Only layer2.1 is replayed.
module tb_p8f_layer30_31_40;
    localparam int INPUTS = 28*28*128, PLANE = 14*14*256, OUTPUTS = 7*7*512;
    localparam time CLOCK_PERIOD = 10ns;
    tb_fpga_system_top_p7e_layer3_0_block #(.CHAIN_MODE(1)) layer30();
    p8f_layer31_8tiles_test #(
        .FULL_LAYER(1), .RESIDUAL_BLOCK(1), .SCHED1(2), .SCHED2(2), .CHAIN_MODE(1)
    ) layer31 (.clk(layer30.clk));
    tb_fpga_system_top_p8c_layer4_0_block #(.CHAIN_MODE(1)) layer40();

    time s30 = 0, r30 = 0;
    int reads30 = 0;

    // P7-E checks the response after #2. Use the edge accepting the read address.
    always @(posedge layer30.clk) if (layer30.rst_n) begin
        if (layer30.start && s30 == 0) s30 = $time;
        if (layer30.out_rd_en) begin
            reads30++;
            if (reads30 == 1536*128) r30 = $time;
        end
    end

    task automatic load_capture;
        string path, tag;
        int fd, fields, h, w, c, samples;
        logic [31:0] word;
        if (!$value$plusargs("P7L_LAYER2_CAPTURE=%s",path))
            path = "fpga_ai_accelerator/p7l_layer2_1_dut.txt";
        fd = $fopen(path,"r");
        if (!fd) $fatal(1,"P8-F F2 missing layer2.1 capture %s",path);
        fields = $fscanf(fd,"%s %d %d %d",tag,h,w,c);
        if (fields != 4 || tag != "P7L_LAYER2_1_DUT_HWC" || h != 28 || w != 28 || c != 128)
            $fatal(1,"P8-F F2 invalid layer2.1 capture header");
        for (int i=0; i<INPUTS; i++) begin
            fields = $fscanf(fd,"%h",word);
            if (fields != 1 || $isunknown(word) || word > 127)
                $fatal(1,"P8-F F2 invalid layer2.1 capture at index=%0d",i);
            layer30.accept_chain_sample(i,$signed(word[7:0]));
        end
        fields = $fscanf(fd,"%s %d",tag,samples);
        if (fields != 2 || tag != "END_P7L_DUT" || samples != INPUTS || $fscanf(fd,"%s",tag) == 1)
            $fatal(1,"P8-F F2 invalid layer2.1 capture footer");
        $fclose(fd);
        $display("P8-F F2 layer2.1 replay samples=%0d",layer30.chain_samples);
    endtask

    function automatic longint cycles(input time first_edge, last_edge);
        if (first_edge == 0 || last_edge <= first_edge || (last_edge-first_edge)%CLOCK_PERIOD != 0)
            $fatal(1,"P8-F F2 invalid timing edges %0t -> %0t",first_edge,last_edge);
        return (last_edge-first_edge)/CLOCK_PERIOD;
    endfunction

    task automatic report_chain;
        time s31, r31, s40, r40;
        longint t30, t31, t40, g1, g2, total;
        int fd;
        s31 = layer31.first_start;
        r31 = layer31.last_read_edge;
        s40 = layer40.block_start;
        r40 = layer40.last_readback_edge;
        t30 = cycles(s30,r30);
        g1 = cycles(r30,s31);
        t31 = cycles(s31,r31);
        g2 = cycles(r31,s40);
        t40 = cycles(s40,r40);
        total = cycles(s30,r40);
        if (total != t30+g1+t31+g2+t40) $fatal(1,"P8-F F2 inconsistent chain timing");
        $display("P8-F F2 edges_ns s30=%0d r30=%0d s31=%0d r31=%0d s40=%0d r40=%0d",
                 s30,r30,s31,r31,s40,r40);
        $display("P8-F F2 cycles layer3.0=%0d gap1=%0d layer3.1=%0d gap2=%0d layer4.0=%0d total=%0d",
                 t30,g1,t31,g2,t40,total);

        // Successful sequential receipt and full coverage imply zero errors.
        fd = $fopen("boundaries.csv","w");
        if (!fd) $fatal(1,"P8-F F2 cannot write boundaries.csv");
        $fdisplay(fd,"source,destination,samples,duplicates,missing,unknown,errors,upstream_last_read_cycle,downstream_first_start_cycle,gap_cycles");
        $fdisplay(fd,"layer3.0,layer3.1,%0d,0,0,0,0,%0d,%0d,%0d",
                  layer31.chain_samples,cycles(s30,r30),cycles(s30,s31),g1);
        $fdisplay(fd,"layer3.1,layer4.0,%0d,0,0,0,0,%0d,%0d,%0d",
                  layer40.chain_samples,cycles(s30,r31),cycles(s30,s40),g2);
        $fclose(fd);

        fd = $fopen("cycles.csv","w");
        if (!fd) $fatal(1,"P8-F F2 cannot write cycles.csv");
        $fdisplay(fd,"metric,cycles");
        $fdisplay(fd,"layer3_0_start_to_last_read,%0d",t30);
        $fdisplay(fd,"layer3_0_last_read_to_layer3_1_start,%0d",g1);
        $fdisplay(fd,"layer3_1_start_to_last_read,%0d",t31);
        $fdisplay(fd,"layer3_1_last_read_to_layer4_0_start,%0d",g2);
        $fdisplay(fd,"layer4_0_start_to_last_read,%0d",t40);
        $fdisplay(fd,"layer3_0_start_to_layer4_0_last_read,%0d",total);
        $fdisplay(fd,"layer3_1_sum_start_to_done,%0d",layer31.chain_sum_cycles);
        $fclose(fd);
    endtask

    initial begin : run_chain
        logic signed [7:0] sample;
        int fd;
        wait (layer30.vectors_ready && layer31.vectors_ready && layer40.vectors_ready);
        load_capture();
        wait (layer30.chain_done);
        if (layer30.job != 1536 || layer30.phase_valid[2] != PLANE || layer30.chain_samples != INPUTS ||
            reads30 != 1536*128 || layer31.chain_samples != 0 || layer31.rst_n !== 1'b0)
            $fatal(1,"P8-F F2 incomplete layer3.0 or early layer3.1 start");
        for (int i=0; i<PLANE; i++) begin
            sample = layer30.get_chain_sample(i);
            layer31.accept_chain_sample(i,sample);
            if (layer31.chain_input[i] !== sample)
                $fatal(1,"P8-F F2 layer3.1 live input mismatch index=%0d",i);
        end
        $display("P8-F F2 layer3.0 -> layer3.1 live HWC=%0d",layer31.chain_samples);
        wait (layer31.chain_done);
        if (layer31.chain_tiles != 1024 || layer31.chain_samples != PLANE ||
            layer40.chain_samples != 0 || layer40.starts != 0 || layer40.rst_n !== 1'b0)
            $fatal(1,"P8-F F2 incomplete layer3.1 or early layer4.0 start");
        for (int i=0; i<PLANE; i++) begin
            sample = layer31.get_chain_sample(i);
            layer40.accept_chain_sample(i,sample);
            if (layer40.chain_input[i] !== sample)
                $fatal(1,"P8-F F2 layer4.0 live input mismatch index=%0d",i);
        end
        $display("P8-F F2 layer3.1 -> layer4.0 live HWC=%0d",layer40.chain_samples);
        wait (layer40.chain_done);
        if (layer40.tile_no != 768 || layer40.starts != 768 || layer40.dones != 768 ||
            layer40.chain_samples != PLANE || layer30.job+layer31.chain_tiles+layer40.tile_no != 3328)
            $fatal(1,"P8-F F2 incomplete layer4.0 or chain coverage");
        // Export only after all three blocks have completed. Nothing is read back from disk.
        fd = $fopen("layer30_hwc.mem","w");
        if (!fd) $fatal(1,"P8-F F2 cannot write layer30_hwc.mem");
        for (int i=0; i<PLANE; i++) $fdisplay(fd,"%02h",layer31.chain_input[i]);
        $fclose(fd);
        fd = $fopen("layer40_hwc.mem","w");
        if (!fd) $fatal(1,"P8-F F2 cannot write layer40_hwc.mem");
        for (int i=0; i<OUTPUTS; i++) begin
            sample = layer40.get_chain_sample(i);
            if ($isunknown(sample) || int'($signed(sample)) !== layer40.golden[2*OUTPUTS+i])
                $fatal(1,"P8-F F2 final layer4.0 mismatch index=%0d",i);
            $fdisplay(fd,"%02h",sample);
        end
        $fclose(fd);
        report_chain();
        $display("P8-F F2 tiles=1536+1024+768 final_INT8=%0d/%0d",OUTPUTS,OUTPUTS);
        $display("PASS: P8-F F2 layer3.0 -> layer3.1 C/C -> layer4.0 3328-tile chain");
        $finish;
    end

    initial begin
        #(64'd6000000000);
        $fatal(1,"P8-F F2 global timeout layer3.0=%0d layer3.1=%0d layer4.0=%0d",
               layer30.job,layer31.chain_samples,layer40.tile_no);
    end
endmodule
