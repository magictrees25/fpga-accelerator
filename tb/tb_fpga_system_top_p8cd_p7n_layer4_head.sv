`timescale 1ns / 1ps

// Adapter for the verified P8-D block driver. The only P8-D instance in this
// regression uses live layer4.0 bytes as both conv1 input and identity shortcut.
module p8cd_p7n_p8d_block;
    import p8d_layer41_block_fixture::*;

    logic clk = 0, rst_n = 0;
    always #(CLOCK_PERIOD/2) clk = ~clk;
    p8d_layer41_block_path #(.REUSE4_CONV1(1)) block41 (.clk(clk), .rst_n(rst_n));

    int chain_samples = 0, valid_reads = 0, tail_reads = 0;
    bit vectors_ready = 0, chain_done = 0;
    bit captured [0:PLANE-1];
    logic signed [7:0] final_hwc [0:PLANE-1];

    task automatic accept_chain_sample(input int index, input logic signed [7:0] sample);
        if (!vectors_ready || rst_n || index < 0 || index >= PLANE || index != chain_samples)
            $fatal(1, "P8-D P7-N unexpected layer4.0 handoff index=%0d received=%0d", index, chain_samples);
        if ($isunknown(sample) || sample !== input_q[index])
            $fatal(1, "P8-D P7-N actual layer4.0 differs from reference at HWC index %0d", index);
        // Fill the driver's input buffer from the upstream readback. The independent
        // prefix, accumulator, and output reference arrays retain the P7-N fixtures.
        input_q[index] = sample;
        chain_samples++;
    endtask

    function automatic logic signed [7:0] get_chain_sample(input int index);
        if (!chain_done || index < 0 || index >= PLANE)
            $fatal(1, "P8-D P7-N layer4.1 DUT readback unavailable at HWC index %0d", index);
        if (!captured[index])
            $fatal(1, "P8-D P7-N missing layer4.1 DUT readback at HWC index %0d", index);
        return final_hwc[index];
    endfunction

    always @(posedge clk) begin : capture_conv2
        tile_t tile_info;
        int m, lane, idx;
        if (rst_n && block41.conv2.out_rd_en) begin
            if ($isunknown({block41.conv2.out_rd_addr, block41.conv2.out_rd_lane_sel}) ||
                block41.conv2.out_rd_addr >= POSITIONS || chain_done)
                $fatal(1, "P8-D P7-N invalid conv2 read address or extra readback");
            tile_info = block41.conv2.active_tile;
            m = int'(block41.conv2.out_rd_addr);
            lane = int'(block41.conv2.out_rd_lane_sel);

            // The output BRAM and lane registers update on the accepting edge.
            #1;
            if (block41.conv2.out_rd_valid !== 1'b1 || block41.conv2.out_rd_lane_valid !== 1'b1 ||
                $isunknown(block41.conv2.out_rd_data))
                $fatal(1, "P8-D P7-N missing conv2 synchronous response M=%0d lane=%0d", m, lane);
            if (valid_m(tile_info, m)) begin
                idx = output_idx(tile_info, m, lane);
                if (captured[idx])
                    $fatal(1, "P8-D P7-N duplicate layer4.1 HWC readback at index %0d", idx);
                final_hwc[idx] = block41.conv2.out_rd_data[7:0];
                captured[idx] = 1;
                valid_reads++;
            end else tail_reads++;
        end
    end

    initial begin : run_chain
        string data_dir;
        block_timing_t timing;
        if (!$value$plusargs("P7N_LAYER41_DATA_DIR=%s", data_dir))
            data_dir = "reference/p7n_layer4_head/layer4_1";
        load_vectors(data_dir);
        vectors_ready = 1;
        wait (chain_samples == PLANE);
        repeat (4) @(negedge clk);
        rst_n = 1;
        block41.run_block(timing);
        if (valid_reads != PLANE || tail_reads != SYNC_READS-PLANE ||
            block41.conv1.completed_tiles + block41.conv2.completed_tiles != BLOCK_TILES ||
            timing.block_elapsed == 0)
            $fatal(1, "P8-D P7-N incomplete block valid=%0d tail=%0d", valid_reads, tail_reads);
        chain_done = 1;
    end
endmodule


module p8cd_p7n_head;
    localparam int CHANNELS = 512, CLASSES = 1000, LANES = 8, GROUPS = CLASSES/LANES;
    tb_fpga_system_top_p7i_classification_head #(.CHAIN_MODE(1)) head();
    time first_start = 0, last_gap_write = 0, last_logit = 0;
    int groups_accepted = 0;

    always @(posedge head.clk) if (head.rst_n) begin
        if (head.start) begin
            if (head.busy !== 1'b0 || head.done !== 1'b0 || first_start != 0)
                $fatal(1, "%m invalid classification head start");
            first_start = $time;
        end
        if (head.dut.gap_write && head.dut.gap_channel_q == 9'(CHANNELS-1)) begin
            if (last_gap_write != 0 || first_start == 0)
                $fatal(1, "%m invalid final GAP write");
            last_gap_write = $time;
        end
        if (head.logits_valid && head.logits_ready) begin
            if (last_gap_write == 0 || groups_accepted >= GROUPS ||
                head.logits_class_base !== 10'(groups_accepted*LANES))
                $fatal(1, "%m incorrect class base %0d for group %0d", head.logits_class_base, groups_accepted);
            groups_accepted++;
            if (groups_accepted == GROUPS) last_logit = $time;
        end
    end

    task automatic check_complete;
        if (!head.chain_done || head.chain_samples != 49*CHANNELS || head.done_count != 1 ||
            head.pool_count != CHANNELS || head.logits_checked != CLASSES || groups_accepted != GROUPS)
            $fatal(1, "%m incomplete GAP/FC");
    endtask
endmodule


module tb_fpga_system_top_p8cd_p7n_layer4_head;
    localparam int INPUTS = 14*14*256, FMAP = 7*7*512, CLASSES = 1000;
    localparam int TILES_PER_CONV = 256, READS_PER_TILE = 16*8;
    localparam time CLOCK_PERIOD = 10ns;
    localparam string LOGITS_CSV = "p8cd_p7n_logits.csv", CYCLES_CSV = "p8cd_p7n_cycles.csv";

    tb_fpga_system_top_p8c_layer4_0_block #(.CHAIN_MODE(1)) layer40();
    tb_fpga_system_top_p7h_layer4_1_block #(.CHAIN_MODE(1)) layer41_c();
    p8cd_p7n_p8d_block layer41_d();
    p8cd_p7n_head head_c();
    p8cd_p7n_head head_d();

    p8bc_p7n_block_timer #(.TILES(3*TILES_PER_CONV)) t40 (
        .clk(layer40.clk), .rst_n(layer40.rst_n), .start(layer40.start),
        .busy(layer40.busy), .done(layer40.done), .out_rd_en(layer40.out_rd_en),
        .out_rd_addr(layer40.out_rd_addr), .out_rd_lane_sel(layer40.out_rd_lane_sel)
    );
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

    task automatic replay_capture;
        string path, tag;
        int fd, fields, h, w, c, samples;
        logic [31:0] word;
        if (!$value$plusargs("P7M_LAYER3_CAPTURE=%s", path))
            path = "fpga_ai_accelerator/p7m_layer3_1_dut.txt";
        fd = $fopen(path, "r");
        if (!fd) $fatal(1, "Cannot open P7-M layer3.1 capture %s", path);
        fields = $fscanf(fd, "%s %d %d %d", tag, h, w, c);
        if (fields != 4 || tag != "P7M_LAYER3_1_DUT_HWC" || h != 14 || w != 14 || c != 256)
            $fatal(1, "Invalid P7-M header in %s", path);
        for (int i = 0; i < INPUTS; i++) begin
            fields = $fscanf(fd, "%h", word);
            if (fields != 1 || $isunknown(word) || word > 127)
                $fatal(1, "Invalid P7-M capture at HWC index %0d in %s", i, path);
            layer40.accept_chain_sample(i, $signed(word[7:0]));
        end
        fields = $fscanf(fd, "%s %d", tag, samples);
        if (fields != 2 || tag != "END_P7M_DUT" || samples != INPUTS)
            $fatal(1, "Invalid P7-M footer in %s", path);
        if ($fscanf(fd, "%s", tag) == 1) $fatal(1, "Trailing P7-M data in %s", path);
        $fclose(fd);
        $display("INPUT P8-C/P8-D P7-N: %0d layer3.1 DUT bytes from %s", INPUTS, path);
    endtask

    // Each path can hand off to its head as soon as its own block completes.
    initial begin : drive_common_block
        logic signed [7:0] sample;
        wait (layer40.vectors_ready && layer41_c.vectors_ready && layer41_d.vectors_ready &&
              head_c.head.vectors_ready && head_d.head.vectors_ready);
        replay_capture();
        wait (layer40.chain_done);
        if (layer40.chain_samples != INPUTS || t40.starts != 3*TILES_PER_CONV ||
            t40.reads != 3*TILES_PER_CONV*READS_PER_TILE)
            $fatal(1, "P8-C/P8-D P7-N incomplete shared layer4.0");
        for (int i = 0; i < FMAP; i++) begin
            sample = layer40.get_chain_sample(i);
            layer41_c.accept_chain_sample(i, sample);
            layer41_d.accept_chain_sample(i, sample);
        end
        $display("HANDOFF P8-C/P8-D P7-N shared layer4.0 -> both layer4.1 paths: %0d live HWC bytes each", FMAP);
    end

    initial begin : drive_p8c_head
        wait (layer41_c.chain_done);
        if (layer41_c.chain_samples != FMAP || layer41_c.phase_valid[0] != FMAP || layer41_c.phase_valid[1] != FMAP ||
            t41_c1.starts != TILES_PER_CONV || t41_c2.starts != TILES_PER_CONV ||
            t41_c1.reads != TILES_PER_CONV*READS_PER_TILE || t41_c2.reads != TILES_PER_CONV*READS_PER_TILE)
            $fatal(1, "P8-C P7-N incomplete layer4.1");
        for (int i = 0; i < FMAP; i++)
            head_c.head.accept_chain_sample(i, layer41_c.get_chain_sample(i));
        $display("HANDOFF P8-C P7-N layer4.1 -> GAP/FC: %0d live HWC bytes", head_c.head.chain_samples);
    end

    initial begin : drive_p8d_head
        wait (layer41_d.chain_done);
        for (int i = 0; i < FMAP; i++)
            head_d.head.accept_chain_sample(i, layer41_d.get_chain_sample(i));
        $display("HANDOFF P8-D P7-N layer4.1 -> GAP/FC: %0d live HWC bytes", head_d.head.chain_samples);
    end

    function automatic longint cycles(input time first_edge, last_edge);
        if (first_edge == 0 || last_edge <= first_edge || (last_edge-first_edge)%CLOCK_PERIOD != 0)
            $fatal(1, "Invalid P7-N 10 ns interval %0t -> %0t", first_edge, last_edge);
        return longint'((last_edge-first_edge)/CLOCK_PERIOD);
    endfunction

    task automatic metric(input int fd, input string name, input time c0, c1, d0, d1);
        longint c, d;
        c = cycles(c0, c1);
        d = cycles(d0, d1);
        $fdisplay(fd, "%s,%0d,%0d,%0d,%0.6f", name, c, d, c-d, 100.0*(c-d)/c);
        $display("PERF P8-C/P8-D P7-N %s P8C=%0d P8D=%0d cycles_saved=%0d", name, c, d, c-d);
    endtask

    initial begin : compare_paths
        int logits_fd, cycles_fd;
        logic signed [31:0] expected, c, d;
        time d_conv1_start, d_conv1_read, d_conv2_start, d_conv2_read;
        logits_fd = $fopen(LOGITS_CSV, "w");
        cycles_fd = $fopen(CYCLES_CSV, "w");
        if (!logits_fd || !cycles_fd) $fatal(1, "Cannot open P8-C/P8-D P7-N regression outputs");
        $fdisplay(logits_fd, "class_id,reference_int32,p8c_int32,p8d_int32");
        $fdisplay(cycles_fd, "metric,p8c_cycles,p8d_cycles,cycles_saved,reduction_pct");

        wait (head_c.head.chain_done && head_d.head.chain_done);
        head_c.check_complete();
        head_d.check_complete();
        for (int id = 0; id < CLASSES; id++) begin
            expected = head_c.head.logits_ref[id]; // Frame 0 of the independent P7-N head reference.
            c = head_c.head.get_chain_logit(id);
            d = head_d.head.get_chain_logit(id);
            if ($isunknown({expected,c,d}) || c !== expected || d !== expected)
                $fatal(1, "Class %0d reference=%0d P8C=%0d P8D=%0d", id, expected, c, d);
            $fdisplay(logits_fd, "%0d,%0d,%0d,%0d", id, expected, c, d);
        end
        for (int rank = 0; rank < 5; rank++) begin
            if ($isunknown(head_c.head.top5_ref[rank]) ||
                head_c.head.best_class[rank] !== int'(head_c.head.top5_ref[rank]) ||
                head_d.head.best_class[rank] !== head_c.head.best_class[rank] ||
                head_d.head.best_score[rank] !== head_c.head.best_score[rank])
                $fatal(1, "P8-C/P8-D Top-5 mismatch at rank %0d", rank+1);
            $display("TOP%0d P8-C/P8-D class=%0d logit=%0d", rank+1,
                     head_c.head.best_class[rank], head_c.head.best_score[rank]);
        end

        d_conv1_start = layer41_d.block41.conv1.first_start_edge;
        d_conv1_read  = layer41_d.block41.conv1.last_readback_edge;
        d_conv2_start = layer41_d.block41.conv2.first_start_edge;
        d_conv2_read  = layer41_d.block41.conv2.last_readback_edge;
        metric(cycles_fd, "layer4_0_start_to_last_read", t40.first_start, t40.last_read, t40.first_start, t40.last_read);
        metric(cycles_fd, "layer4_0_last_read_to_layer4_1_start",
               t40.last_read, t41_c1.first_start, t40.last_read, d_conv1_start);
        metric(cycles_fd, "layer4_1_conv1_start_to_last_read",
               t41_c1.first_start, t41_c1.last_read, d_conv1_start, d_conv1_read);
        metric(cycles_fd, "layer4_1_conv1_last_read_to_conv2_start",
               t41_c1.last_read, t41_c2.first_start, d_conv1_read, d_conv2_start);
        metric(cycles_fd, "layer4_1_conv2_start_to_last_read",
               t41_c2.first_start, t41_c2.last_read, d_conv2_start, d_conv2_read);
        metric(cycles_fd, "layer4_1_start_to_last_read",
               t41_c1.first_start, t41_c2.last_read, d_conv1_start, d_conv2_read);
        metric(cycles_fd, "layer4_1_last_read_to_head_start",
               t41_c2.last_read, head_c.first_start, d_conv2_read, head_d.first_start);
        metric(cycles_fd, "head_start_to_last_gap_write",
               head_c.first_start, head_c.last_gap_write, head_d.first_start, head_d.last_gap_write);
        metric(cycles_fd, "last_gap_write_to_last_logit",
               head_c.last_gap_write, head_c.last_logit, head_d.last_gap_write, head_d.last_logit);
        metric(cycles_fd, "head_start_to_last_logit",
               head_c.first_start, head_c.last_logit, head_d.first_start, head_d.last_logit);
        metric(cycles_fd, "layer4_0_start_to_last_logit",
               t40.first_start, head_c.last_logit, t40.first_start, head_d.last_logit);
        $fclose(logits_fd);
        $fclose(cycles_fd);
        $display("PASS: P8-C/P8-D P7-N layer4.0 -> layer4.1 -> GAP/FC: 1000/1000 signed INT32 logits and Top-5 match");
        $finish;
    end

    initial begin
        #(64'd2500000000); // 250 million 10 ns clocks.
        $fatal(1, "P8-C/P8-D P7-N timeout: layer4.0 starts=%0d layer4.1 C starts=%0d/%0d D tiles=%0d/%0d logit groups=%0d/%0d",
               t40.starts, t41_c1.starts, t41_c2.starts, layer41_d.block41.conv1.completed_tiles,
               layer41_d.block41.conv2.completed_tiles, head_c.groups_accepted, head_d.groups_accepted);
    end
endmodule
