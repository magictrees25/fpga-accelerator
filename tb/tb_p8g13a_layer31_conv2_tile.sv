`timescale 1ns / 1ps

// Eight spatial/channel points, each with independent B then E runs.
module tb_p8g13a_layer31_conv2_tile;
    import p8g13a_conv2_fixture::*;
    logic clk = 0;
    always #(CLOCK_PERIOD/2) clk = ~clk;

    int origin_y, origin_x, oc_base;
    logic [15:0] physical_mask;
    logic [255:0] tail_lanes;
    int perf_csv, segment_csv, group_csv, readback_csv, guard_csv, post_csv;
    logic [1:0] launch = '0;
    wire [1:0] completed;
    p8g13a_layer31_conv2_tile_case #(.SKIP_EMPTY_GROUP(0), .SKIP_EMPTY_COMPUTE(0), .SKIP_EMPTY_OUTPUT(0)) baseline (
        .clk(clk), .launch(launch[0]), .origin_y(origin_y), .origin_x(origin_x), .oc_base(oc_base),
        .tail_lanes(tail_lanes), .perf_csv(perf_csv), .segment_csv(segment_csv),
        .group_csv(group_csv), .readback_csv(readback_csv), .guard_csv(guard_csv), .post_csv(post_csv), .completed(completed[0])
    );
    p8g13a_layer31_conv2_tile_case #(.SKIP_EMPTY_GROUP(1), .SKIP_EMPTY_COMPUTE(1), .SKIP_EMPTY_OUTPUT(1)) full_skip (
        .clk(clk), .launch(launch[1]), .origin_y(origin_y), .origin_x(origin_x), .oc_base(oc_base),
        .tail_lanes(tail_lanes), .perf_csv(perf_csv), .segment_csv(segment_csv),
        .group_csv(group_csv), .readback_csv(readback_csv), .guard_csv(guard_csv), .post_csv(post_csv), .completed(completed[1])
    );

    initial begin
        #(2_000_000*CLOCK_PERIOD);
        $fatal(1, "P8-G13a top watchdog expired");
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
        $display("P8-G13a decoded FFFF/3333/00FF/0033/0020/0400/0000=%h/%h/%h/%h/%h/%h/%h pick 0100/0000=%b/%b",
                 decoded[0], decoded[1], decoded[2], decoded[3], decoded[4], decoded[5], decoded[6], selected, none);
        if (decoded[0] !== 4'b1111 || decoded[1] !== 4'b0101 || decoded[2] !== 4'b0011 ||
            decoded[3] !== 4'b0001 || decoded[4] !== 4'b0001 || decoded[5] !== 4'b1000 ||
            decoded[6] !== 4'b0000 || selected !== 3'b110 || none !== 3'b000)
            $fatal(1, "P8-G13a group decoder check failed");
        $display("P8-G13a decoder checks passed: seven masks and two candidate sets");
    endtask

    initial begin : compare
        string dir, mid_path, results;
        bit [PLANE-1:0] seen, covered;
        bit [POSITIONS*LANES-1:0] b_seen, e_seen;
        int b_nonzero, b_changes, e_nonzero, e_changes;
        int index, hwc, valid_values, formal_runs, total_nonzero, total_changed;
        tile_t point;
        if (!$value$plusargs("P7F_LAYER31_DATA_DIR=%s", dir) ||
            !$value$plusargs("P8G13A_M_MEM=%s", mid_path) ||
            !$value$plusargs("P8G13A_RESULT_DIR=%s", results))
            $fatal(1, "P8-G13a requires P7F_LAYER31_DATA_DIR, P8G13A_M_MEM and P8G13A_RESULT_DIR");
        $display("P8-G13a layer3.1.conv2 vectors=%s results=%s", dir, results);
        $display("P8-G13a SQUARE=1 ACT_REUSE=1 MASK_TAIL_CENTERS=1 FULL_LAYER=0");
        $display("P8-G13a skip settings (load/compute/output) B=000 E=111");
        $display("P8-G13a main input G11 E replay=%s, identity shortcut=P7-F input.mem", mid_path);
        load_vectors(dir,mid_path);
        check_decoders();
        perf_csv = $fopen({results, "/p8g13a_tile_perf.csv"}, "w");
        segment_csv = $fopen({results, "/p8g13a_segments.csv"}, "w");
        group_csv = $fopen({results, "/p8g13a_groups.csv"}, "w");
        readback_csv = $fopen({results, "/p8g13a_readback.csv"}, "w");
        guard_csv = $fopen({results, "/p8g13a_guard.csv"}, "w");
        post_csv = $fopen({results, "/p8g13a_post_inputs.csv"}, "w");
        if (!perf_csv || !segment_csv || !group_csv || !readback_csv || !guard_csv || !post_csv)
            $fatal(1, "P8-G13a cannot create CSV files in %s", results);
        $fdisplay(perf_csv, "variant,conv,origin_y,origin_x,oc_base,pipelined_post,start_to_done,load_acks,act_loads,weight_loads,weight_writes64,activation_writes8,pad_write8,pair_req,pair_FEED,pad_feed8,prefix_int32,final_int32,post_values,sync_int8_reads,errors,empty_acks,load_cycles,start_k_cycles,wait_k_cycles,send_post_cycles,wait_post_cycles,valid_reads,tail_reads,logical_masked_nonzero8,skipped_loads,zeroed_feed_pairs,skip_load_en,skip_compute_en,bypass_groups,skipped_segments,bypass_zero_lanes,skip_output_en,skipped_groups,posted_mask,read_mask,start_to_last_read,nonzero_skip,shortcut_changes,skip_preloads");
        $fdisplay(segment_csv, "variant,origin_y,origin_x,oc_base,segment,group_id,ct,slot,m,activation_writes8,weight_writes64,pair_FEED,group_empty,skip_payload,zeroed_feed_pairs");
        $fdisplay(group_csv, "variant,origin_y,origin_x,oc_base,group_id,group_empty,bypass_compute,load_cycles,load_acks,activation_writes8,weight_writes64,k_starts,pair_req,pair_FEED,array_enable_cycles,sum_writes,post_starts,post_writes,bypass_zero_lanes,illegal_activity,skip_entire,read_reqs,bram_reads,read_responses");
        $fdisplay(readback_csv, "variant,origin_y,origin_x,oc_base,m,lane,value,req_cycle");
        $fdisplay(guard_csv, "variant,origin_y,origin_x,oc_base,written_mask,bad_m,bad_lane,bad_accept,bad_bram_rd,bad_valid,bad_lane_valid,good_m,good_lane,good_accept,good_bram_rd,good_valid,good_lane_valid,good_value,drain_valid,drain_lane_valid");
        $fdisplay(post_csv, "variant,origin_y,origin_x,oc_base,m,lane,in_acc,in_bias,in_multiplier,in_skip,residual_en,relu_en");

        covered = '0;
        total_nonzero = 0;
        total_changed = 0;
        formal_runs = 0;
        for (int id=0; id<8; id++) begin
            case (id/2)
                0: begin origin_y = 4;  origin_x = 4;  physical_mask = 16'hffff; end
                1: begin origin_y = 4;  origin_x = 12; physical_mask = 16'h3333; end
                2: begin origin_y = 12; origin_x = 4;  physical_mask = 16'h00ff; end
                3: begin origin_y = 12; origin_x = 12; physical_mask = 16'h0033; end
            endcase
            oc_base = (id%2)*(CHANNELS-LANES);
            point = {origin_y, origin_x, oc_base};
            seen = '0;
            valid_values = 0;
            for (int lane=0; lane<LANES; lane++) begin
                if ($isunknown(tail_post[CHANNELS+oc_base+lane]))
                    $fatal(1, "P8-G13a unknown tail reference oc=%0d", oc_base+lane);
                tail_lanes[lane*32 +: 32] = tail_post[CHANNELS+oc_base+lane];
            end
            $display("P8-G13a point=%0d origin=(%0d,%0d) oc_base=%0d mask=%h t=%0t",
                     id, origin_y, origin_x, oc_base, physical_mask, $time);
            for (int v=0; v<2; v++) begin
                @(posedge clk); launch[v] = 1;
                @(posedge clk); launch[v] = 0;
                @(posedge completed[v]);
                // Save coverage before the next reset clears the finished driver's counters.
                if (v == 0) begin
                    b_seen = baseline.lane_seen;
                    b_nonzero = baseline.nonzero_skip;
                    b_changes = baseline.shortcut_changes;
                end else begin
                    e_seen = full_skip.lane_seen;
                    e_nonzero = full_skip.nonzero_skip;
                    e_changes = full_skip.shortcut_changes;
                end
                formal_runs++;
            end
            if (b_nonzero != e_nonzero || b_changes != e_changes)
                $fatal(1, "P8-G13a B/E residual coverage mismatch point=%0d B=%0d/%0d E=%0d/%0d",
                       id, b_nonzero, b_changes, e_nonzero, e_changes);
            total_nonzero += e_nonzero;
            total_changed += e_changes;
            if (physical_mask == 16'hffff &&
                (baseline.elapsed != full_skip.elapsed ||
                 baseline.start_to_last_read != full_skip.start_to_last_read))
                $fatal(1, "P8-G13a full-region latency differs at oc_base=%0d", oc_base);

            // Each case checks the P7-F reference on every read. Compare physical
            // lanes across variants only after both drivers have completed.
            for (int m=0; m<POSITIONS; m++) begin
                if (valid_m(point,m) !== physical_mask[m])
                    $fatal(1, "P8-G13a unexpected position mask m=%0d", m);
                for (int lane=0; lane<LANES; lane++) begin
                    index = m*LANES+lane;
                    if (!b_seen[index])
                        $fatal(1, "P8-G13a missing B read m=%0d lane=%0d", m, lane);
                    if (physical_mask[m]) begin
                        if (!e_seen[index] || baseline.readback[index] !== full_skip.readback[index])
                            $fatal(1, "P8-G13a B/E mismatch m=%0d lane=%0d", m, lane);
                        hwc = output_idx(point,m,lane);
                        if (seen[hwc] || covered[hwc])
                            $fatal(1, "P8-G13a duplicate HWC index %0d", hwc);
                        seen[hwc] = 1;
                        valid_values++;
                    end
                end
            end
            if (valid_values != $countones(physical_mask)*LANES)
                $fatal(1, "P8-G13a HWC count=%0d mask=%h", valid_values, physical_mask);
            covered |= seen;
            $display("P8-G13a point=%0d verified %0d HWC values per variant", id, valid_values);
        end
        if (formal_runs != 16 || $countones(covered) != 576 ||
            baseline.guard_count != 0 || full_skip.guard_count != 6)
            $fatal(1, "P8-G13a runs=%0d HWC=%0d guards B=%0d E=%0d",
                   formal_runs, $countones(covered), baseline.guard_count, full_skip.guard_count);
        if (total_nonzero != 279 || total_changed != 182)
            $fatal(1, "P8-G13a residual coverage nonzero=%0d changed=%0d", total_nonzero, total_changed);
        $fclose(perf_csv);
        $fclose(segment_csv);
        $fclose(group_csv);
        $fclose(readback_csv);
        $fclose(guard_csv);
        $fclose(post_csv);
        $display("P8-G13a checked %0d Tiles and %0d distinct HWC values per variant", formal_runs, $countones(covered));
        $display("P8-G13a each variant nonzero_skip=%0d shortcut_changes=%0d", total_nonzero, total_changed);
        $display("PASS: P8-G13a conv2 B/E 16 runs, 576 valid HWC per variant, 6 guards");
        $finish;
    end
endmodule
