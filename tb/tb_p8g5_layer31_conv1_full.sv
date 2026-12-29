`timescale 1ns / 1ps

// One continuous P8-F host sweep per reuse layout. Each DUT receives its own reset.
module tb_p8g5_layer31_conv1_full;
    import p8f_layer31_fixture::*;
    import p8f_layer31_tile_perf::*;
    localparam int GRID = (SIDE+TILE-1)/TILE, OC_GROUPS = CHANNELS/LANES;
    localparam int TILES = GRID*GRID*OC_GROUPS;

    logic clk = 0;
    always #(CLOCK_PERIOD/2) clk = ~clk;

    int origin_y, origin_x, oc_base;
    int perf_csv, segment_csv, readback_csv, cycles_csv;
    logic signed [31:0] tail_reference[0:2*CHANNELS-1];
    logic [255:0] tail_lanes;
    logic launch_baseline = 0, launch_square = 0;
    wire baseline_done, square_done;
    perf_t a, b;
    p8g1_layer31_tile_case #(.FULL_LAYER(1), .MASK_TAIL_CENTERS(1), .SQUARE(0)) baseline (
        .clk(clk), .launch(launch_baseline), .origin_y(origin_y), .origin_x(origin_x), .oc_base(oc_base),
        .tail_lanes(tail_lanes), .segment_csv(segment_csv), .readback_csv(readback_csv),
        .completed(baseline_done), .result(a)
    );
    p8g1_layer31_tile_case #(.FULL_LAYER(1), .MASK_TAIL_CENTERS(1), .SQUARE(1)) square (
        .clk(clk), .launch(launch_square), .origin_y(origin_y), .origin_x(origin_x), .oc_base(oc_base),
        .tail_lanes(tail_lanes), .segment_csv(segment_csv), .readback_csv(readback_csv),
        .completed(square_done), .result(b)
    );

    bit seen[0:1][0:PLANE-1];
    logic signed [31:0] baseline_hwc[0:PLANE-1];
    int sum_cycles[0:1], span[0:1], writes[0:1], valid_count[0:1], tail_count[0:1];

    task automatic report_cycles(input string metric, input int before_cycles, after_cycles);
        int saved;
        saved = before_cycles - after_cycles;
        $fdisplay(cycles_csv, "%s,%0d,%0d,%0d,%.6f,%.6f", metric, before_cycles, after_cycles,
                  saved, 100.0*saved/before_cycles, real'(before_cycles)/real'(after_cycles));
        $display("PERF P8-G5 measured %s 1x4=%0d 2x2=%0d saved_cycles=%0d reduction_pct=%.6f speedup=%.6f",
                 metric, before_cycles, after_cycles, saved, 100.0*saved/before_cycles,
                 real'(before_cycles)/real'(after_cycles));
    endtask

    initial begin
        #((2*TILES*250_000 + 100_000)*CLOCK_PERIOD);
        $fatal(1, "P8-G5 sweep watchdog expired");
    end

    initial begin : sweep
        string dir, variant;
        perf_t s;
        time first_start, accepted, last_read;
        int start_cycle, last_cycle, idx;
        logic [15:0] mask;
        logic signed [31:0] actual;

        if (!$value$plusargs("P7F_LAYER31_DATA_DIR=%s", dir))
            $fatal(1, "P8-G5 requires +P7F_LAYER31_DATA_DIR");
        $display("P8-G5 layer3.1.conv1 vectors=%s tiles_per_variant=%0d", dir, TILES);
        load_vectors(dir);
        $readmemh(fixture_file(dir,"tail"), tail_reference);
        for (int oc=0; oc<CHANNELS; oc++)
            if ($isunknown(tail_reference[oc])) $fatal(1, "P8-G5 missing tail channel %0d", oc);

        perf_csv = $fopen("p8g5_layer31_conv1_full.csv", "w");
        cycles_csv = $fopen("p8g5_layer31_conv1_full_cycles.csv", "w");
        segment_csv = $fopen("p8g5_segments.csv", "w");
        readback_csv = $fopen("p8g5_readback.csv", "w");
        if (!perf_csv || !cycles_csv || !segment_csv || !readback_csv)
            $fatal(1, "P8-G5 cannot create CSV files");
        $fdisplay(perf_csv, "%s", {"variant,tile,origin_y,origin_x,oc_base,mask,start_cycle,start_to_done,last_readback_cycle,",
                 "load_acks,act_loads,weight_loads,weight_writes64,activation_writes8,pad_write8,pair_req,pair_FEED,",
                 "pad_feed8,prefix_int32,final_int32,post_values,sync_int8_reads,errors,empty_acks,load_cycles,",
                 "start_k_cycles,wait_k_cycles,send_post_cycles,wait_post_cycles,valid_reads,tail_reads,masked_nonzero8"});
        $fdisplay(cycles_csv, "metric,reuse_1x4,reuse_2x2,saved_cycles,reduction_pct,speedup");
        $fdisplay(segment_csv, "variant,origin_y,origin_x,oc_base,segment,group_id,ct,slot,m,activation_writes8,weight_writes64,pair_FEED");
        $fdisplay(readback_csv, "variant,origin_y,origin_x,oc_base,m,lane,value");

        for (int v=0; v<2; v++) begin
            variant = v == 0 ? "reuse_1x4" : "reuse_2x2";
            sum_cycles[v] = 0;
            span[v] = 0;
            writes[v] = 0;
            valid_count[v] = 0;
            tail_count[v] = 0;
            for (int id=0; id<TILES; id++) begin
                origin_y = (id/(GRID*OC_GROUPS))*TILE;
                origin_x = ((id/OC_GROUPS)%GRID)*TILE;
                oc_base = (id%OC_GROUPS)*LANES;
                for (int lane=0; lane<LANES; lane++)
                    tail_lanes[lane*32 +: 32] = tail_reference[oc_base+lane];

                @(posedge clk);
                if (v == 0) launch_baseline = 1;
                else launch_square = 1;
                @(posedge clk);
                if (v == 0) begin
                    launch_baseline = 0;
                    @(posedge baseline_done);
                    #1;
                    s = a;
                    accepted = baseline.accepted;
                    last_read = baseline.last_read_edge;
                    mask = baseline.expected_mask;
                end else begin
                    launch_square = 0;
                    @(posedge square_done);
                    #1;
                    s = b;
                    accepted = square.accepted;
                    last_read = square.last_read_edge;
                    mask = square.expected_mask;
                end

                // Sampled clock edges, excluding the #2 read-data settling delay.
                if (id == 0) first_start = accepted;
                if (accepted < first_start || last_read <= accepted + s.start_to_done*CLOCK_PERIOD ||
                    (accepted-first_start)%CLOCK_PERIOD != 0 || (last_read-first_start)%CLOCK_PERIOD != 0)
                    $fatal(1, "P8-G5 %s invalid edge timestamps tile=%0d", variant, id);
                start_cycle = int'((accepted-first_start)/CLOCK_PERIOD);
                last_cycle = int'((last_read-first_start)/CLOCK_PERIOD);
                if (id != 0 && start_cycle <= span[v])
                    $fatal(1, "P8-G5 %s overlapping Tiles at %0d", variant, id);
                span[v] = last_cycle;
                sum_cycles[v] += s.start_to_done;
                writes[v] += s.activation_writes8;
                valid_count[v] += s.valid_reads;
                tail_count[v] += s.tail_reads;

                // Check every physical read in the shared driver, then assemble only valid HWC positions.
                for (int m=0; m<POSITIONS; m++) begin
                    if (mask[m] !== (origin_y+m/TILE < SIDE && origin_x+m%TILE < SIDE))
                        $fatal(1, "P8-G5 %s bad mask tile=%0d m=%0d", variant, id, m);
                    if (mask[m]) begin
                        for (int lane=0; lane<LANES; lane++) begin
                            idx = ((origin_y+m/TILE)*SIDE + origin_x+m%TILE)*CHANNELS + oc_base+lane;
                            actual = v == 0 ? baseline.readback[m*LANES+lane] : square.readback[m*LANES+lane];
                            if (seen[v][idx] || $isunknown(golden[idx]) || actual !== golden[idx])
                                $fatal(1, "P8-G5 %s duplicate or incorrect HWC index %0d", variant, idx);
                            seen[v][idx] = 1;
                            if (v == 0) baseline_hwc[idx] = actual;
                            else if (actual !== baseline_hwc[idx])
                                $fatal(1, "P8-G5 reuse mismatch at HWC index %0d", idx);
                        end
                    end
                end
                $fdisplay(perf_csv, "%s,%0d,%0d,%0d,%0d,%04h,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,0,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                          variant, id, origin_y, origin_x, oc_base, mask, start_cycle, s.start_to_done, last_cycle,
                          s.load_acks, s.act_loads, s.weight_loads, s.weight_writes64, s.activation_writes8,
                          s.pad_write8, s.pair_reqs, s.pair_feeds, s.pad_feed8, s.prefixes_checked,
                          s.final_acc_checked, s.post_values, s.sync_reads, s.empty_acks, s.load_cycles,
                          s.start_k_cycles, s.wait_k_cycles, s.send_post_cycles, s.wait_post_cycles,
                          s.valid_reads, s.tail_reads, s.masked_nonzero_bytes);
                if ((id+1)%OC_GROUPS == 0) begin
                    $fflush(perf_csv);
                    $fflush(segment_csv);
                    $display("P8-G5 %s tiles=%0d/%0d origin=(%0d,%0d) last_readback_cycle=%0d",
                             variant, id+1, TILES, origin_y, origin_x, last_cycle);
                end
            end
            for (int i=0; i<PLANE; i++)
                if (!seen[v][i]) $fatal(1, "P8-G5 %s missing HWC index %0d", variant, i);
            if (valid_count[v] != PLANE || tail_count[v] != TILES*POSITIONS*LANES-PLANE)
                $fatal(1, "P8-G5 %s invalid read coverage", variant);
            $display("P8-G5 %s valid=%0d tail=%0d activation_writes8=%0d",
                     variant, valid_count[v], tail_count[v], writes[v]);
        end
        report_cycles("sum_start_to_done", sum_cycles[0], sum_cycles[1]);
        report_cycles("first_start_to_last_readback", span[0], span[1]);
        $display("PERF P8-G5 measured saved_bytes=%0d extra_cost=%0d",
                 writes[0]-writes[1], (writes[0]-writes[1])-(sum_cycles[0]-sum_cycles[1]));
        $fclose(perf_csv);
        $fclose(segment_csv);
        $fclose(readback_csv);
        $fclose(cycles_csv);
        $display("PASS: P8-G5 layer3.1.conv1 full 512-tile 1x4 vs 2x2 comparison");
        $finish;
    end
endmodule
