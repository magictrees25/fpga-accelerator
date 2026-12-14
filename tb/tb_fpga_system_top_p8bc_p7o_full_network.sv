`timescale 1ns / 1ps

module tb_fpga_system_top_p8bc_p7o_full_network;
    localparam time CLOCK_PERIOD = 10ns;
    localparam int F1 = 56*56*64, F2 = 28*28*128, F3 = 14*14*256, F4 = 7*7*512;
    localparam int STEM_TILES = 1568, NETWORK_TILES = 10896, CLASSES = 1000;
    localparam int NETWORK_SAMPLES = 2*(F1+F2+F3+F4);

    // Run the common hardware once. Both layer4.0 drivers consume this run's layer3.1 readback.
    tb_fpga_system_top_p7j_stem #(.CHAIN_MODE(1)) stem();
    tb_fpga_system_top_p7c_layer1_chain #(.CHAIN_MODE(1), .EXTERNAL_STEM(1)) layer1();
    tb_fpga_system_top_p7b_layer2_block #(.CHAIN_MODE(1), .NETWORK_CHAIN(1)) layer20();
    tb_fpga_system_top_p7d_layer2_1_block #(.CHAIN_MODE(1)) layer21();
    tb_fpga_system_top_p7e_layer3_0_block #(.CHAIN_MODE(1)) layer30();
    tb_fpga_system_top_p7f_layer3_1_block #(.CHAIN_MODE(1)) layer31();
    p8bc_p7n_path #(.REUSE4(0)) p8b();
    p8bc_p7n_path #(.REUSE4(1)) p8c();

    logic signed [7:0] layer20_input_ref [0:F1-1];
    int stem_starts = 0, shared_handoffs = 0, shared_samples = 0;
    time first_stem_start = 0;
    int scores_file, cycles_file;

    always @(posedge stem.clk) if (stem.rst_n && stem.dut.accepted_start) begin
        if (stem_starts == 0) first_stem_start = $time;
        stem_starts++;
    end

    task automatic handoff(input string boundary, input int received, expected);
        if (received != expected) $fatal(1, "%s received %0d of %0d samples", boundary, received, expected);
        shared_handoffs++;
        shared_samples += received;
        $display("HANDOFF P8-B/P8-C P7-O %s: %0d live HWC bytes", boundary, received);
    endtask

    task automatic run_front;
        string path;
        int fd;
        logic signed [7:0] sample;
        wait (layer1.vectors_ready && layer20.vectors_ready && layer21.vectors_ready &&
              layer30.vectors_ready && layer31.vectors_ready && p8b.vectors_ready && p8c.vectors_ready);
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
            p8b.t40.starts != 0 || p8c.t40.starts != 0)
            $fatal(1, "Invalid layer3.1 -> layer4.0 boundary");
        // Release both independent drivers after all clocks have settled on this edge.
        #1ps;
        for (int i = 0; i < F3; i++) begin
            sample = layer31.get_chain_sample(i);
            p8b.g40.block40.accept_chain_sample(i, sample);
            p8c.g40.block40.accept_chain_sample(i, sample);
        end
        if (p8c.g40.block40.chain_samples != F3) $fatal(1, "Incomplete P8-C layer4.0 input");
        handoff("layer3.1 -> both layer4.0 blocks", p8b.g40.block40.chain_samples, F3);
    endtask

    function automatic longint cycles(input time first_edge, last_edge);
        if (first_edge == 0 || last_edge <= first_edge || (last_edge-first_edge)%CLOCK_PERIOD != 0)
            $fatal(1, "Invalid 10 ns timing interval %0t -> %0t", first_edge, last_edge);
        return longint'((last_edge-first_edge)/CLOCK_PERIOD);
    endfunction

    task automatic report_interval(input string name, input time b0, b1, c0, c1);
        longint b, c;
        real reduction, speedup;
        b = cycles(b0, b1);
        c = cycles(c0, c1);
        reduction = 100.0 * real'(b-c) / real'(b);
        speedup = real'(b) / real'(c);
        $fdisplay(cycles_file, "%s,%0d,%0d,%0d,%0.6f,%0.6f", name, b, c, b-c, reduction, speedup);
        $display("PERF P8-B/P8-C P7-O %s P8B=%0d P8C=%0d cycles_saved=%0d reduction_pct=%0.4f speedup=%0.6f",
                 name, b, c, b-c, reduction, speedup);
    endtask

    initial begin : compare_networks
        int shared_tiles;
        logic signed [31:0] expected, b, c;
        scores_file = $fopen("p8bc_p7o_logits.csv", "w");
        cycles_file = $fopen("p8bc_p7o_cycles.csv", "w");
        if (!scores_file || !cycles_file) $fatal(1, "Cannot open P7-O score or timing CSV");
        $fdisplay(scores_file, "class_id,reference_int32,p8b_int32,p8c_int32");
        $fdisplay(cycles_file, "metric,p8b_cycles,p8c_cycles,cycles_saved,reduction_pct,speedup");

        run_front();
        wait (p8b.complete && p8c.complete);
        // Both tail monitors have already checked the two remaining HWC handoffs and all 125 score handshakes.
        shared_tiles = stem.stem_tiles + layer1.job + layer20.job + layer21.job + layer30.job + layer31.job;
        if (shared_tiles + p8b.t40.starts + p8b.t41.starts != NETWORK_TILES ||
            shared_tiles + p8c.t40.starts + p8c.t41.starts != NETWORK_TILES || shared_handoffs != 6 ||
            shared_samples + p8b.layer41.chain_samples + p8b.head.chain_samples != NETWORK_SAMPLES ||
            shared_samples + p8c.layer41.chain_samples + p8c.head.chain_samples != NETWORK_SAMPLES)
            $fatal(1, "Incomplete full-network Tile or HWC coverage");
        if (p8b.t40.first_start != p8c.t40.first_start)
            $fatal(1, "Layer4.0 starts on different clock edges: P8B=%0t P8C=%0t", p8b.t40.first_start, p8c.t40.first_start);

        for (int id = 0; id < CLASSES; id++) begin
            expected = p8b.head.logits_ref[id]; // Independent integer reference for the RGB image (frame 0).
            b = p8b.head.get_chain_logit(id);
            c = p8c.head.get_chain_logit(id);
            if ($isunknown({expected,b,c}) || b !== expected || c !== expected)
                $fatal(1, "P7-O class %0d reference=%0d P8B=%0d P8C=%0d", id, expected, b, c);
            $fdisplay(scores_file, "%0d,%0d,%0d,%0d", id, expected, b, c);
        end
        for (int rank = 0; rank < 5; rank++) begin
            if ($isunknown(p8b.head.top5_ref[rank]) || p8b.head.best_class[rank] !== int'(p8b.head.top5_ref[rank]) ||
                p8c.head.best_class[rank] !== p8b.head.best_class[rank])
                $fatal(1, "P7-O Top-5 mismatch at rank %0d", rank+1);
            $display("TOP%0d P8-B/P8-C P7-O class=%0d", rank+1, p8b.head.best_class[rank]);
        end

        // The first three rows partition total latency. The tail subtotal matches the P7-N timing endpoints.
        report_interval("stem_start_to_layer4_0_start", first_stem_start, p8b.t40.first_start,
                                                        first_stem_start, p8c.t40.first_start);
        report_interval("layer4_0_start_to_last_read", p8b.t40.first_start, p8b.t40.last_read,
                                                       p8c.t40.first_start, p8c.t40.last_read);
        report_interval("layer4_0_last_read_to_last_logit", p8b.t40.last_read, p8b.last_logit,
                                                            p8c.t40.last_read, p8c.last_logit);
        report_interval("layer4_0_start_to_last_logit", p8b.t40.first_start, p8b.last_logit,
                                                        p8c.t40.first_start, p8c.last_logit);
        report_interval("stem_start_to_last_logit", first_stem_start, p8b.last_logit, first_stem_start, p8c.last_logit);
        $fclose(scores_file);
        $fclose(cycles_file);
        $display("PASS: P8-B/P8-C P7-O full network: %0d convolution tiles, %0d live HWC handoffs (%0d bytes) per path, 1000/1000 signed INT32 logits and Top-5 match",
                 NETWORK_TILES, shared_handoffs+2, NETWORK_SAMPLES);
        $finish;
    end

    initial begin
        #(64'd8000000000); // Same 8 s simulated-time limit as P7-O. The two tails progress concurrently.
        $fatal(1, "P7-O timeout: Stem starts=%0d shared handoffs=%0d layer4.0 starts=%0d/%0d logit groups=%0d/%0d",
               stem_starts, shared_handoffs, p8b.t40.starts, p8c.t40.starts, p8b.groups_accepted, p8c.groups_accepted);
    end
endmodule
