`timescale 1ns / 1ps

module tb_fpga_system_top_p8de_p7o_full_network;
    localparam int F1 = 56*56*64, F2 = 28*28*128, F3 = 14*14*256, F4 = 7*7*512;
    localparam int STEM_TILES = 1568, NETWORK_TILES = 10896;
    localparam int NETWORK_HANDOFFS = 8, NETWORK_SAMPLES = 2*(F1+F2+F3+F4);

    tb_fpga_system_top_p7j_stem #(.CHAIN_MODE(1)) stem();
    tb_fpga_system_top_p7c_layer1_chain #(.CHAIN_MODE(1), .EXTERNAL_STEM(1)) layer1();
    tb_fpga_system_top_p7b_layer2_block #(.CHAIN_MODE(1), .NETWORK_CHAIN(1)) layer20();
    tb_fpga_system_top_p7d_layer2_1_block #(.CHAIN_MODE(1)) layer21();
    tb_fpga_system_top_p7e_layer3_0_block #(.CHAIN_MODE(1)) layer30();
    tb_fpga_system_top_p7f_layer3_1_block #(.CHAIN_MODE(1)) layer31();
    tb_fpga_system_top_p8de_p7n_layer4_head #(.EXTERNAL_LAYER31(1)) tail();

    logic signed [7:0] layer20_input_ref [0:F1-1];
    int stem_starts = 0, shared_handoffs = 0, shared_samples = 0;
    time first_stem_start = 0;

    always @(posedge stem.clk) if (stem.rst_n && stem.dut.accepted_start) begin
        if (stem_starts == 0) first_stem_start = $time;
        stem_starts++;
    end

    task automatic handoff(input string boundary, input int received, expected);
        if (received != expected) $fatal(1,"%s received %0d of %0d samples",boundary,received,expected);
        shared_handoffs++;
        shared_samples += received;
        $display("HANDOFF P8-D/P8-E P7-O %s: %0d live HWC bytes per path",boundary,received);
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
        if (layer30.job != 3*512 || layer30.phase_valid[2] != F3)
            $fatal(1, "Incomplete layer3.0 coverage");
        for (int i = 0; i < F3; i++)
            layer31.accept_chain_sample(i, layer30.get_chain_sample(i));
        handoff("layer3.0 -> layer3.1", layer31.chain_samples, F3);

        wait (layer31.chain_done);
        if (layer31.job != 2*512 || layer31.phase_valid[0] != F3 || layer31.phase_valid[1] != F3 ||
            tail.t40.starts != 0)
            $fatal(1, "Invalid layer3.1 -> layer4.0 boundary");
        // Release the downstream input after all drivers settle on this edge.
        #1ps;
        for (int i = 0; i < F3; i++)
            tail.accept_layer31_sample(i,layer31.get_chain_sample(i));
        handoff("layer3.1 -> shared layer4.0",tail.layer40.chain_samples,F3);
    endtask

    initial begin : compare_networks
        int scores_file, cycles_file, shared_tiles, d_tiles, e_tiles;
        scores_file = $fopen("p8de_p7o_logits.csv","w");
        cycles_file = $fopen("p8de_p7o_cycles.csv","w");
        if (!scores_file || !cycles_file) $fatal(1,"Cannot open P8-D/P8-E P7-O CSVs");
        $fdisplay(scores_file,"class_id,reference_int32,p8d_int32,p8e_int32");
        $fdisplay(cycles_file,"metric,p8d_cycles,p8e_cycles,cycles_saved,reduction_pct,speedup");

        run_front();
        tail.check_scores(scores_file);
        shared_tiles = stem.stem_tiles + layer1.job + layer20.job + layer21.job + layer30.job + layer31.job
                       + tail.t40.starts;
        d_tiles = shared_tiles + tail.layer41_d.block41.conv1.completed_tiles + tail.layer41_d.block41.conv2.completed_tiles;
        e_tiles = shared_tiles + tail.layer41_e.block41.conv1.completed_tiles + tail.layer41_e.block41.conv2.completed_tiles;
        if (d_tiles != NETWORK_TILES || e_tiles != NETWORK_TILES || shared_handoffs+2 != NETWORK_HANDOFFS ||
            shared_samples + tail.layer41_d.chain_samples + tail.head_d.head.chain_samples != NETWORK_SAMPLES ||
            shared_samples + tail.layer41_e.chain_samples + tail.head_e.head.chain_samples != NETWORK_SAMPLES)
            $fatal(1,"Incomplete P7-O coverage P8D=%0d P8E=%0d shared_handoffs=%0d shared_bytes=%0d",
                   d_tiles,e_tiles,shared_handoffs,shared_samples);

        tail.metric(cycles_file,"stem_start_to_layer4_0_start",
                    first_stem_start,tail.t40.first_start,first_stem_start,tail.t40.first_start);
        tail.report_tail_cycles(cycles_file);
        tail.metric(cycles_file,"stem_start_to_last_logit",
                    first_stem_start,tail.head_d.last_logit,first_stem_start,tail.head_e.last_logit);
        $fclose(scores_file);
        $fclose(cycles_file);
        $display("PASS: P8-D/P8-E P7-O full network: %0d convolution tiles, %0d live HWC handoffs (%0d bytes) per path, 1000/1000 signed INT32 logits and Top-5 match",
                 NETWORK_TILES,NETWORK_HANDOFFS,NETWORK_SAMPLES);
        $finish;
    end

    initial begin
        #(64'd8000000000); // P7-O's 8 s simulated-time limit.
        $fatal(1,"P8-D/P8-E P7-O timeout Stem starts=%0d shared handoffs=%0d layer4.0 starts=%0d logit groups=%0d/%0d",
               stem_starts,shared_handoffs,tail.t40.starts,tail.head_d.groups_accepted,tail.head_e.groups_accepted);
    end
endmodule
