`timescale 1ns / 1ps

// P7-O front and P8-E tail from e228e9e. Each top creates one independent network.
module p8f_p7o_full_network #(parameter int SCHEDULE = 0);
    localparam string PATH_NAME = SCHEDULE == 0 ? "F_AA" : "F_CC";
    localparam int F1 = 56*56*64, F2 = 28*28*128, F3 = 14*14*256, F4 = 7*7*512;
    localparam int STEM_TILES = 1568, NETWORK_TILES = 10896;
    localparam int NETWORK_HANDOFFS = 8, NETWORK_SAMPLES = 2*(F1+F2+F3+F4);

    tb_fpga_system_top_p7j_stem #(.CHAIN_MODE(1)) stem();
    tb_fpga_system_top_p7c_layer1_chain #(.CHAIN_MODE(1), .EXTERNAL_STEM(1)) layer1();
    tb_fpga_system_top_p7b_layer2_block #(.CHAIN_MODE(1), .NETWORK_CHAIN(1)) layer20();
    tb_fpga_system_top_p7d_layer2_1_block #(.CHAIN_MODE(1)) layer21();
    tb_fpga_system_top_p7e_layer3_0_block #(.CHAIN_MODE(1)) layer30();
    p8f_layer31_8tiles_test #(
        .FULL_LAYER(1), .RESIDUAL_BLOCK(1), .SCHED1(SCHEDULE), .SCHED2(SCHEDULE), .CHAIN_MODE(1)
    ) layer31 (.clk(layer30.clk));
    tb_fpga_system_top_p8de_p7n_layer4_head #(.EXTERNAL_LAYER31(1)) tail();

    logic signed [7:0] layer20_input_ref [0:F1-1];
    int stem_starts = 0, shared_handoffs = 0, shared_samples = 0;
    time first_stem_start = 0, pool_end = 0;
    time s1 = 0, r1 = 0, s20 = 0, r20 = 0, s21 = 0, r21 = 0, s30 = 0, r30 = 0;

    always @(posedge stem.clk) if (stem.rst_n && stem.dut.accepted_start) begin
        if (stem_starts == 0) first_stem_start = $time;
        stem_starts++;
    end

    // The original drivers update their read counts after #1 or #2 on the accepting edge.
    always @(posedge stem.clk)
        if (stem.rst_n && stem.pool_in_valid && stem.pool_checked == F1-1) pool_end = $time;

    always @(posedge layer1.clk) if (layer1.rst_n) begin
        if (layer1.start && s1 == 0) s1 = $time;
        if (layer1.out_rd_en && layer1.total_reads == 4*F1-1) r1 = $time;
    end

    always @(posedge layer20.clk) if (layer20.rst_n) begin
        if (layer20.start && s20 == 0) s20 = $time;
        if (layer20.out_rd_en && layer20.total_reads == 3*F2-1) r20 = $time;
    end

    always @(posedge layer21.clk) if (layer21.rst_n) begin
        if (layer21.start && s21 == 0) s21 = $time;
        if (layer21.out_rd_en && layer21.total_reads == 2*F2-1) r21 = $time;
    end

    always @(posedge layer30.clk) if (layer30.rst_n) begin
        if (layer30.start && s30 == 0) s30 = $time;
        if (layer30.out_rd_en && layer30.total_valid+layer30.total_tail_reads == 1536*128-1)
            r30 = $time;
    end

    task automatic handoff(input string boundary, input int received, expected);
        if (received != expected) $fatal(1,"%s received %0d of %0d samples",boundary,received,expected);
        shared_handoffs++;
        shared_samples += received;
        $display("HANDOFF P8-F %s %s: %0d live HWC bytes",PATH_NAME,boundary,received);
    endtask

    task automatic run_front;
        string path;
        int fd;
        logic signed [7:0] sample;
        wait (layer1.vectors_ready && layer20.vectors_ready && layer21.vectors_ready &&
              layer30.vectors_ready && layer31.vectors_ready &&
              tail.vectors_ready);
        // In network mode layer2.0 stores live samples directly in its input buffer.
        path = {layer20.data_dir, "/input.mem"};
        fd = $fopen(path, "r");
        if (!fd) $fatal(1, "Missing layer2.0 input reference %s", path);
        $fclose(fd);
        $readmemh(path, layer20_input_ref);

        wait (stem.chain_done);
        if (stem_starts != STEM_TILES || stem.stem_tiles != STEM_TILES || stem.pool_checked != F1)
            $fatal(1, "Incomplete Stem coverage");
        for (int i = 0; i < F1; i++)
            layer1.accept_stem_sample(i, stem.get_pooled_sample(i));
        handoff("Stem -> layer1.0", layer1.stem_samples, F1);

        wait (layer1.chain_done);
        if (layer1.job != 4*392 || layer1.total_raw*8 != 4*F1 || layer1.total_reads != 4*F1)
            $fatal(1, "Incomplete layer1 coverage");
        for (int i = 0; i < F1; i++) begin
            sample = layer1.get_chain_sample(i);
            if ($isunknown({sample,layer20_input_ref[i]}) || sample !== layer20_input_ref[i])
                $fatal(1, "layer1.1 -> layer2.0 mismatch at HWC index %0d", i);
            layer20.accept_chain_sample(i, sample);
        end
        handoff("layer1.1 -> layer2.0", layer20.chain_samples, F1);

        wait (layer20.layer2_done);
        if (layer20.job != 3*784 || layer20.phase_reads[2] != F2)
            $fatal(1, "Incomplete layer2.0 coverage");
        for (int i = 0; i < F2; i++)
            layer21.accept_chain_sample(i, layer20.get_chain_sample(i));
        handoff("layer2.0 -> layer2.1", layer21.chain_samples, F2);

        wait (layer21.chain_done);
        if (layer21.job != 2*784 || layer21.reads_in_layer[0] != F2 || layer21.reads_in_layer[1] != F2)
            $fatal(1, "Incomplete layer2.1 coverage");
        for (int i = 0; i < F2; i++)
            layer30.accept_chain_sample(i, layer21.get_chain_sample(i));
        handoff("layer2.1 -> layer3.0", layer30.chain_samples, F2);

        wait (layer30.chain_done);
        if (layer30.job != 3*512 || layer30.phase_valid[2] != F3 ||
            layer31.chain_samples != 0 || layer31.rst_n !== 1'b0)
            $fatal(1, "Incomplete layer3.0 coverage");
        for (int i = 0; i < F3; i++)
            layer31.accept_chain_sample(i, layer30.get_chain_sample(i));
        handoff("layer3.0 -> layer3.1", layer31.chain_samples, F3);

        wait (layer31.chain_done);
        if (layer31.chain_tiles != 2*512 || layer31.chain_samples != F3 ||
            layer31.totals[0][0].valid_reads != F3 || layer31.totals[1][0].valid_reads != F3 ||
            tail.t40.starts != 0 || tail.layer40.chain_samples != 0)
            $fatal(1, "Invalid layer3.1 -> layer4.0 boundary");
        // Release the downstream input after all drivers settle on this edge.
        #1ps;
        for (int i = 0; i < F3; i++)
            tail.accept_layer31_sample(i,layer31.get_chain_sample(i));
        handoff("layer3.1 -> layer4.0",tail.layer40.chain_samples,F3);
    endtask

    task automatic boundary(input int fd, input string upstream, downstream,
                            input int count, input time last_edge, next_edge);
        longint last_cycle, start_cycle, gap;
        last_cycle = tail.cycles(first_stem_start,last_edge);
        start_cycle = tail.cycles(first_stem_start,next_edge);
        gap = tail.cycles(last_edge,next_edge);
        if (start_cycle-last_cycle != gap) $fatal(1,"P8-F inconsistent boundary %s",upstream);
        $fdisplay(fd,"%s,%s,%0d,0,0,0,0,%0d,%0d,%0d",upstream,downstream,count,last_cycle,start_cycle,gap);
        $display("P8-F %s boundary %s -> %s samples=%0d last=%0d next=%0d gap=%0d",
                 PATH_NAME,upstream,downstream,count,last_cycle,start_cycle,gap);
    endtask

    task automatic report_boundaries;
        int fd;
        fd = $fopen("boundaries.csv","w");
        if (!fd) $fatal(1,"P8-F cannot write boundaries.csv");
        $fdisplay(fd,"source,destination,samples,duplicates,missing,unknown,errors,upstream_last_read_cycle,downstream_first_start_cycle,gap_cycles");
        boundary(fd,"Stem","layer1.0",layer1.stem_samples,pool_end,s1);
        boundary(fd,"layer1.1","layer2.0",layer20.chain_samples,r1,s20);
        boundary(fd,"layer2.0","layer2.1",layer21.chain_samples,r20,s21);
        boundary(fd,"layer2.1","layer3.0",layer30.chain_samples,r21,s30);
        boundary(fd,"layer3.0","layer3.1",layer31.chain_samples,r30,layer31.first_start);
        boundary(fd,"layer3.1","layer4.0",tail.layer40.chain_samples,layer31.last_read_edge,tail.t40.first_start);
        boundary(fd,"layer4.0","layer4.1",tail.layer41_e.chain_samples,tail.t40.last_read,
                 tail.layer41_e.block41.conv1.first_start_edge);
        boundary(fd,"layer4.1","GAP/FC",tail.head_e.head.chain_samples,
                 tail.layer41_e.block41.conv2.last_readback_edge,tail.head_e.first_start);
        $fclose(fd);

        // Export the eight receiving buffers after the network has finished.
        // Order and lengths follow boundaries.csv. These bytes are never replayed.
        fd = $fopen("handoffs_hwc.mem","w");
        if (!fd) $fatal(1,"P8-F cannot write handoffs_hwc.mem");
        for (int i=0; i<F1; i++) $fdisplay(fd,"%02h",layer1.stem_from_dut[i]);
        for (int i=0; i<F1; i++) $fdisplay(fd,"%02h",layer20.input_q[i]);
        for (int i=0; i<F2; i++) $fdisplay(fd,"%02h",layer21.chain_input[i]);
        for (int i=0; i<F2; i++) $fdisplay(fd,"%02h",layer30.chain_input[i]);
        for (int i=0; i<F3; i++) $fdisplay(fd,"%02h",layer31.chain_input[i]);
        for (int i=0; i<F3; i++) $fdisplay(fd,"%02h",tail.layer40.chain_input[i]);
        for (int i=0; i<F4; i++) $fdisplay(fd,"%02h",p8d_layer41_block_fixture::input_q[i]);
        for (int i=0; i<F4; i++) $fdisplay(fd,"%02h",tail.head_e.head.chain_input[i]);
        $fclose(fd);
    endtask

    task automatic report_cycles;
        int fd;
        longint front, back, total, before30, block30, gap1, block31, gap2;
        front = tail.cycles(first_stem_start,tail.t40.first_start);
        back = tail.cycles(tail.t40.first_start,tail.head_e.last_logit);
        total = tail.cycles(first_stem_start,tail.head_e.last_logit);
        before30 = tail.cycles(first_stem_start,s30);
        block30 = tail.cycles(s30,r30);
        gap1 = tail.cycles(r30,layer31.first_start);
        block31 = tail.cycles(layer31.first_start,layer31.last_read_edge);
        gap2 = tail.cycles(layer31.last_read_edge,tail.t40.first_start);
        if (front != before30+block30+gap1+block31+gap2 || total != front+back)
            $fatal(1,"P8-F %s inconsistent network timing",PATH_NAME);
        $display("P8-F %s edges_ns stem=%0d s30=%0d r30=%0d s31=%0d r31=%0d s40=%0d last_logit=%0d",
                 PATH_NAME,first_stem_start,s30,r30,layer31.first_start,layer31.last_read_edge,
                 tail.t40.first_start,tail.head_e.last_logit);
        fd = $fopen("cycles.csv","w");
        if (!fd) $fatal(1,"P8-F cannot write cycles.csv");
        $fdisplay(fd,"metric,cycles");
        $fdisplay(fd,"stem_start_to_layer4_0_start,%0d",front);
        $fdisplay(fd,"layer4_0_start_to_last_logit,%0d",back);
        $fdisplay(fd,"stem_start_to_last_logit,%0d",total);
        $fdisplay(fd,"stem_start_to_layer3_0_start,%0d",before30);
        $fdisplay(fd,"layer3_0_start_to_last_read,%0d",block30);
        $fdisplay(fd,"layer3_0_last_read_to_layer3_1_start,%0d",gap1);
        $fdisplay(fd,"layer3_1_start_to_last_read,%0d",block31);
        $fdisplay(fd,"layer3_1_last_read_to_layer4_0_start,%0d",gap2);
        $fclose(fd);
    endtask

    initial begin : check_network
        int scores_file, shared_tiles, d_tiles, e_tiles;
        if (SCHEDULE != 0 && SCHEDULE != 2) $fatal(1,"P8-F unexpected schedule");
        run_front();
        scores_file = $fopen("logits.csv","w");
        if (!scores_file) $fatal(1,"P8-F cannot write logits.csv");
        $fdisplay(scores_file,"class_id,reference_int32,dut_int32");
        tail.check_scores(scores_file);
        $fclose(scores_file);
        // Retain the original D/E tail assertions and use only E for network timing.
        tail.report_tail_cycles(0);
        shared_tiles = stem.stem_tiles + layer1.job + layer20.job + layer21.job + layer30.job
                       + layer31.chain_tiles + tail.t40.starts;
        d_tiles = shared_tiles + tail.layer41_d.block41.conv1.completed_tiles
                  + tail.layer41_d.block41.conv2.completed_tiles;
        e_tiles = shared_tiles + tail.layer41_e.block41.conv1.completed_tiles
                  + tail.layer41_e.block41.conv2.completed_tiles;
        if (d_tiles != NETWORK_TILES || e_tiles != NETWORK_TILES || shared_handoffs+2 != NETWORK_HANDOFFS ||
            shared_samples + tail.layer41_d.chain_samples + tail.head_d.head.chain_samples != NETWORK_SAMPLES ||
            shared_samples + tail.layer41_e.chain_samples + tail.head_e.head.chain_samples != NETWORK_SAMPLES ||
            tail.layer41_e.chain_samples != F4 || tail.head_e.head.chain_samples != F4 ||
            tail.head_e.head.pool_count != 512 || tail.head_e.groups_accepted != 125)
            $fatal(1,"P8-F incomplete network D=%0d E=%0d handoffs=%0d bytes=%0d",
                   d_tiles,e_tiles,shared_handoffs,shared_samples);
        $display("P8-F %s coverage tiles=%0d+%0d+%0d+%0d+%0d+%0d+%0d+%0d HWC=%0d GAP=%0d FC=%0d",
                 PATH_NAME,stem.stem_tiles,layer1.job,layer20.job,layer21.job,layer30.job,layer31.chain_tiles,
                 tail.t40.starts,tail.layer41_e.block41.conv1.completed_tiles+tail.layer41_e.block41.conv2.completed_tiles,
                 shared_samples+tail.layer41_e.chain_samples+tail.head_e.head.chain_samples,
                 tail.head_e.head.pool_count,tail.head_e.groups_accepted);
        report_boundaries();
        report_cycles();
        $display("PASS: P8-F F3 %s full network 10896 Tiles, 8 live handoffs, 1000/1000 INT32 logits",
                 PATH_NAME);
        $finish;
    end

    initial begin
        #(64'd8000000000);
        $fatal(1,"P8-F %s timeout Stem starts=%0d handoffs=%0d layer4.0 starts=%0d groups=%0d/%0d",
               PATH_NAME,stem_starts,shared_handoffs,tail.t40.starts,tail.head_d.groups_accepted,tail.head_e.groups_accepted);
    end
endmodule

module tb_p8f_p7o_full_network_aa;
    p8f_p7o_full_network #(.SCHEDULE(0)) network();
endmodule

module tb_p8f_p7o_full_network_cc;
    p8f_p7o_full_network #(.SCHEDULE(2)) network();
endmodule
