`timescale 1ns / 1ps

// One corner, one channel group and four sequential runs of the same driver.
module tb_p8g9_layer31_tile_perf;
    import p8f_layer31_fixture::*;
    logic clk = 0;
    always #(CLOCK_PERIOD/2) clk = ~clk;

    int origin_y = LAST_ORIGIN, origin_x = LAST_ORIGIN, oc_base = 0;
    logic signed [31:0] tail_reference[0:2*CHANNELS-1];
    logic [255:0] tail_lanes;
    int perf_csv, segment_csv, group_csv, readback_csv;
    logic [3:0] launch = '0;
    wire [3:0] completed;
    p8g9_layer31_tile_case #(.SKIP_EMPTY_GROUP(0), .SKIP_EMPTY_COMPUTE(0), .SKIP_EMPTY_OUTPUT(0)) baseline (
        .clk(clk), .launch(launch[0]), .origin_y(origin_y), .origin_x(origin_x), .oc_base(oc_base),
        .tail_lanes(tail_lanes), .perf_csv(perf_csv), .segment_csv(segment_csv),
        .group_csv(group_csv), .readback_csv(readback_csv), .completed(completed[0])
    );
    p8g9_layer31_tile_case #(.SKIP_EMPTY_GROUP(1), .SKIP_EMPTY_COMPUTE(0), .SKIP_EMPTY_OUTPUT(0)) skip_load (
        .clk(clk), .launch(launch[1]), .origin_y(origin_y), .origin_x(origin_x), .oc_base(oc_base),
        .tail_lanes(tail_lanes), .perf_csv(perf_csv), .segment_csv(segment_csv),
        .group_csv(group_csv), .readback_csv(readback_csv), .completed(completed[1])
    );
    p8g9_layer31_tile_case #(.SKIP_EMPTY_GROUP(1), .SKIP_EMPTY_COMPUTE(1), .SKIP_EMPTY_OUTPUT(0)) joint (
        .clk(clk), .launch(launch[2]), .origin_y(origin_y), .origin_x(origin_x), .oc_base(oc_base),
        .tail_lanes(tail_lanes), .perf_csv(perf_csv), .segment_csv(segment_csv),
        .group_csv(group_csv), .readback_csv(readback_csv), .completed(completed[2])
    );
    p8g9_layer31_tile_case #(.SKIP_EMPTY_GROUP(1), .SKIP_EMPTY_COMPUTE(1), .SKIP_EMPTY_OUTPUT(1)) full_skip (
        .clk(clk), .launch(launch[3]), .origin_y(origin_y), .origin_x(origin_x), .oc_base(oc_base),
        .tail_lanes(tail_lanes), .perf_csv(perf_csv), .segment_csv(segment_csv),
        .group_csv(group_csv), .readback_csv(readback_csv), .completed(completed[3])
    );

    initial begin
        #(1_100_000*CLOCK_PERIOD);
        $fatal(1, "P8-G9 top watchdog expired");
    end

    initial begin : compare
        string dir;
        bit [PLANE-1:0] seen;
        int index, valid_values;
        tile_t corner;
        if (!$value$plusargs("P7F_LAYER31_DATA_DIR=%s", dir))
            $fatal(1, "P8-G9 requires +P7F_LAYER31_DATA_DIR");
        $display("P8-G9 layer3.1.conv1 origin=(%0d,%0d) oc_base=%0d mask=0033 vectors=%s",
                 origin_y, origin_x, oc_base, dir);
        $display("P8-G9 SQUARE=1 ACT_REUSE=1 MASK_TAIL_CENTERS=1 FULL_LAYER=0");
        $display("P8-G9 skip settings (load/compute/output) B=000 C=100 D=110 E=111");
        load_vectors(dir);
        $readmemh(fixture_file(dir,"tail"),tail_reference);
        for (int lane=0; lane<LANES; lane++) begin
            if ($isunknown(tail_reference[oc_base+lane]))
                $fatal(1, "P8-G9 unknown tail reference lane=%0d", lane);
            tail_lanes[lane*32 +: 32] = tail_reference[oc_base+lane];
        end
        perf_csv = $fopen("p8g9_tile_perf.csv","w");
        segment_csv = $fopen("p8g9_segments.csv","w");
        group_csv = $fopen("p8g9_groups.csv","w");
        readback_csv = $fopen("p8g9_readback.csv","w");
        if (!perf_csv || !segment_csv || !group_csv || !readback_csv)
            $fatal(1, "P8-G9 cannot create CSV files");
        $fdisplay(perf_csv, "variant,conv,origin_y,origin_x,oc_base,pipelined_post,start_to_done,load_acks,act_loads,weight_loads,weight_writes64,activation_writes8,pad_write8,pair_req,pair_FEED,pad_feed8,prefix_int32,final_int32,post_values,sync_int8_reads,errors,empty_acks,load_cycles,start_k_cycles,wait_k_cycles,send_post_cycles,wait_post_cycles,valid_reads,tail_reads,logical_masked_nonzero8,skipped_loads,zeroed_feed_pairs,skip_load_en,skip_compute_en,bypass_groups,skipped_segments,bypass_zero_lanes,skip_output_en,skipped_groups,posted_mask,read_mask,start_to_last_read");
        $fdisplay(segment_csv, "variant,origin_y,origin_x,oc_base,segment,group_id,ct,slot,m,activation_writes8,weight_writes64,pair_FEED,group_empty,skip_payload,zeroed_feed_pairs");
        $fdisplay(group_csv, "variant,origin_y,origin_x,oc_base,group_id,group_empty,bypass_compute,load_cycles,load_acks,activation_writes8,weight_writes64,k_starts,pair_req,pair_FEED,array_enable_cycles,sum_writes,post_starts,post_writes,bypass_zero_lanes,illegal_activity,skip_entire,read_reqs,bram_reads,read_responses");
        $fdisplay(readback_csv, "variant,origin_y,origin_x,oc_base,m,lane,value,req_cycle");

        for (int v=0; v<4; v++) begin
            @(posedge clk); launch[v] = 1;
            @(posedge clk); launch[v] = 0;
            @(posedge completed[v]);
        end
        corner = {origin_y,origin_x,oc_base};
        valid_values = 0;
        seen = '0;
        for (int m=0; m<POSITIONS; m++) begin
            for (int lane=0; lane<LANES; lane++) begin
                index = m*LANES+lane;
                if (baseline.readback[index] !== skip_load.readback[index] ||
                    baseline.readback[index] !== joint.readback[index])
                    $fatal(1, "P8-G9 B/C/D mismatch m=%0d lane=%0d", m, lane);
                // E has no data for a discarded group. Only access its valid centers.
                if (valid_m(corner,m)) begin
                    if (baseline.readback[index] !== full_skip.readback[index])
                        $fatal(1, "P8-G9 B/E mismatch m=%0d lane=%0d", m, lane);
                    index = output_idx(corner,m,lane);
                    if (seen[index]) $fatal(1, "P8-G9 duplicate HWC index %0d", index);
                    seen[index] = 1;
                    valid_values++;
                end
            end
        end
        if (valid_values != 32) $fatal(1, "P8-G9 HWC count=%0d", valid_values);

        $fclose(perf_csv);
        $fclose(segment_csv);
        $fclose(group_csv);
        $fclose(readback_csv);
        $display("PASS: P8-G9 layer3.1.conv1 bottom-right Tile B/C/D/E comparison");
        $finish;
    end
endmodule
