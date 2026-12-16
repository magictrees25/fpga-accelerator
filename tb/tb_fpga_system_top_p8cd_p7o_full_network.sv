`timescale 1ns / 1ps

// Both tails use this verified P8-C block. The timer samples the same read edge
// used by the P7-N and P7-O regressions, including tail-slot readbacks.
module p8cd_p7o_layer40;
    localparam int INPUTS = 14*14*256, TILES = 768, READS_PER_TILE = 16*8;
    tb_fpga_system_top_p8c_layer4_0_block #(.CHAIN_MODE(1)) block40();
    p8bc_p7n_block_timer #(.TILES(TILES)) timing (
        .clk(block40.clk), .rst_n(block40.rst_n), .start(block40.start),
        .busy(block40.busy), .done(block40.done), .out_rd_en(block40.out_rd_en),
        .out_rd_addr(block40.out_rd_addr), .out_rd_lane_sel(block40.out_rd_lane_sel)
    );

    task automatic check_complete;
        if (!block40.chain_done || block40.chain_samples != INPUTS ||
            timing.starts != TILES || timing.reads != TILES*READS_PER_TILE)
            $fatal(1, "%m incomplete layer4.0 coverage");
    endtask
endmodule


module tb_fpga_system_top_p8cd_p7o_full_network;
    localparam time CLOCK_PERIOD = 10ns;
    localparam int F1 = 56*56*64, F2 = 28*28*128, F3 = 14*14*256, F4 = 7*7*512;
    localparam int STEM_TILES = 1568, NETWORK_TILES = 10896, CLASSES = 1000;
    localparam int NETWORK_HANDOFFS = 8, NETWORK_SAMPLES = 2*(F1+F2+F3+F4);
    localparam int TILES_PER_CONV = 256, READS_PER_TILE = 16*8;

    // Stem through layer3.1 runs once. Both tails consume its live HWC readbacks.
    tb_fpga_system_top_p7j_stem #(.CHAIN_MODE(1)) stem();
    tb_fpga_system_top_p7c_layer1_chain #(.CHAIN_MODE(1), .EXTERNAL_STEM(1)) layer1();
    tb_fpga_system_top_p7b_layer2_block #(.CHAIN_MODE(1), .NETWORK_CHAIN(1)) layer20();
    tb_fpga_system_top_p7d_layer2_1_block #(.CHAIN_MODE(1)) layer21();
    tb_fpga_system_top_p7e_layer3_0_block #(.CHAIN_MODE(1)) layer30();
    tb_fpga_system_top_p7f_layer3_1_block #(.CHAIN_MODE(1)) layer31();

    p8cd_p7o_layer40 layer40_c();
    p8cd_p7o_layer40 layer40_d();
    tb_fpga_system_top_p7h_layer4_1_block #(.CHAIN_MODE(1)) layer41_c();
    p8cd_p7n_p8d_block layer41_d();
    p8cd_p7n_head head_c();
    p8cd_p7n_head head_d();

    p8bc_p7n_block_timer #(.TILES(TILES_PER_CONV)) t41_c1 (
        .clk(layer41_c.clk), .rst_n(layer41_c.rst_n), .start(layer41_c.start && layer41_c.layer == 0),
        .busy(layer41_c.busy), .done(layer41_c.done), .out_rd_en(layer41_c.out_rd_en && layer41_c.layer == 0),
        .out_rd_addr(layer41_c.out_rd_addr), .out_rd_lane_sel(layer41_c.out_rd_lane_sel)
    );
    p8bc_p7n_block_timer #(.TILES(TILES_PER_CONV)) t41_c2 (
        .clk(layer41_c.clk), .rst_n(layer41_c.rst_n), .start(layer41_c.start && layer41_c.layer == 1),
        .busy(layer41_c.busy), .done(layer41_c.done), .out_rd_en(layer41_c.out_rd_en && layer41_c.layer == 1),
        .out_rd_addr(layer41_c.out_rd_addr), .out_rd_lane_sel(layer41_c.out_rd_lane_sel)
    );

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
        $display("HANDOFF P8-C/P8-D P7-O %s: %0d live HWC bytes per path", boundary, received);
    endtask

    task automatic run_front;
        string path;
        int fd;
        logic signed [7:0] sample;
        wait (layer1.vectors_ready && layer20.vectors_ready && layer21.vectors_ready &&
              layer30.vectors_ready && layer31.vectors_ready &&
              layer40_c.block40.vectors_ready && layer40_d.block40.vectors_ready &&
              layer41_c.vectors_ready && layer41_d.vectors_ready &&
              head_c.head.vectors_ready && head_d.head.vectors_ready);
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
            layer40_c.timing.starts != 0 || layer40_d.timing.starts != 0)
            $fatal(1, "Invalid layer3.1 -> layer4.0 boundary");
        // As in P7-O, release both drivers after their clocks settle at this edge.
        #1ps;
        for (int i = 0; i < F3; i++) begin
            sample = layer31.get_chain_sample(i);
            layer40_c.block40.accept_chain_sample(i, sample);
            layer40_d.block40.accept_chain_sample(i, sample);
        end
        if (layer40_d.block40.chain_samples != F3) $fatal(1, "Incomplete P8-D path layer4.0 input");
        handoff("layer3.1 -> both layer4.0 blocks", layer40_c.block40.chain_samples, F3);
    endtask

    // Each tail proceeds as soon as its own preceding stage completes.
    initial begin : drive_p8c_tail
        wait (layer40_c.block40.chain_done);
        layer40_c.check_complete();
        for (int i = 0; i < F4; i++)
            layer41_c.accept_chain_sample(i, layer40_c.block40.get_chain_sample(i));
        $display("HANDOFF P8-C P7-O layer4.0 -> layer4.1: %0d live HWC bytes", layer41_c.chain_samples);

        wait (layer41_c.chain_done);
        if (layer41_c.chain_samples != F4 || layer41_c.phase_valid[0] != F4 || layer41_c.phase_valid[1] != F4 ||
            t41_c1.starts != TILES_PER_CONV || t41_c2.starts != TILES_PER_CONV ||
            t41_c1.reads != TILES_PER_CONV*READS_PER_TILE || t41_c2.reads != TILES_PER_CONV*READS_PER_TILE)
            $fatal(1, "P8-C P7-O incomplete layer4.1");
        for (int i = 0; i < F4; i++)
            head_c.head.accept_chain_sample(i, layer41_c.get_chain_sample(i));
        $display("HANDOFF P8-C P7-O layer4.1 -> GAP/FC: %0d live HWC bytes", head_c.head.chain_samples);
    end

    initial begin : drive_p8d_tail
        wait (layer40_d.block40.chain_done);
        layer40_d.check_complete();
        for (int i = 0; i < F4; i++)
            layer41_d.accept_chain_sample(i, layer40_d.block40.get_chain_sample(i));
        $display("HANDOFF P8-D P7-O layer4.0 -> layer4.1: %0d live HWC bytes", layer41_d.chain_samples);

        wait (layer41_d.chain_done);
        for (int i = 0; i < F4; i++)
            head_d.head.accept_chain_sample(i, layer41_d.get_chain_sample(i));
        $display("HANDOFF P8-D P7-O layer4.1 -> GAP/FC: %0d live HWC bytes", head_d.head.chain_samples);
    end

    function automatic longint cycles(input time first_edge, last_edge);
        if (first_edge == 0 || last_edge <= first_edge || (last_edge-first_edge)%CLOCK_PERIOD != 0)
            $fatal(1, "Invalid P7-O 10 ns timing interval %0t -> %0t", first_edge, last_edge);
        return longint'((last_edge-first_edge)/CLOCK_PERIOD);
    endfunction

    task automatic report_interval(input string name, input time c0, c1, d0, d1);
        longint c, d;
        real reduction, speedup;
        c = cycles(c0, c1);
        d = cycles(d0, d1);
        reduction = 100.0 * real'(c-d) / real'(c);
        speedup = real'(c) / real'(d);
        $fdisplay(cycles_file, "%s,%0d,%0d,%0d,%0.6f,%0.6f", name, c, d, c-d, reduction, speedup);
        $display("PERF P8-C/P8-D P7-O %s P8C=%0d P8D=%0d cycles_saved=%0d reduction_pct=%0.4f speedup=%0.6f",
                 name, c, d, c-d, reduction, speedup);
    endtask

    initial begin : compare_networks
        int shared_tiles, c_tiles, d_tiles;
        logic signed [31:0] expected, c, d;
        time c40_start, c40_read, d40_start, d40_read;
        time d_conv1_start, d_conv1_read, d_conv2_start, d_conv2_read;

        scores_file = $fopen("p8cd_p7o_logits.csv", "w");
        cycles_file = $fopen("p8cd_p7o_cycles.csv", "w");
        if (!scores_file || !cycles_file) $fatal(1, "Cannot open P8-C/P8-D P7-O score or timing CSV");
        $fdisplay(scores_file, "class_id,reference_int32,p8c_int32,p8d_int32");
        $fdisplay(cycles_file, "metric,p8c_cycles,p8d_cycles,cycles_saved,reduction_pct,speedup");

        run_front();
        wait (head_c.head.chain_done && head_d.head.chain_done);
        head_c.check_complete();
        head_d.check_complete();

        shared_tiles = stem.stem_tiles + layer1.job + layer20.job + layer21.job + layer30.job + layer31.job;
        c_tiles = shared_tiles + layer40_c.timing.starts + t41_c1.starts + t41_c2.starts;
        d_tiles = shared_tiles + layer40_d.timing.starts
                + layer41_d.block41.conv1.completed_tiles + layer41_d.block41.conv2.completed_tiles;
        if (c_tiles != NETWORK_TILES || d_tiles != NETWORK_TILES || shared_handoffs+2 != NETWORK_HANDOFFS ||
            shared_samples + layer41_c.chain_samples + head_c.head.chain_samples != NETWORK_SAMPLES ||
            shared_samples + layer41_d.chain_samples + head_d.head.chain_samples != NETWORK_SAMPLES)
            $fatal(1, "Incomplete network coverage: P8C tiles=%0d P8D tiles=%0d shared handoffs=%0d shared bytes=%0d",
                   c_tiles, d_tiles, shared_handoffs, shared_samples);

        for (int id = 0; id < CLASSES; id++) begin
            expected = head_c.head.logits_ref[id]; // Independent full-image integer reference, frame 0.
            c = head_c.head.get_chain_logit(id);
            d = head_d.head.get_chain_logit(id);
            if ($isunknown({expected,c,d}) || c !== expected || d !== expected)
                $fatal(1, "P7-O class %0d reference=%0d P8C=%0d P8D=%0d", id, expected, c, d);
            $fdisplay(scores_file, "%0d,%0d,%0d,%0d", id, expected, c, d);
        end
        for (int rank = 0; rank < 5; rank++) begin
            if ($isunknown(head_c.head.top5_ref[rank]) ||
                head_c.head.best_class[rank] !== int'(head_c.head.top5_ref[rank]) ||
                head_d.head.best_class[rank] !== head_c.head.best_class[rank] ||
                head_d.head.best_score[rank] !== head_c.head.best_score[rank])
                $fatal(1, "P8-C/P8-D P7-O Top-5 mismatch at rank %0d", rank+1);
            $display("TOP%0d P8-C/P8-D P7-O class=%0d logit=%0d", rank+1,
                     head_c.head.best_class[rank], head_c.head.best_score[rank]);
        end

        c40_start = layer40_c.timing.first_start;
        c40_read  = layer40_c.timing.last_read;
        d40_start = layer40_d.timing.first_start;
        d40_read  = layer40_d.timing.last_read;
        if (c40_start != d40_start || c40_read != d40_read)
            $fatal(1, "Identical P8-C layer4.0 blocks differ in timing: %0t/%0t vs %0t/%0t",
                   c40_start, c40_read, d40_start, d40_read);
        d_conv1_start = layer41_d.block41.conv1.first_start_edge;
        d_conv1_read  = layer41_d.block41.conv1.last_readback_edge;
        d_conv2_start = layer41_d.block41.conv2.first_start_edge;
        d_conv2_read  = layer41_d.block41.conv2.last_readback_edge;

        report_interval("stem_start_to_layer4_0_start", first_stem_start, c40_start, first_stem_start, d40_start);
        report_interval("layer4_0_start_to_last_read", c40_start, c40_read, d40_start, d40_read);
        report_interval("layer4_0_last_read_to_layer4_1_start",
                        c40_read, t41_c1.first_start, d40_read, d_conv1_start);
        report_interval("layer4_1_conv1_start_to_last_read",
                        t41_c1.first_start, t41_c1.last_read, d_conv1_start, d_conv1_read);
        report_interval("layer4_1_conv1_last_read_to_conv2_start",
                        t41_c1.last_read, t41_c2.first_start, d_conv1_read, d_conv2_start);
        report_interval("layer4_1_conv2_start_to_last_read",
                        t41_c2.first_start, t41_c2.last_read, d_conv2_start, d_conv2_read);
        report_interval("layer4_1_start_to_last_read",
                        t41_c1.first_start, t41_c2.last_read, d_conv1_start, d_conv2_read);
        report_interval("layer4_1_last_read_to_head_start",
                        t41_c2.last_read, head_c.first_start, d_conv2_read, head_d.first_start);
        report_interval("head_start_to_last_gap_write",
                        head_c.first_start, head_c.last_gap_write, head_d.first_start, head_d.last_gap_write);
        report_interval("last_gap_write_to_last_logit",
                        head_c.last_gap_write, head_c.last_logit, head_d.last_gap_write, head_d.last_logit);
        report_interval("head_start_to_last_logit",
                        head_c.first_start, head_c.last_logit, head_d.first_start, head_d.last_logit);
        report_interval("layer4_0_start_to_last_logit", c40_start, head_c.last_logit, d40_start, head_d.last_logit);
        report_interval("stem_start_to_last_logit", first_stem_start, head_c.last_logit, first_stem_start, head_d.last_logit);

        $fclose(scores_file);
        $fclose(cycles_file);
        $display("PASS: P8-C/P8-D P7-O full network: %0d convolution tiles, %0d live HWC handoffs (%0d bytes) per path, 1000/1000 signed INT32 logits and Top-5 match",
                 NETWORK_TILES, NETWORK_HANDOFFS, NETWORK_SAMPLES);
        $finish;
    end

    initial begin
        #(64'd8000000000); // P7-O's 8 s simulated-time limit.
        $fatal(1, "P8-C/P8-D P7-O timeout: Stem starts=%0d shared handoffs=%0d layer4.0 starts=%0d/%0d logit groups=%0d/%0d",
               stem_starts, shared_handoffs, layer40_c.timing.starts, layer40_d.timing.starts,
               head_c.groups_accepted, head_d.groups_accepted);
    end
endmodule
