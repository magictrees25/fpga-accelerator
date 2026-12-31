`timescale 1ns / 1ps

// Each variant runs a full sweep with one reset and G11 host timing.
module tb_p8g13b_layer31_conv2_full;
    import p8g13a_conv2_fixture::*;
    logic clk = 0;
    always #(CLOCK_PERIOD/2) clk = ~clk;

    int origin_y, origin_x, oc_base;
    localparam int GRID = (SIDE+TILE-1)/TILE, OC_GROUPS = CHANNELS/LANES;
    localparam int TILES = GRID*GRID*OC_GROUPS;
    localparam int VARIANTS = 2;
    logic signed [31:0] baseline_hwc[0:PLANE-1];
    int baseline_cycles[0:TILES-1];
    logic [255:0] tail_lanes;
    int perf_csv, segment_csv, group_csv, readback_csv, post_csv, cycles_csv;
    logic [1:0] launch = '0;
    wire [1:0] completed;
    p8g13b_layer31_conv2_tile_case #(.SKIP_EMPTY_GROUP(0), .SKIP_EMPTY_COMPUTE(0), .SKIP_EMPTY_OUTPUT(0)) baseline (
        .clk(clk), .launch(launch[0]), .origin_y(origin_y), .origin_x(origin_x), .oc_base(oc_base),
        .tail_lanes(tail_lanes), .perf_csv(perf_csv), .segment_csv(segment_csv),
        .group_csv(group_csv), .readback_csv(readback_csv), .post_csv(post_csv), .completed(completed[0])
    );
    p8g13b_layer31_conv2_tile_case #(.SKIP_EMPTY_GROUP(1), .SKIP_EMPTY_COMPUTE(1), .SKIP_EMPTY_OUTPUT(1)) full_skip (
        .clk(clk), .launch(launch[1]), .origin_y(origin_y), .origin_x(origin_x), .oc_base(oc_base),
        .tail_lanes(tail_lanes), .perf_csv(perf_csv), .segment_csv(segment_csv),
        .group_csv(group_csv), .readback_csv(readback_csv), .post_csv(post_csv), .completed(completed[1])
    );

    initial begin
        #((VARIANTS*TILES*60_000)*CLOCK_PERIOD);
        $fatal(1, "P8-G13b top watchdog expired");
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
        $display("P8-G13b decoded FFFF/3333/00FF/0033/0020/0400/0000=%h/%h/%h/%h/%h/%h/%h pick 0100/0000=%b/%b",
                 decoded[0], decoded[1], decoded[2], decoded[3], decoded[4], decoded[5], decoded[6], selected, none);
        if (decoded[0] !== 4'b1111 || decoded[1] !== 4'b0101 || decoded[2] !== 4'b0011 ||
            decoded[3] !== 4'b0001 || decoded[4] !== 4'b0001 || decoded[5] !== 4'b1000 ||
            decoded[6] !== 4'b0000 || selected !== 3'b110 || none !== 3'b000)
            $fatal(1, "P8-G13b group decoder check failed");
        $display("P8-G13b decoder checks passed: seven masks and two candidate sets");
    endtask

    initial begin : sweep
        string dir, mid_path, results, variant;
        bit [PLANE-1:0] seen;
        int hwc, valid_values, tail_values, sum_cycles, span, total_reads, gaps;
        int index, tile_cycles, last_cycle, gap, releases, completed_tiles;
        int total_tiles, stale_words, stale_pairs;
        int nonzero_skip, shortcut_changes, skip_preloads;
        logic signed [31:0] actual;
        logic [15:0] mask;
        tile_t point;
        if (!$value$plusargs("P7F_LAYER31_DATA_DIR=%s", dir) ||
            !$value$plusargs("P8G13B_M_MEM=%s", mid_path) ||
            !$value$plusargs("P8G13B_RESULT_DIR=%s", results))
            $fatal(1, "P8-G13b requires P7F_LAYER31_DATA_DIR, P8G13B_M_MEM and P8G13B_RESULT_DIR");
        $display("P8-G13b layer3.1.conv2 vectors=%s results=%s", dir, results);
        $display("P8-G13b SQUARE=1 ACT_REUSE=1 MASK_TAIL_CENTERS=1 tiles_per_variant=%0d", TILES);
        $display("P8-G13b skip settings (load/compute/output) B=000 E=111");
        $display("P8-G13b G11 E replay=%s, identity shortcut=P7-F input.mem", mid_path);
        load_vectors(dir,mid_path);
        check_decoders();
        perf_csv = $fopen({results, "/p8g13b_tile_perf.csv"}, "w");
        segment_csv = $fopen({results, "/p8g13b_segments.csv"}, "w");
        group_csv = $fopen({results, "/p8g13b_groups.csv"}, "w");
        readback_csv = $fopen({results, "/p8g13b_readback.csv"}, "w");
        post_csv = $fopen({results, "/p8g13b_post_inputs.csv"}, "w");
        cycles_csv = $fopen({results, "/p8g13b_layer_cycles.csv"}, "w");
        if (!perf_csv || !segment_csv || !group_csv || !readback_csv || !post_csv || !cycles_csv)
            $fatal(1, "P8-G13b cannot create CSV files in %s", results);
        $fdisplay(perf_csv, "variant,conv,origin_y,origin_x,oc_base,pipelined_post,start_to_done,load_acks,act_loads,weight_loads,weight_writes64,activation_writes8,pad_write8,pair_req,pair_FEED,pad_feed8,prefix_int32,final_int32,post_values,sync_int8_reads,errors,empty_acks,load_cycles,start_k_cycles,wait_k_cycles,send_post_cycles,wait_post_cycles,valid_reads,tail_reads,logical_masked_nonzero8,skipped_loads,zeroed_feed_pairs,skip_load_en,skip_compute_en,bypass_groups,skipped_segments,bypass_zero_lanes,skip_output_en,skipped_groups,posted_mask,read_mask,start_to_last_read,tile,mask,start_cycle,last_readback_cycle,gap_cycles,reset_releases,written_before,written_after,stale_word_mask,stale_hits,nonzero_skip,shortcut_changes,skip_preloads");
        $fdisplay(segment_csv, "variant,origin_y,origin_x,oc_base,segment,group_id,ct,slot,m,activation_writes8,weight_writes64,pair_FEED,group_empty,skip_payload,zeroed_feed_pairs");
        $fdisplay(group_csv, "variant,origin_y,origin_x,oc_base,group_id,group_empty,bypass_compute,load_cycles,load_acks,activation_writes8,weight_writes64,k_starts,pair_req,pair_FEED,array_enable_cycles,sum_writes,post_starts,post_writes,bypass_zero_lanes,illegal_activity,skip_entire,read_reqs,bram_reads,read_responses");
        $fdisplay(readback_csv, "variant,origin_y,origin_x,oc_base,m,lane,value,req_cycle");
        $fdisplay(post_csv, "variant,origin_y,origin_x,oc_base,m,lane,in_acc,in_bias,in_multiplier,in_skip,residual_en,relu_en");
        $fdisplay(cycles_csv, "variant,tiles,reset_releases,valid_reads,tail_reads,stale_words,stale_hits,sum_start_to_done,read_cycles,gap_cycles,first_start_to_last_readback,nonzero_skip,shortcut_changes,skip_preloads");

        total_tiles = 0;
        for (int v=0; v<VARIANTS; v++) begin
            variant = v == 0 ? "reuse_2x2" : "reuse_2x2_full_skip";
            seen = '0;
            valid_values = 0;
            tail_values = 0;
            sum_cycles = 0;
            total_reads = 0;
            gaps = 0;
            span = 0;
            stale_words = 0;
            stale_pairs = 0;
            nonzero_skip = 0;
            shortcut_changes = 0;
            skip_preloads = 0;
            $display("P8-G13b start %s tiles=%0d", variant, TILES);
            for (int id=0; id<TILES; id++) begin
                origin_y = (id/(GRID*OC_GROUPS))*TILE;
                origin_x = ((id/OC_GROUPS)%GRID)*TILE;
                oc_base = (id%OC_GROUPS)*LANES;
                point = {origin_y,origin_x,oc_base};
                for (int lane=0; lane<LANES; lane++) begin
                    if ($isunknown(tail_post[CHANNELS+oc_base+lane]))
                        $fatal(1, "P8-G13b unknown tail channel=%0d", oc_base+lane);
                    tail_lanes[lane*32 +: 32] = tail_post[CHANNELS+oc_base+lane];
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
                        nonzero_skip += baseline.nonzero_skip;
                        shortcut_changes += baseline.shortcut_changes;
                        skip_preloads += baseline.skips;
                    end
                    1: begin
                        mask = full_skip.expected_mask;
                        tile_cycles = full_skip.stats.start_to_done;
                        last_cycle = full_skip.last_readback_cycle;
                        gap = full_skip.gap_cycles;
                        releases = full_skip.reset_releases;
                        completed_tiles = full_skip.tile_id;
                        stale_words += $countones(full_skip.stale_word_mask);
                        stale_pairs += full_skip.stale_hits;
                        nonzero_skip += full_skip.nonzero_skip;
                        shortcut_changes += full_skip.shortcut_changes;
                        skip_preloads += full_skip.skips;
                    end
                endcase
                if (releases != 1 || completed_tiles != id+1 || last_cycle <= span)
                    $fatal(1, "P8-G13b %s invalid sweep state Tile=%0d", variant, id);
                if (v == 0) baseline_cycles[id] = tile_cycles;
                else if (mask == 16'hffff && tile_cycles != baseline_cycles[id])
                    $fatal(1, "P8-G13b %s full-region cycle regression Tile=%0d", variant, id);
                sum_cycles += tile_cycles;
                gaps += gap;
                total_reads += last_cycle - span - gap - tile_cycles;
                span = last_cycle;
                total_tiles++;

                // The case driver checks every physical response, including tail lanes.
                // Only valid centers map to the layer's HWC output.
                for (int m=0; m<POSITIONS; m++) begin
                    if (mask[m] !== valid_m(point,m))
                        $fatal(1, "P8-G13b %s bad mask Tile=%0d m=%0d", variant, id, m);
                    if (mask[m]) begin
                        for (int lane=0; lane<LANES; lane++) begin
                            index = m*LANES+lane;
                            case (v)
                                0: actual = baseline.readback[index];
                                1: actual = full_skip.readback[index];
                            endcase
                            hwc = output_idx(point,m,lane);
                            if (seen[hwc] || $isunknown(golden[PLANE+hwc]) || actual !== golden[PLANE+hwc])
                                $fatal(1, "P8-G13b %s duplicate or incorrect HWC index %0d", variant, hwc);
                            seen[hwc] = 1;
                            if (v == 0) baseline_hwc[hwc] = actual;
                            else if (actual !== baseline_hwc[hwc])
                                $fatal(1, "P8-G13b %s B mismatch HWC=%0d", variant, hwc);
                            valid_values++;
                        end
                    end else if (v != 1) tail_values += LANES;
                end
                if ((id+1)%OC_GROUPS == 0)
                    $display("P8-G13b %s tiles=%0d/%0d origin=(%0d,%0d) span=%0d",
                             variant, id+1, TILES, origin_y, origin_x, span);
            end
            if (seen !== '1 || valid_values != PLANE ||
                tail_values != (v == 1 ? 0 : TILES*POSITIONS*LANES-PLANE) ||
                total_reads != valid_values+tail_values+TILES || span != sum_cycles+total_reads+gaps)
                $fatal(1, "P8-G13b %s incomplete sweep or invalid timing", variant);
            if (stale_words != (v == 1 ? 32 : 0) || stale_pairs != 0)
                $fatal(1, "P8-G13b %s stale data coverage mismatch", variant);
            if (nonzero_skip != 22182 || shortcut_changes != 13728 || skip_preloads != TILES*POSITIONS)
                $fatal(1, "P8-G13b %s residual coverage nonzero=%0d changed=%0d preloads=%0d",
                       variant, nonzero_skip, shortcut_changes, skip_preloads);
            $fdisplay(cycles_csv, "%s,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                      variant, completed_tiles, releases, valid_values, tail_values, stale_words,
                      stale_pairs, sum_cycles, total_reads, gaps, span, nonzero_skip, shortcut_changes, skip_preloads);
            $fflush(cycles_csv);
            $display("P8-G13b %s nonzero_skip=%0d shortcut_changes=%0d skip_preloads=%0d stale_words=%0d",
                     variant, nonzero_skip, shortcut_changes, skip_preloads, stale_words);
            $display("P8-G13b measured %s tiles=%0d resets=%0d valid=%0d tail=%0d sum_start_to_done=%0d first_start_to_last_readback=%0d",
                     variant, completed_tiles, releases, valid_values, tail_values, sum_cycles, span);
        end
        if (total_tiles != VARIANTS*TILES)
            $fatal(1, "P8-G13b wrong Tile count %0d", total_tiles);
        $fclose(perf_csv);
        $fclose(segment_csv);
        $fclose(group_csv);
        $fclose(readback_csv);
        $fclose(post_csv);
        $fclose(cycles_csv);
        $display("PASS: P8-G13b layer3.1.conv2 continuous 512-tile B/E comparison");
        $finish;
    end
endmodule
