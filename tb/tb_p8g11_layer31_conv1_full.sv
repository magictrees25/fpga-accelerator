`timescale 1ns / 1ps

// Four full sweeps, each with a single reset and the same G5 host timing.
module tb_p8g11_layer31_conv1_full;
    import p8f_layer31_fixture::*;
    logic clk = 0;
    always #(CLOCK_PERIOD/2) clk = ~clk;

    int origin_y, origin_x, oc_base;
    localparam int GRID = (SIDE+TILE-1)/TILE, OC_GROUPS = CHANNELS/LANES;
    localparam int TILES = GRID*GRID*OC_GROUPS;
    localparam int VARIANTS = 4;
    logic signed [31:0] baseline_hwc[0:PLANE-1];
    int baseline_cycles[0:TILES-1];
    logic signed [31:0] tail_reference[0:2*CHANNELS-1];
    logic [255:0] tail_lanes;
    int perf_csv, segment_csv, group_csv, readback_csv, cycles_csv;
    logic [3:0] launch = '0;
    wire [3:0] completed;
    p8g11_layer31_tile_case #(.SKIP_EMPTY_GROUP(0), .SKIP_EMPTY_COMPUTE(0), .SKIP_EMPTY_OUTPUT(0)) baseline (
        .clk(clk), .launch(launch[0]), .origin_y(origin_y), .origin_x(origin_x), .oc_base(oc_base),
        .tail_lanes(tail_lanes), .perf_csv(perf_csv), .segment_csv(segment_csv),
        .group_csv(group_csv), .readback_csv(readback_csv), .completed(completed[0])
    );
    p8g11_layer31_tile_case #(.SKIP_EMPTY_GROUP(1), .SKIP_EMPTY_COMPUTE(0), .SKIP_EMPTY_OUTPUT(0)) skip_load (
        .clk(clk), .launch(launch[1]), .origin_y(origin_y), .origin_x(origin_x), .oc_base(oc_base),
        .tail_lanes(tail_lanes), .perf_csv(perf_csv), .segment_csv(segment_csv),
        .group_csv(group_csv), .readback_csv(readback_csv), .completed(completed[1])
    );
    p8g11_layer31_tile_case #(.SKIP_EMPTY_GROUP(1), .SKIP_EMPTY_COMPUTE(1), .SKIP_EMPTY_OUTPUT(0)) joint (
        .clk(clk), .launch(launch[2]), .origin_y(origin_y), .origin_x(origin_x), .oc_base(oc_base),
        .tail_lanes(tail_lanes), .perf_csv(perf_csv), .segment_csv(segment_csv),
        .group_csv(group_csv), .readback_csv(readback_csv), .completed(completed[2])
    );
    p8g11_layer31_tile_case #(.SKIP_EMPTY_GROUP(1), .SKIP_EMPTY_COMPUTE(1), .SKIP_EMPTY_OUTPUT(1)) full_skip (
        .clk(clk), .launch(launch[3]), .origin_y(origin_y), .origin_x(origin_x), .oc_base(oc_base),
        .tail_lanes(tail_lanes), .perf_csv(perf_csv), .segment_csv(segment_csv),
        .group_csv(group_csv), .readback_csv(readback_csv), .completed(completed[3])
    );

    initial begin
        #((VARIANTS*TILES*60_000)*CLOCK_PERIOD);
        $fatal(1, "P8-G11 top watchdog expired");
    end

    task automatic check_decoders;
        logic [3:0] decoded [0:6];
        logic [2:0] selected, none;
        decoded[0] = full_skip.dut.active_groups(16'hffff);
        decoded[1] = full_skip.dut.active_groups(16'h3333);
        decoded[2] = full_skip.dut.active_groups(16'h00ff);
        decoded[3] = full_skip.dut.active_groups(16'h0033);
        decoded[4] = full_skip.dut.active_groups(16'h0020);
        decoded[5] = full_skip.dut.active_groups(16'h0400);
        decoded[6] = full_skip.dut.active_groups(16'h0000);
        selected = full_skip.dut.pick_group(4'b0100);
        none = full_skip.dut.pick_group(4'b0000);
        $display("P8-G11 decoded FFFF/3333/00FF/0033/0020/0400/0000=%h/%h/%h/%h/%h/%h/%h pick 0100/0000=%b/%b",
                 decoded[0], decoded[1], decoded[2], decoded[3], decoded[4], decoded[5], decoded[6], selected, none);
        if (decoded[0] !== 4'b1111 || decoded[1] !== 4'b0101 || decoded[2] !== 4'b0011 ||
            decoded[3] !== 4'b0001 || decoded[4] !== 4'b0001 || decoded[5] !== 4'b1000 ||
            decoded[6] !== 4'b0000 || selected !== 3'b110 || none !== 3'b000)
            $fatal(1, "P8-G11 group decoder check failed");
        $display("P8-G11 decoder checks passed: seven masks and two candidate sets");
    endtask

    initial begin : sweep
        string dir, results, variant;
        bit [PLANE-1:0] seen;
        int hwc, valid_values, tail_values, sum_cycles, span, total_reads, gaps;
        int index, tile_cycles, last_cycle, gap, releases, completed_tiles;
        int total_tiles, stale_words, stale_pairs;
        logic signed [31:0] actual;
        logic [15:0] mask;
        tile_t point;
        if (!$value$plusargs("P7F_LAYER31_DATA_DIR=%s", dir) ||
            !$value$plusargs("P8G11_RESULT_DIR=%s", results))
            $fatal(1, "P8-G11 requires P7F_LAYER31_DATA_DIR and P8G11_RESULT_DIR");
        $display("P8-G11 layer3.1.conv1 vectors=%s results=%s", dir, results);
        $display("P8-G11 SQUARE=1 ACT_REUSE=1 MASK_TAIL_CENTERS=1 tiles_per_variant=%0d", TILES);
        $display("P8-G11 skip settings (load/compute/output) B=000 C=100 D=110 E=111");
        load_vectors(dir);
        $readmemh(fixture_file(dir,"tail"),tail_reference);
        check_decoders();
        perf_csv = $fopen({results, "/p8g11_tile_perf.csv"}, "w");
        segment_csv = $fopen({results, "/p8g11_segments.csv"}, "w");
        group_csv = $fopen({results, "/p8g11_groups.csv"}, "w");
        readback_csv = $fopen({results, "/p8g11_readback.csv"}, "w");
        cycles_csv = $fopen({results, "/p8g11_layer_cycles.csv"}, "w");
        if (!perf_csv || !segment_csv || !group_csv || !readback_csv || !cycles_csv)
            $fatal(1, "P8-G11 cannot create CSV files in %s", results);
        $fdisplay(perf_csv, "variant,conv,origin_y,origin_x,oc_base,pipelined_post,start_to_done,load_acks,act_loads,weight_loads,weight_writes64,activation_writes8,pad_write8,pair_req,pair_FEED,pad_feed8,prefix_int32,final_int32,post_values,sync_int8_reads,errors,empty_acks,load_cycles,start_k_cycles,wait_k_cycles,send_post_cycles,wait_post_cycles,valid_reads,tail_reads,logical_masked_nonzero8,skipped_loads,zeroed_feed_pairs,skip_load_en,skip_compute_en,bypass_groups,skipped_segments,bypass_zero_lanes,skip_output_en,skipped_groups,posted_mask,read_mask,start_to_last_read,tile,mask,start_cycle,last_readback_cycle,gap_cycles,reset_releases,written_before,written_after,stale_word_mask,stale_hits");
        $fdisplay(segment_csv, "variant,origin_y,origin_x,oc_base,segment,group_id,ct,slot,m,activation_writes8,weight_writes64,pair_FEED,group_empty,skip_payload,zeroed_feed_pairs");
        $fdisplay(group_csv, "variant,origin_y,origin_x,oc_base,group_id,group_empty,bypass_compute,load_cycles,load_acks,activation_writes8,weight_writes64,k_starts,pair_req,pair_FEED,array_enable_cycles,sum_writes,post_starts,post_writes,bypass_zero_lanes,illegal_activity,skip_entire,read_reqs,bram_reads,read_responses");
        $fdisplay(readback_csv, "variant,origin_y,origin_x,oc_base,m,lane,value,req_cycle");
        $fdisplay(cycles_csv, "variant,tiles,reset_releases,valid_reads,tail_reads,stale_words,stale_hits,sum_start_to_done,read_cycles,gap_cycles,first_start_to_last_readback");

        total_tiles = 0;
        for (int v=0; v<VARIANTS; v++) begin
            case (v)
                0: variant = "reuse_2x2";
                1: variant = "reuse_2x2_skip";
                2: variant = "reuse_2x2_joint";
                3: variant = "reuse_2x2_full_skip";
            endcase
            seen = '0;
            valid_values = 0;
            tail_values = 0;
            sum_cycles = 0;
            total_reads = 0;
            gaps = 0;
            span = 0;
            stale_words = 0;
            stale_pairs = 0;
            $display("P8-G11 start %s tiles=%0d", variant, TILES);
            for (int id=0; id<TILES; id++) begin
                origin_y = (id/(GRID*OC_GROUPS))*TILE;
                origin_x = ((id/OC_GROUPS)%GRID)*TILE;
                oc_base = (id%OC_GROUPS)*LANES;
                point = {origin_y,origin_x,oc_base};
                for (int lane=0; lane<LANES; lane++) begin
                    if ($isunknown(tail_reference[oc_base+lane]))
                        $fatal(1, "P8-G11 unknown tail channel=%0d", oc_base+lane);
                    tail_lanes[lane*32 +: 32] = tail_reference[oc_base+lane];
                end
                @(posedge clk); launch[v] = 1;
                @(posedge clk); launch[v] = 0;
                @(posedge completed[v]);
                #1;
                case (v)
                    0: begin
                        mask = baseline.expected_mask;
                        tile_cycles = baseline.stats.start_to_done;
                        last_cycle = baseline.last_readback_cycle;
                        gap = baseline.gap_cycles;
                        releases = baseline.reset_releases;
                        completed_tiles = baseline.tile_id;
                        stale_words += $countones(baseline.stale_word_mask);
                        stale_pairs += baseline.stale_hits;
                    end
                    1: begin
                        mask = skip_load.expected_mask;
                        tile_cycles = skip_load.stats.start_to_done;
                        last_cycle = skip_load.last_readback_cycle;
                        gap = skip_load.gap_cycles;
                        releases = skip_load.reset_releases;
                        completed_tiles = skip_load.tile_id;
                        stale_words += $countones(skip_load.stale_word_mask);
                        stale_pairs += skip_load.stale_hits;
                    end
                    2: begin
                        mask = joint.expected_mask;
                        tile_cycles = joint.stats.start_to_done;
                        last_cycle = joint.last_readback_cycle;
                        gap = joint.gap_cycles;
                        releases = joint.reset_releases;
                        completed_tiles = joint.tile_id;
                        stale_words += $countones(joint.stale_word_mask);
                        stale_pairs += joint.stale_hits;
                    end
                    3: begin
                        mask = full_skip.expected_mask;
                        tile_cycles = full_skip.stats.start_to_done;
                        last_cycle = full_skip.last_readback_cycle;
                        gap = full_skip.gap_cycles;
                        releases = full_skip.reset_releases;
                        completed_tiles = full_skip.tile_id;
                        stale_words += $countones(full_skip.stale_word_mask);
                        stale_pairs += full_skip.stale_hits;
                    end
                endcase
                if (releases != 1 || completed_tiles != id+1 || last_cycle <= span)
                    $fatal(1, "P8-G11 %s invalid sweep state Tile=%0d", variant, id);
                if (v == 0) baseline_cycles[id] = tile_cycles;
                else if (mask == 16'hffff && tile_cycles != baseline_cycles[id])
                    $fatal(1, "P8-G11 %s full-region cycle regression Tile=%0d", variant, id);
                sum_cycles += tile_cycles;
                gaps += gap;
                total_reads += last_cycle - span - gap - tile_cycles;
                span = last_cycle;
                total_tiles++;

                // The case driver checks every physical response, including tail lanes.
                // Only valid centers map to the layer's HWC output.
                for (int m=0; m<POSITIONS; m++) begin
                    if (mask[m] !== valid_m(point,m))
                        $fatal(1, "P8-G11 %s bad mask Tile=%0d m=%0d", variant, id, m);
                    if (mask[m]) begin
                        for (int lane=0; lane<LANES; lane++) begin
                            index = m*LANES+lane;
                            case (v)
                                0: actual = baseline.readback[index];
                                1: actual = skip_load.readback[index];
                                2: actual = joint.readback[index];
                                3: actual = full_skip.readback[index];
                            endcase
                            hwc = output_idx(point,m,lane);
                            if (seen[hwc] || $isunknown(golden[hwc]) || actual !== golden[hwc])
                                $fatal(1, "P8-G11 %s duplicate or incorrect HWC index %0d", variant, hwc);
                            seen[hwc] = 1;
                            if (v == 0) baseline_hwc[hwc] = actual;
                            else if (actual !== baseline_hwc[hwc])
                                $fatal(1, "P8-G11 %s B mismatch HWC=%0d", variant, hwc);
                            valid_values++;
                        end
                    end else if (v != 3) tail_values += LANES;
                end
                if ((id+1)%OC_GROUPS == 0)
                    $display("P8-G11 %s tiles=%0d/%0d origin=(%0d,%0d) span=%0d",
                             variant, id+1, TILES, origin_y, origin_x, span);
            end
            if (seen !== '1 || valid_values != PLANE ||
                tail_values != (v == 3 ? 0 : TILES*POSITIONS*LANES-PLANE) ||
                total_reads != valid_values+tail_values+TILES || span != sum_cycles+total_reads+gaps)
                $fatal(1, "P8-G11 %s incomplete sweep or invalid timing", variant);
            if ((v == 3 && stale_words == 0) || (v != 3 && stale_words != 0) ||
                (v == 1 && stale_pairs == 0) || (v != 1 && stale_pairs != 0))
                $fatal(1, "P8-G11 %s stale data coverage mismatch", variant);
            $fdisplay(cycles_csv, "%s,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                      variant, completed_tiles, releases, valid_values, tail_values, stale_words,
                      stale_pairs, sum_cycles, total_reads, gaps, span);
            $fflush(cycles_csv);
            $display("P8-G11 measured %s tiles=%0d resets=%0d valid=%0d tail=%0d sum_start_to_done=%0d first_start_to_last_readback=%0d",
                     variant, completed_tiles, releases, valid_values, tail_values, sum_cycles, span);
        end
        if (total_tiles != VARIANTS*TILES)
            $fatal(1, "P8-G11 wrong Tile count %0d", total_tiles);
        $fclose(perf_csv);
        $fclose(segment_csv);
        $fclose(group_csv);
        $fclose(readback_csv);
        $fclose(cycles_csv);
        $display("PASS: P8-G11 layer3.1.conv1 continuous 512-tile B/C/D/E comparison");
        $finish;
    end
endmodule
