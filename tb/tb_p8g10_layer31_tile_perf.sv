`timescale 1ns / 1ps

// Six spatial/channel points, each with four sequential runs of one G9 DUT.
module tb_p8g10_layer31_tile_perf;
    import p8f_layer31_fixture::*;
    logic clk = 0;
    always #(CLOCK_PERIOD/2) clk = ~clk;

    int origin_y, origin_x, oc_base;
    logic [15:0] physical_mask;
    logic signed [31:0] tail_reference[0:2*CHANNELS-1];
    logic [255:0] tail_lanes;
    int perf_csv, segment_csv, group_csv, readback_csv, guard_csv;
    logic [3:0] launch = '0;
    wire [3:0] completed;
    p8g10_layer31_tile_case #(.SKIP_EMPTY_GROUP(0), .SKIP_EMPTY_COMPUTE(0), .SKIP_EMPTY_OUTPUT(0)) baseline (
        .clk(clk), .launch(launch[0]), .origin_y(origin_y), .origin_x(origin_x), .oc_base(oc_base),
        .tail_lanes(tail_lanes), .perf_csv(perf_csv), .segment_csv(segment_csv),
        .group_csv(group_csv), .readback_csv(readback_csv), .guard_csv(guard_csv), .completed(completed[0])
    );
    p8g10_layer31_tile_case #(.SKIP_EMPTY_GROUP(1), .SKIP_EMPTY_COMPUTE(0), .SKIP_EMPTY_OUTPUT(0)) skip_load (
        .clk(clk), .launch(launch[1]), .origin_y(origin_y), .origin_x(origin_x), .oc_base(oc_base),
        .tail_lanes(tail_lanes), .perf_csv(perf_csv), .segment_csv(segment_csv),
        .group_csv(group_csv), .readback_csv(readback_csv), .guard_csv(guard_csv), .completed(completed[1])
    );
    p8g10_layer31_tile_case #(.SKIP_EMPTY_GROUP(1), .SKIP_EMPTY_COMPUTE(1), .SKIP_EMPTY_OUTPUT(0)) joint (
        .clk(clk), .launch(launch[2]), .origin_y(origin_y), .origin_x(origin_x), .oc_base(oc_base),
        .tail_lanes(tail_lanes), .perf_csv(perf_csv), .segment_csv(segment_csv),
        .group_csv(group_csv), .readback_csv(readback_csv), .guard_csv(guard_csv), .completed(completed[2])
    );
    p8g10_layer31_tile_case #(.SKIP_EMPTY_GROUP(1), .SKIP_EMPTY_COMPUTE(1), .SKIP_EMPTY_OUTPUT(1)) full_skip (
        .clk(clk), .launch(launch[3]), .origin_y(origin_y), .origin_x(origin_x), .oc_base(oc_base),
        .tail_lanes(tail_lanes), .perf_csv(perf_csv), .segment_csv(segment_csv),
        .group_csv(group_csv), .readback_csv(readback_csv), .guard_csv(guard_csv), .completed(completed[3])
    );

    initial begin
        #(2_000_000*CLOCK_PERIOD);
        $fatal(1, "P8-G10 top watchdog expired");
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
        $display("P8-G10 decoded FFFF/3333/00FF/0033/0020/0400/0000=%h/%h/%h/%h/%h/%h/%h pick 0100/0000=%b/%b",
                 decoded[0], decoded[1], decoded[2], decoded[3], decoded[4], decoded[5], decoded[6], selected, none);
        if (decoded[0] !== 4'b1111 || decoded[1] !== 4'b0101 || decoded[2] !== 4'b0011 ||
            decoded[3] !== 4'b0001 || decoded[4] !== 4'b0001 || decoded[5] !== 4'b1000 ||
            decoded[6] !== 4'b0000 || selected !== 3'b110 || none !== 3'b000)
            $fatal(1, "P8-G10 group decoder check failed");
        $display("P8-G10 decoder checks passed: seven masks and two candidate sets");
    endtask

    initial begin : compare
        string dir, results;
        bit [PLANE-1:0] seen, covered;
        int index, hwc, valid_values, formal_runs;
        tile_t point;
        if (!$value$plusargs("P7F_LAYER31_DATA_DIR=%s", dir) ||
            !$value$plusargs("P8G10_RESULT_DIR=%s", results))
            $fatal(1, "P8-G10 requires P7F_LAYER31_DATA_DIR and P8G10_RESULT_DIR");
        $display("P8-G10 layer3.1.conv1 vectors=%s results=%s", dir, results);
        $display("P8-G10 SQUARE=1 ACT_REUSE=1 MASK_TAIL_CENTERS=1 FULL_LAYER=0");
        $display("P8-G10 skip settings (load/compute/output) B=000 C=100 D=110 E=111");
        load_vectors(dir);
        $readmemh(fixture_file(dir,"tail"),tail_reference);
        check_decoders();
        perf_csv = $fopen({results, "/p8g10_tile_perf.csv"}, "w");
        segment_csv = $fopen({results, "/p8g10_segments.csv"}, "w");
        group_csv = $fopen({results, "/p8g10_groups.csv"}, "w");
        readback_csv = $fopen({results, "/p8g10_readback.csv"}, "w");
        guard_csv = $fopen({results, "/p8g10_guard.csv"}, "w");
        if (!perf_csv || !segment_csv || !group_csv || !readback_csv || !guard_csv)
            $fatal(1, "P8-G10 cannot create CSV files in %s", results);
        $fdisplay(perf_csv, "variant,conv,origin_y,origin_x,oc_base,pipelined_post,start_to_done,load_acks,act_loads,weight_loads,weight_writes64,activation_writes8,pad_write8,pair_req,pair_FEED,pad_feed8,prefix_int32,final_int32,post_values,sync_int8_reads,errors,empty_acks,load_cycles,start_k_cycles,wait_k_cycles,send_post_cycles,wait_post_cycles,valid_reads,tail_reads,logical_masked_nonzero8,skipped_loads,zeroed_feed_pairs,skip_load_en,skip_compute_en,bypass_groups,skipped_segments,bypass_zero_lanes,skip_output_en,skipped_groups,posted_mask,read_mask,start_to_last_read");
        $fdisplay(segment_csv, "variant,origin_y,origin_x,oc_base,segment,group_id,ct,slot,m,activation_writes8,weight_writes64,pair_FEED,group_empty,skip_payload,zeroed_feed_pairs");
        $fdisplay(group_csv, "variant,origin_y,origin_x,oc_base,group_id,group_empty,bypass_compute,load_cycles,load_acks,activation_writes8,weight_writes64,k_starts,pair_req,pair_FEED,array_enable_cycles,sum_writes,post_starts,post_writes,bypass_zero_lanes,illegal_activity,skip_entire,read_reqs,bram_reads,read_responses");
        $fdisplay(readback_csv, "variant,origin_y,origin_x,oc_base,m,lane,value,req_cycle");
        $fdisplay(guard_csv, "variant,origin_y,origin_x,oc_base,written_mask,bad_m,bad_lane,bad_accept,bad_bram_rd,bad_valid,bad_lane_valid,good_m,good_lane,good_accept,good_bram_rd,good_valid,good_lane_valid,good_value,drain_valid,drain_lane_valid");

        covered = '0;
        formal_runs = 0;
        for (int id=0; id<6; id++) begin
            case (id/2)
                0: begin origin_y = 4;  origin_x = 4;  physical_mask = 16'hffff; end
                1: begin origin_y = 4;  origin_x = 12; physical_mask = 16'h3333; end
                2: begin origin_y = 12; origin_x = 4;  physical_mask = 16'h00ff; end
            endcase
            oc_base = (id%2)*(CHANNELS-LANES);
            point = {origin_y, origin_x, oc_base};
            seen = '0;
            valid_values = 0;
            for (int lane=0; lane<LANES; lane++) begin
                if ($isunknown(tail_reference[oc_base+lane]))
                    $fatal(1, "P8-G10 unknown tail reference oc=%0d", oc_base+lane);
                tail_lanes[lane*32 +: 32] = tail_reference[oc_base+lane];
            end
            $display("P8-G10 point=%0d origin=(%0d,%0d) oc_base=%0d mask=%h t=%0t",
                     id, origin_y, origin_x, oc_base, physical_mask, $time);
            for (int v=0; v<4; v++) begin
                @(posedge clk); launch[v] = 1;
                @(posedge clk); launch[v] = 0;
                @(posedge completed[v]);
                formal_runs++;
            end
            if (physical_mask == 16'hffff &&
                (baseline.elapsed != skip_load.elapsed || baseline.elapsed != joint.elapsed ||
                 baseline.elapsed != full_skip.elapsed ||
                 baseline.start_to_last_read != skip_load.start_to_last_read ||
                 baseline.start_to_last_read != joint.start_to_last_read ||
                 baseline.start_to_last_read != full_skip.start_to_last_read))
                $fatal(1, "P8-G10 full-region latency differs at oc_base=%0d", oc_base);

            // Each case checks the P7-F reference on every read. Compare physical
            // lanes across variants only after all four drivers have completed.
            for (int m=0; m<POSITIONS; m++) begin
                if (valid_m(point,m) !== physical_mask[m])
                    $fatal(1, "P8-G10 unexpected position mask m=%0d", m);
                for (int lane=0; lane<LANES; lane++) begin
                    index = m*LANES+lane;
                    if (baseline.readback[index] !== skip_load.readback[index] ||
                        baseline.readback[index] !== joint.readback[index])
                        $fatal(1, "P8-G10 B/C/D mismatch m=%0d lane=%0d", m, lane);
                    if (physical_mask[m]) begin
                        if (baseline.readback[index] !== full_skip.readback[index])
                            $fatal(1, "P8-G10 B/E mismatch m=%0d lane=%0d", m, lane);
                        hwc = output_idx(point,m,lane);
                        if (seen[hwc] || covered[hwc])
                            $fatal(1, "P8-G10 duplicate HWC index %0d", hwc);
                        seen[hwc] = 1;
                        valid_values++;
                    end
                end
            end
            if (valid_values != $countones(physical_mask)*LANES)
                $fatal(1, "P8-G10 HWC count=%0d mask=%h", valid_values, physical_mask);
            covered |= seen;
            $display("P8-G10 point=%0d verified %0d HWC values per variant", id, valid_values);
        end
        if (formal_runs != 24 || $countones(covered) != 512)
            $fatal(1, "P8-G10 runs=%0d HWC values per variant=%0d", formal_runs, $countones(covered));
        $fclose(perf_csv);
        $fclose(segment_csv);
        $fclose(group_csv);
        $fclose(readback_csv);
        $fclose(guard_csv);
        $display("P8-G10 checked %0d Tiles and %0d distinct HWC values per variant", formal_runs, $countones(covered));
        $display("PASS: P8-G10 layer3.1.conv1 six cases B/C/D/E");
        $finish;
    end
endmodule
