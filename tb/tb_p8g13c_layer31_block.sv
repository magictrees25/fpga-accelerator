`timescale 1ns / 1ps

// The two sweeps run sequentially. Each owns its conv1 and conv2 drivers,
// output buffers and coverage. The only writer of the conv2 input plane is
// the active sweep, using its own checked conv1 read responses.
module p8g13c_layer31_block_case #(
    parameter bit SKIP = 0,
    parameter int EXPECTED_NONZERO_SKIP = 22182,
    parameter int EXPECTED_SHORTCUT_CHANGES = 13728
) (
    input logic clk, run_block,
    input int perf1, segments1, groups1, reads1, cycles1,
    input int perf2, segments2, groups2, reads2, cycles2, post2,
    input int handoff_csv, block_csv,
    output logic finished
);
    import p8g13a_conv2_fixture::*;
    localparam string VARIANT = SKIP ? "reuse_2x2_full_skip" : "reuse_2x2";
    localparam int GRID = (SIDE+TILE-1)/TILE, OC_GROUPS = CHANNELS/LANES;
    localparam int TILES = GRID*GRID*OC_GROUPS;
    localparam int HANDOFF_CYCLES = 25;

    int origin_y, origin_x, oc_base;
    logic [255:0] tail_lanes;
    logic [1:0] launch = '0;
    wire [1:0] completed;
    logic signed [7:0] mid_actual[0:PLANE-1], final_actual[0:PLANE-1];
    bit mid_seen[0:PLANE-1], final_seen[0:PLANE-1], input_seen[0:PLANE-1];
    bit mid_ready = 0;
    int mid_count = 0, final_count = 0, input_count = 0;
    int layer_sum[0:1], layer_span[0:1];

    p8g11_layer31_tile_case #(
        .SKIP_EMPTY_GROUP(SKIP), .SKIP_EMPTY_COMPUTE(SKIP), .SKIP_EMPTY_OUTPUT(SKIP)
    ) conv1 (
        .clk(clk), .launch(launch[0]), .completed(completed[0]),
        .origin_y(origin_y), .origin_x(origin_x), .oc_base(oc_base), .tail_lanes(tail_lanes),
        .perf_csv(perf1), .segment_csv(segments1), .group_csv(groups1), .readback_csv(reads1)
    );
    p8g13b_layer31_conv2_tile_case #(
        .SKIP_EMPTY_GROUP(SKIP), .SKIP_EMPTY_COMPUTE(SKIP), .SKIP_EMPTY_OUTPUT(SKIP)
    ) conv2 (
        .clk(clk), .launch(launch[1]), .completed(completed[1]),
        .origin_y(origin_y), .origin_x(origin_x), .oc_base(oc_base), .tail_lanes(tail_lanes),
        .perf_csv(perf2), .segment_csv(segments2), .group_csv(groups2), .readback_csv(reads2),
        .post_csv(post2)
    );

    // Check the accepted start, not the host launch pulse. The conv1 driver
    // asserts completed only after the final response has been checked and drained.
    always @(posedge clk) begin : check_handoff
        if (conv2.start && conv2.tile_id == 0) begin
            if (!mid_ready || conv1.tile_id != TILES || conv1.out_rd_valid || conv1.out_rd_lane_valid ||
                $time != conv1.previous_last_read + HANDOFF_CYCLES*CLOCK_PERIOD)
                $fatal(1, "P8-G13c %s invalid handoff last_read=%0d start=%0d", VARIANT,
                       conv1.previous_last_read, $time);
        end
    end

    // Reconstruct HWC from the actual 4x4x64 activation write, including halo
    // pixels. Check every transfer and record the first use of each real byte.
    always @(posedge clk) begin : observe_conv2_input
        int addr, g, y, x, channel, hwc;
        if (conv2.fmap_wr_en) begin
            if (!mid_ready || $isunknown({conv2.fmap_wr_addr, conv2.fmap_wr_data,
                                          conv2.actual_group, conv2.load_c_tile}))
                $fatal(1, "P8-G13c %s invalid conv2 activation transfer", VARIANT);
            addr = int'(conv2.fmap_wr_addr);
            g = int'(conv2.actual_group);
            y = origin_y + 2*(g/2) + addr/(4*CHUNK_C) - 1;
            x = origin_x + 2*(g%2) + (addr/CHUNK_C)%4 - 1;
            channel = int'(conv2.load_c_tile)*CHUNK_C + addr%CHUNK_C;
            if (y >= 0 && y < SIDE && x >= 0 && x < SIDE) begin
                hwc = (y*SIDE+x)*CHANNELS + channel;
                if (!mid_seen[hwc] || conv2.fmap_wr_data !== mid_actual[hwc])
                    $fatal(1, "P8-G13c %s conv2 input mismatch HWC=%0d got=%0d expected=%0d",
                           VARIANT, hwc, $signed(conv2.fmap_wr_data), mid_actual[hwc]);
                if (!input_seen[hwc]) begin
                    input_seen[hwc] = 1;
                    input_count++;
                    $fdisplay(handoff_csv, "%s,%0d,%0d,%0d,%0d",
                              VARIANT, hwc, mid_actual[hwc], $signed(conv2.fmap_wr_data), conv2.tile_id);
                end
            end else if (conv2.fmap_wr_data !== 8'd0)
                $fatal(1, "P8-G13c %s nonzero padding y=%0d x=%0d", VARIANT, y, x);
        end
    end

    task automatic collect_tile(input int layer, input tile_t point, input logic [15:0] mask);
        int hwc, index;
        logic signed [31:0] actual;
        for (int m=0; m<POSITIONS; m++) begin
            if (mask[m] !== valid_m(point,m))
                $fatal(1, "P8-G13c %s wrong mask layer=%0d m=%0d", VARIANT, layer+1, m);
            if (mask[m]) begin
                for (int lane=0; lane<LANES; lane++) begin
                    index = m*LANES+lane;
                    hwc = output_idx(point,m,lane);
                    actual = layer == 0 ? conv1.readback[index] : conv2.readback[index];
                    if ($isunknown(actual) || actual !== golden[layer*PLANE+hwc] ||
                        actual < -128 || actual > 127)
                        $fatal(1, "P8-G13c %s layer=%0d HWC=%0d got=%0d expected=%0d",
                               VARIANT, layer+1, hwc, actual, golden[layer*PLANE+hwc]);
                    if (layer == 0) begin
                        if (mid_seen[hwc]) $fatal(1, "P8-G13c duplicate M at HWC=%0d", hwc);
                        mid_seen[hwc] = 1;
                        mid_count++;
                        mid_actual[hwc] = actual[7:0];
                        input_q[hwc] = actual[7:0];
                    end else begin
                        if (final_seen[hwc]) $fatal(1, "P8-G13c duplicate Y at HWC=%0d", hwc);
                        final_seen[hwc] = 1;
                        final_count++;
                        final_actual[hwc] = actual[7:0];
                    end
                end
            end
        end
    endtask

    task automatic sweep(input int layer);
        int valid_count, tail_count, read_cycles, gaps, stale_words, stale_hits;
        int releases, tiles, last_cycle, gap, tile_cycles;
        int nonzero_skip, shortcut_changes, skip_preloads;
        logic [15:0] mask;
        tile_t point;
        valid_count = 0;
        tail_count = 0;
        gaps = 0;
        read_cycles = 0;
        stale_words = 0;
        stale_hits = 0;
        nonzero_skip = 0;
        shortcut_changes = 0;
        skip_preloads = 0;
        layer_sum[layer] = 0;
        layer_span[layer] = 0;
        $display("P8-G13c %s conv%0d start tiles=%0d", VARIANT, layer+1, TILES);
        for (int id=0; id<TILES; id++) begin
            origin_y = (id/(GRID*OC_GROUPS))*TILE;
            origin_x = ((id/OC_GROUPS)%GRID)*TILE;
            oc_base = (id%OC_GROUPS)*LANES;
            point = {origin_y,origin_x,oc_base};
            for (int lane=0; lane<LANES; lane++) begin
                if ($isunknown(tail_post[layer*CHANNELS+oc_base+lane]))
                    $fatal(1, "P8-G13c unknown tail layer=%0d channel=%0d", layer+1, oc_base+lane);
                tail_lanes[lane*32 +: 32] = tail_post[layer*CHANNELS+oc_base+lane];
            end
            @(posedge clk); launch[layer] = 1;
            @(posedge clk); launch[layer] = 0;
            if (layer == 0) @(posedge completed[0]);
            else @(posedge completed[1]);
            #1;
            if (layer == 0) begin
                mask = conv1.expected_mask;
                tile_cycles = conv1.stats.start_to_done;
                last_cycle = conv1.last_readback_cycle;
                gap = conv1.gap_cycles;
                releases = conv1.reset_releases;
                tiles = conv1.tile_id;
                stale_words += $countones(conv1.stale_word_mask);
                stale_hits += conv1.stale_hits;
                valid_count += conv1.stats.valid_reads;
                tail_count += conv1.stats.tail_reads;
                read_cycles += conv1.start_to_last_read - tile_cycles;
            end else begin
                mask = conv2.expected_mask;
                tile_cycles = conv2.stats.start_to_done;
                last_cycle = conv2.last_readback_cycle;
                gap = conv2.gap_cycles;
                releases = conv2.reset_releases;
                tiles = conv2.tile_id;
                stale_words += $countones(conv2.stale_word_mask);
                stale_hits += conv2.stale_hits;
                valid_count += conv2.stats.valid_reads;
                tail_count += conv2.stats.tail_reads;
                read_cycles += conv2.start_to_last_read - tile_cycles;
                nonzero_skip += conv2.nonzero_skip;
                shortcut_changes += conv2.shortcut_changes;
                skip_preloads += conv2.skips;
            end
            if (releases != 1 || tiles != id+1 || last_cycle <= layer_span[layer])
                $fatal(1, "P8-G13c %s bad sweep state layer=%0d Tile=%0d", VARIANT, layer+1, id);
            gaps += gap;
            layer_sum[layer] += tile_cycles;
            layer_span[layer] = last_cycle;
            collect_tile(layer,point,mask);
            if ((id+1)%OC_GROUPS == 0)
                $display("P8-G13c %s conv%0d tiles=%0d/%0d origin=(%0d,%0d) span=%0d",
                         VARIANT, layer+1, id+1, TILES, origin_y, origin_x, last_cycle);
        end
        if (valid_count != PLANE || tail_count != (SKIP ? 0 : TILES*POSITIONS*LANES-PLANE) ||
            stale_words != (SKIP ? 32 : 0) || stale_hits != 0 ||
            read_cycles != valid_count+tail_count+TILES || gaps != (TILES-1)*21 ||
            layer_span[layer] != layer_sum[layer]+read_cycles+gaps)
            $fatal(1, "P8-G13c %s invalid layer totals conv%0d", VARIANT, layer+1);
        if (layer == 0) begin
            if (mid_count != PLANE || conv1.out_rd_valid || conv1.out_rd_lane_valid)
                $fatal(1, "P8-G13c %s incomplete conv1 readback", VARIANT);
            $fdisplay(cycles1, "%s,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                      VARIANT, tiles, releases, valid_count, tail_count, stale_words,
                      stale_hits, layer_sum[layer], read_cycles, gaps, layer_span[layer]);
            $fflush(cycles1);
        end else begin
            if (final_count != PLANE || input_count != PLANE ||
                nonzero_skip != EXPECTED_NONZERO_SKIP || shortcut_changes != EXPECTED_SHORTCUT_CHANGES ||
                skip_preloads != TILES*POSITIONS)
                $fatal(1, "P8-G13c %s incomplete conv2 input, output or residual coverage", VARIANT);
            $fdisplay(cycles2, "%s,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                      VARIANT, tiles, releases, valid_count, tail_count, stale_words, stale_hits,
                      layer_sum[layer], read_cycles, gaps, layer_span[layer],
                      nonzero_skip, shortcut_changes, skip_preloads);
            $fflush(cycles2);
            $fflush(handoff_csv);
        end
        $display("P8-G13c %s conv%0d measured tiles=%0d resets=%0d valid=%0d tail=%0d sum=%0d span=%0d",
                 VARIANT, layer+1, tiles, releases, valid_count, tail_count, layer_sum[layer], layer_span[layer]);
    endtask

    initial begin : block_run
        int handoff, span;
        finished = 0;
        wait (run_block);
        // Unpacked bit arrays start clear. Only collect_tile can fill this pair's input slots.
        for (int i=0; i<PLANE; i++) input_q[i] = 'x;
        sweep(0);
        mid_ready = 1;
        sweep(1);
        handoff = int'((conv2.first_start-conv1.previous_last_read)/CLOCK_PERIOD);
        span = int'((conv2.previous_last_read-conv1.first_start)/CLOCK_PERIOD);
        if (handoff != HANDOFF_CYCLES || span != layer_span[0]+handoff+layer_span[1] ||
            conv1.previous_last_read != conv1.first_start + layer_span[0]*CLOCK_PERIOD ||
            conv2.previous_last_read != conv2.first_start + layer_span[1]*CLOCK_PERIOD)
            $fatal(1, "P8-G13c %s invalid block timing handoff=%0d span=%0d", VARIANT, handoff, span);
        $fdisplay(block_csv, "%s,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                  VARIANT, conv1.tile_id, conv2.tile_id, conv1.first_start, conv1.previous_last_read,
                  conv2.first_start, conv2.previous_last_read, layer_span[0], layer_span[1], handoff,
                  layer_sum[0]+layer_sum[1], span, mid_count, input_count, final_count);
        $fflush(block_csv);
        $display("P8-G13c %s block handoff=%0d mid=%0d conv2_input=%0d final=%0d sum=%0d span=%0d",
                 VARIANT, handoff, mid_count, input_count, final_count,
                 layer_sum[0]+layer_sum[1], span);
        finished = 1;
    end
endmodule

// P7-F supplies X, weights, quantization parameters and independent references.
// The conv2 input plane is filled exclusively by the active conv1 sweep.
module tb_p8g13c_layer31_block;
    import p8g13a_conv2_fixture::*;
    logic clk = 0;
    always #(CLOCK_PERIOD/2) clk = ~clk;

    logic [1:0] run_block = '0;
    wire [1:0] finished;
    int perf1, segments1, groups1, reads1, cycles1;
    int perf2, segments2, groups2, reads2, cycles2, post2;
    int handoff_csv, block_csv;
    logic signed [31:0] tail_values[0:2*CHANNELS-1];

    p8g13c_layer31_block_case #(.SKIP(0)) bb (
        .clk(clk), .run_block(run_block[0]), .finished(finished[0]),
        .perf1(perf1), .segments1(segments1), .groups1(groups1), .reads1(reads1), .cycles1(cycles1),
        .perf2(perf2), .segments2(segments2), .groups2(groups2), .reads2(reads2), .cycles2(cycles2),
        .post2(post2), .handoff_csv(handoff_csv), .block_csv(block_csv)
    );
    p8g13c_layer31_block_case #(.SKIP(1)) ee (
        .clk(clk), .run_block(run_block[1]), .finished(finished[1]),
        .perf1(perf1), .segments1(segments1), .groups1(groups1), .reads1(reads1), .cycles1(cycles1),
        .perf2(perf2), .segments2(segments2), .groups2(groups2), .reads2(reads2), .cycles2(cycles2),
        .post2(post2), .handoff_csv(handoff_csv), .block_csv(block_csv)
    );

    initial begin
        #(4*512*60_000*CLOCK_PERIOD);
        $fatal(1, "P8-G13c block watchdog expired");
    end

    function automatic int open_csv(input string dir, name, header);
        int fd;
        fd = $fopen({dir, "/p8g13c_", name, ".csv"}, "w");
        if (!fd) $fatal(1, "P8-G13c cannot create %s in %s", name, dir);
        $fdisplay(fd, "%s", header);
        return fd;
    endfunction

    initial begin : compare_blocks
        string dir, results;
        if (!$value$plusargs("P7F_LAYER31_DATA_DIR=%s", dir) ||
            !$value$plusargs("P8G13C_RESULT_DIR=%s", results))
            $fatal(1, "P8-G13c requires P7F_LAYER31_DATA_DIR and P8G13C_RESULT_DIR");
        $display("P8-G13c layer3.1 B/B=000/000 E/E=111/111 vectors=%s results=%s", dir, results);
        $display("P8-G13c live conv1 readback -> conv2, identity shortcut=P7-F input.mem");
        // Both drivers use the same P7-F parameters. Only X is used as a shortcut.
        p8f_layer31_fixture::load_vectors(dir);
        for (int i=0; i<PLANE; i++) shortcut_q[i] = p8f_layer31_fixture::input_q[i];
        for (int i=0; i<2*WEIGHTS; i++) weights[i] = p8f_layer31_fixture::weights[i];
        for (int i=0; i<2*CHANNELS; i++) begin
            biases[i] = p8f_layer31_fixture::biases[i];
            multipliers[i] = p8f_layer31_fixture::multipliers[i];
        end
        for (int i=0; i<2*(CHUNKS-1)*PLANE; i++) prefixes[i] = p8f_layer31_fixture::prefixes[i];
        for (int i=0; i<2*PLANE; i++) begin
            accum[i] = p8f_layer31_fixture::accum[i];
            golden[i] = p8f_layer31_fixture::golden[i];
        end
        $readmemh(fixture_file(dir,"tail"), tail_values);
        for (int i=0; i<2*CHANNELS; i++) tail_post[i] = tail_values[i];
        perf1 = open_csv(results, "conv1_tile_perf",
                       "variant,conv,origin_y,origin_x,oc_base,pipelined_post,start_to_done,load_acks,act_loads,weight_loads,weight_writes64,activation_writes8,pad_write8,pair_req,pair_FEED,pad_feed8,prefix_int32,final_int32,post_values,sync_int8_reads,errors,empty_acks,load_cycles,start_k_cycles,wait_k_cycles,send_post_cycles,wait_post_cycles,valid_reads,tail_reads,logical_masked_nonzero8,skipped_loads,zeroed_feed_pairs,skip_load_en,skip_compute_en,bypass_groups,skipped_segments,bypass_zero_lanes,skip_output_en,skipped_groups,posted_mask,read_mask,start_to_last_read,tile,mask,start_cycle,last_readback_cycle,gap_cycles,reset_releases,written_before,written_after,stale_word_mask,stale_hits");
        segments1 = open_csv(results, "conv1_segments",
                       "variant,origin_y,origin_x,oc_base,segment,group_id,ct,slot,m,activation_writes8,weight_writes64,pair_FEED,group_empty,skip_payload,zeroed_feed_pairs");
        groups1 = open_csv(results, "conv1_groups",
                       "variant,origin_y,origin_x,oc_base,group_id,group_empty,bypass_compute,load_cycles,load_acks,activation_writes8,weight_writes64,k_starts,pair_req,pair_FEED,array_enable_cycles,sum_writes,post_starts,post_writes,bypass_zero_lanes,illegal_activity,skip_entire,read_reqs,bram_reads,read_responses");
        reads1 = open_csv(results, "conv1_readback",
                       "variant,origin_y,origin_x,oc_base,m,lane,value,req_cycle");
        cycles1 = open_csv(results, "conv1_layer_cycles",
                       "variant,tiles,reset_releases,valid_reads,tail_reads,stale_words,stale_hits,sum_start_to_done,read_cycles,gap_cycles,first_start_to_last_readback");
        perf2 = open_csv(results, "conv2_tile_perf",
                       "variant,conv,origin_y,origin_x,oc_base,pipelined_post,start_to_done,load_acks,act_loads,weight_loads,weight_writes64,activation_writes8,pad_write8,pair_req,pair_FEED,pad_feed8,prefix_int32,final_int32,post_values,sync_int8_reads,errors,empty_acks,load_cycles,start_k_cycles,wait_k_cycles,send_post_cycles,wait_post_cycles,valid_reads,tail_reads,logical_masked_nonzero8,skipped_loads,zeroed_feed_pairs,skip_load_en,skip_compute_en,bypass_groups,skipped_segments,bypass_zero_lanes,skip_output_en,skipped_groups,posted_mask,read_mask,start_to_last_read,tile,mask,start_cycle,last_readback_cycle,gap_cycles,reset_releases,written_before,written_after,stale_word_mask,stale_hits,nonzero_skip,shortcut_changes,skip_preloads");
        segments2 = open_csv(results, "conv2_segments",
                       "variant,origin_y,origin_x,oc_base,segment,group_id,ct,slot,m,activation_writes8,weight_writes64,pair_FEED,group_empty,skip_payload,zeroed_feed_pairs");
        groups2 = open_csv(results, "conv2_groups",
                       "variant,origin_y,origin_x,oc_base,group_id,group_empty,bypass_compute,load_cycles,load_acks,activation_writes8,weight_writes64,k_starts,pair_req,pair_FEED,array_enable_cycles,sum_writes,post_starts,post_writes,bypass_zero_lanes,illegal_activity,skip_entire,read_reqs,bram_reads,read_responses");
        reads2 = open_csv(results, "conv2_readback",
                       "variant,origin_y,origin_x,oc_base,m,lane,value,req_cycle");
        cycles2 = open_csv(results, "conv2_layer_cycles",
                       "variant,tiles,reset_releases,valid_reads,tail_reads,stale_words,stale_hits,sum_start_to_done,read_cycles,gap_cycles,first_start_to_last_readback,nonzero_skip,shortcut_changes,skip_preloads");
        post2 = open_csv(results, "conv2_post_inputs",
                       "variant,origin_y,origin_x,oc_base,m,lane,in_acc,in_bias,in_multiplier,in_skip,residual_en,relu_en");
        handoff_csv = open_csv(results, "handoff",
                       "variant,hwc,conv1_value,conv2_input,first_tile");
        block_csv = open_csv(results, "block_cycles",
                       "variant,conv1_tiles,conv2_tiles,conv1_first_start_ns,conv1_last_read_ns,conv2_first_start_ns,conv2_last_read_ns,conv1_span,conv2_span,handoff_cycles,block_sum_start_to_done,block_first_start_to_last_readback,mid_valid,conv2_input_valid,final_valid");

        run_block[0] = 1;
        @(posedge finished[0]);
        run_block[0] = 0;
        run_block[1] = 1;
        @(posedge finished[1]);
        run_block[1] = 0;
        for (int i=0; i<PLANE; i++) begin
            if (bb.mid_actual[i] !== ee.mid_actual[i] || bb.final_actual[i] !== ee.final_actual[i])
                $fatal(1, "P8-G13c B/B vs E/E mismatch HWC=%0d", i);
        end
        $fclose(perf1);
        $fclose(segments1);
        $fclose(groups1);
        $fclose(reads1);
        $fclose(cycles1);
        $fclose(perf2);
        $fclose(segments2);
        $fclose(groups2);
        $fclose(reads2);
        $fclose(cycles2);
        $fclose(post2);
        $fclose(handoff_csv);
        $fclose(block_csv);
        $display("PASS: P8-G13c layer3.1 B/B E/E 2048 Tiles, 50176 HWC per layer, 25-cycle handoff");
        $finish;
    end
endmodule
