`timescale 1ns / 1ps

// Each comparison starts from reset and uses one conv1 Tile and one output channel group.
module tb_p8g2_layer31_tile_perf #(parameter bit CORNER_ONLY = 1'b0);
    import p8f_layer31_fixture::*;
    import p8f_layer31_tile_perf::*;
    localparam string EXPERIMENT = CORNER_ONLY ? "P8-G4" : "P8-G2";
    localparam int CASES = CORNER_ONLY ? 2 : 6;
    logic clk = 0;
    always #(CLOCK_PERIOD/2) clk = ~clk;

    int origin_y, origin_x, oc_base;
    logic signed [31:0] tail_reference[0:2*CHANNELS-1];
    logic [255:0] tail_lanes;
    int perf_csv, segment_csv, readback_csv;
    logic launch_baseline = 0, launch_square = 0;
    wire baseline_done, square_done;
    perf_t a, b;
    p8g1_layer31_tile_case #(.SQUARE(1'b0), .MASK_TAIL_CENTERS(1'b1)) baseline (
        .clk(clk), .launch(launch_baseline), .origin_y(origin_y), .origin_x(origin_x), .oc_base(oc_base),
        .tail_lanes(tail_lanes),
        .segment_csv(segment_csv), .readback_csv(readback_csv), .completed(baseline_done), .result(a)
    );
    p8g1_layer31_tile_case #(.SQUARE(1'b1), .MASK_TAIL_CENTERS(1'b1)) square (
        .clk(clk), .launch(launch_square), .origin_y(origin_y), .origin_x(origin_x), .oc_base(oc_base),
        .tail_lanes(tail_lanes),
        .segment_csv(segment_csv), .readback_csv(readback_csv), .completed(square_done), .result(b)
    );
    task automatic report(input string variant, input perf_t s);
        $display("%s %s cycles=%0d act=%0d pad_write=%0d pad_feed=%0d masked_nonzero=%0d valid=%0d tail=%0d",
                 EXPERIMENT, variant, s.start_to_done, s.activation_writes8, s.pad_write8, s.pad_feed8,
                 s.masked_nonzero_bytes, s.valid_reads, s.tail_reads);
        $display("%s %s LOAD=%0d START_K=%0d WAIT_K=%0d SEND_POST=%0d WAIT_POST=%0d",
                 EXPERIMENT, variant, s.load_cycles, s.start_k_cycles, s.wait_k_cycles, s.send_post_cycles, s.wait_post_cycles);
        $fdisplay(perf_csv, "%s,1,%0d,%0d,%0d,1,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,0,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                  variant, origin_y, origin_x, oc_base, s.start_to_done,
                  s.load_acks, s.act_loads, s.weight_loads, s.weight_writes64, s.activation_writes8,
                  s.pad_write8, s.pair_reqs, s.pair_feeds, s.pad_feed8, s.prefixes_checked,
                  s.final_acc_checked, s.post_values, s.sync_reads, s.empty_acks, s.load_cycles,
                  s.start_k_cycles, s.wait_k_cycles, s.send_post_cycles, s.wait_post_cycles,
                  s.valid_reads, s.tail_reads, s.masked_nonzero_bytes);
    endtask

    initial begin
        // Two runs per case, each with its own 250,000-cycle timeout.
        #((2*CASES*250_000 + 100_000)*CLOCK_PERIOD);
        $fatal(1, "%s top watchdog expired", EXPERIMENT);
    end

    initial begin
        string dir;
        logic [15:0] physical_mask;
        int saved, bytes_saved;
        if (!$value$plusargs("P7F_LAYER31_DATA_DIR=%s",dir))
            $fatal(1, "%s requires +P7F_LAYER31_DATA_DIR", EXPERIMENT);
        $display("%s vectors=%s", EXPERIMENT, dir);
        load_vectors(dir);
        // Read the reference into a local array, then pass the selected eight lanes explicitly.
        $readmemh(fixture_file(dir,"tail"),tail_reference);
        for (int oc=0; oc<CHANNELS; oc++) begin
            if ($isunknown(tail_reference[oc]))
                $fatal(1, "%s unknown tail.mem reference at conv1 channel %0d", EXPERIMENT, oc);
        end
        if (CORNER_ONLY) begin
            perf_csv = $fopen("p8g4_tile_perf.csv","w");
            segment_csv = $fopen("p8g4_segments.csv","w");
            readback_csv = $fopen("p8g4_readback.csv","w");
        end else begin
            perf_csv = $fopen("p8g2_tile_perf.csv","w");
            segment_csv = $fopen("p8g2_segments.csv","w");
            readback_csv = $fopen("p8g2_readback.csv","w");
        end
        if (!perf_csv || !segment_csv || !readback_csv)
            $fatal(1, "%s cannot create CSV files", EXPERIMENT);
        $fdisplay(perf_csv,"variant,conv,origin_y,origin_x,oc_base,pipelined_post,start_to_done,load_acks,act_loads,weight_loads,weight_writes64,activation_writes8,pad_write8,pair_req,pair_FEED,pad_feed8,prefix_int32,final_int32,post_values,sync_int8_reads,errors,empty_acks,load_cycles,start_k_cycles,wait_k_cycles,send_post_cycles,wait_post_cycles,valid_reads,tail_reads,masked_nonzero8");
        $fdisplay(segment_csv, "variant,origin_y,origin_x,oc_base,segment,group_id,ct,slot,m,activation_writes8,weight_writes64,pair_FEED");
        $fdisplay(readback_csv, "variant,origin_y,origin_x,oc_base,m,lane,value");

        // Each origin is run once with the first channel group and once with the last.
        for (int id=0; id<CASES; id++) begin
            if (CORNER_ONLY) begin
                // Only physical centers 0, 1, 4 and 5 are in the image.
                origin_y = LAST_ORIGIN;
                origin_x = LAST_ORIGIN;
                physical_mask = 16'h0033;
            end else begin
                case (id/2)
                    0: begin origin_y = 4;  origin_x = 4;  physical_mask = 16'hffff; end
                    1: begin origin_y = 4;  origin_x = 12; physical_mask = 16'h3333; end
                    2: begin origin_y = 12; origin_x = 4;  physical_mask = 16'h00ff; end
                endcase
            end
            oc_base = (id%2)*(CHANNELS-LANES);
            for (int lane=0; lane<LANES; lane++)
                tail_lanes[lane*32 +: 32] = tail_reference[oc_base+lane];
            $display("%s tail reference oc_base=%0d lanes=%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                     EXPERIMENT, oc_base, tail_reference[oc_base], tail_reference[oc_base+1],
                     tail_reference[oc_base+2], tail_reference[oc_base+3],
                     tail_reference[oc_base+4], tail_reference[oc_base+5],
                     tail_reference[oc_base+6], tail_reference[oc_base+7]);
            $display("%s layer3.1.conv1 origin=(%0d,%0d) oc_base=%0d mask=%h",
                     EXPERIMENT, origin_y, origin_x, oc_base, physical_mask);
            @(posedge clk);
            launch_baseline = 1;
            @(posedge clk); launch_baseline = 0;
            @(posedge baseline_done);
            @(posedge clk);
            launch_square = 1;
            @(posedge clk); launch_square = 0;
            @(posedge square_done);
            if (baseline.expected_mask !== physical_mask || square.expected_mask !== physical_mask ||
                a.valid_reads != b.valid_reads || a.tail_reads != b.tail_reads ||
                a.masked_nonzero_bytes != b.masked_nonzero_bytes || a.pad_feed8 != b.pad_feed8)
                $fatal(1, "%s inconsistent mask or FEED counts at (%0d,%0d) oc_base=%0d",
                       EXPERIMENT, origin_y, origin_x, oc_base);
            if (CORNER_ONLY && (a.valid_reads != 32 || a.tail_reads != 96))
                $fatal(1, "P8-G4 wrong corner coverage valid=%0d tail=%0d", a.valid_reads, a.tail_reads);
            for (int i=0; i<POSITIONS*LANES; i++) begin
                if (baseline.readback[i] !== square.readback[i])
                    $fatal(1, "%s mismatch m=%0d lane=%0d 1x4=%0d 2x2=%0d",
                           EXPERIMENT, i/LANES, i%LANES, baseline.readback[i], square.readback[i]);
            end
            report("reuse_1x4",a);
            report("reuse_2x2",b);
            $fflush(perf_csv);
            saved = int'(a.start_to_done) - int'(b.start_to_done);
            bytes_saved = int'(a.activation_writes8) - int'(b.activation_writes8);
            $display("PERF %s measured saved_bytes=%0d saved_cycles=%0d extra_cost=%0d",
                     EXPERIMENT, bytes_saved, saved, bytes_saved-saved);
        end

        $fclose(perf_csv);
        $fclose(segment_csv);
        $fclose(readback_csv);
        if (CORNER_ONLY)
            $display("PASS: P8-G4 layer3.1.conv1 two bottom-right Tile comparisons");
        else
            $display("PASS: P8-G2 layer3.1.conv1 six single-Tile comparisons");
        $finish;
    end
endmodule
