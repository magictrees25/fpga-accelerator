`timescale 1ns / 1ps

module p8e_layer41_block_path (input logic clk, rst_n);
    import p8d_layer41_block_fixture::*;

    p8e_layer41_conv1_window_case #(.TILE_COUNT(TILES), .CAPTURE_HWC(1)) conv1 (.clk(clk), .rst_n(rst_n));
    // Keep conv2 on the P8-D block's existing P7-H path, including the raw-input shortcut.
    p8d_layer41_block_stage #(.LAYER(1), .REUSE4_CONV1(1)) conv2 (.clk(clk), .rst_n(rst_n));

    task automatic run_block(output block_timing_t timing);
        tile_t tile_info;
        timing = '0;
        for (int id = 0; id < TILES; id++) begin
            tile_info = tile_at(id);
            conv1.run_tile(id,tile_info.y,tile_info.x,tile_info.channel_base);
            timing.conv1_sum += conv1.results[id].core.cycles;
        end
        conv1.check_seen(1);
        timing.conv1_elapsed = conv2.cycles_between(conv1.first_start_edge,conv1.last_readback_edge);
        if (conv1.completed_tiles != TILES || timing.conv1_elapsed <= timing.conv1_sum ||
            timing.conv1_elapsed != conv1.results[TILES-1].last_readback_cycle)
            $fatal(1,"P8-E conv1 coverage or timing mismatch");

        // Transfer only synchronous RTL readbacks. Never feed the golden tensor to conv2.
        for (int idx = 0; idx < PLANE; idx++)
            conv2.accept_conv1_sample(idx,conv1.conv1_hwc[idx]);
        if (conv2.handoff_samples != PLANE)
            $fatal(1,"P8-E incomplete conv1 handoff got=%0d expected=%0d",conv2.handoff_samples,PLANE);
        $display("HANDOFF P8-E conv1 -> conv2: %0d live HWC bytes",conv2.handoff_samples);

        conv2.run_suite();
        conv2.check_suite(timing.conv2_sum,timing.conv2_elapsed);
        if (conv1.completed_tiles + conv2.completed_tiles != BLOCK_TILES || conv2.first_start_edge <= conv1.last_readback_edge)
            $fatal(1,"P8-E invalid residual-block coverage or layer transition");
        timing.block_elapsed = conv2.cycles_between(conv1.first_start_edge,conv2.last_readback_edge);
    endtask
endmodule


module tb_fpga_system_top_p8e_layer4_1_block;
    import p8d_layer41_block_fixture::*;

    localparam string TILES_CSV = "p8e_layer41_block_tiles.csv";
    localparam string CYCLES_CSV = "p8e_layer41_block_cycles.csv";
    logic clk = 0, rst_n = 0;
    always #(CLOCK_PERIOD/2) clk = ~clk;

    p8d_layer41_block_path #(.REUSE4_CONV1(1)) p8d (.clk(clk), .rst_n(rst_n));
    p8e_layer41_block_path p8e (.clk(clk), .rst_n(rst_n));

    task automatic write_tile_results(input int csv);
        tile_t tile_info;
        tile_stats_t d, e;
        int masked;
        for (int layer = 1; layer <= 2; layer++) begin
            for (int id = 0; id < TILES; id++) begin
                masked = 0;
                if (layer == 1) begin
                    wait (p8d.conv1.completed_tiles > id && p8e.conv1.completed_tiles > id);
                    d = p8d.conv1.results[id];
                    e = '0;
                    e.starts = p8e.conv1.results[id].core.starts;
                    e.dones = p8e.conv1.results[id].core.dones;
                    e.cycles = p8e.conv1.results[id].core.cycles;
                    e.start_cycle = p8e.conv1.results[id].start_cycle;
                    e.last_readback_cycle = p8e.conv1.results[id].last_readback_cycle;
                    e.weight_loads = p8e.conv1.results[id].core.weight_loads;
                    e.weight_writes64 = p8e.conv1.results[id].core.weight_writes64;
                    e.activation_writes8 = p8e.conv1.results[id].core.activation_writes8;
                    e.pair_feeds = p8e.conv1.results[id].core.pair_feeds;
                    e.prefixes_checked = p8e.conv1.results[id].core.prefixes_checked;
                    e.final_acc_checked = p8e.conv1.results[id].core.final_acc_checked;
                    e.valid_reads = p8e.conv1.results[id].core.valid_reads;
                    e.tail_reads = p8e.conv1.results[id].core.tail_reads;
                    masked = p8e.conv1.results[id].masked_nonzero_bytes;
                end else begin
                    wait (p8d.conv2.completed_tiles > id && p8e.conv2.completed_tiles > id);
                    d = p8d.conv2.results[id];
                    e = p8e.conv2.results[id];
                end
                if (d.weight_loads != e.weight_loads || d.weight_writes64 != e.weight_writes64 ||
                    d.pair_feeds != e.pair_feeds || d.valid_reads != e.valid_reads || d.tail_reads != e.tail_reads ||
                    d.prefixes_checked != e.prefixes_checked || d.final_acc_checked != e.final_acc_checked)
                    $fatal(1,"P8-D/P8-E conv%0d tile=%0d counts differ",layer,id);
                if (layer == 1 && (d.cycles != 131425 || e.cycles != 94561 ||
                                   d.activation_writes8 != 2*e.activation_writes8 ||
                                   d.cycles-e.cycles != d.activation_writes8-e.activation_writes8))
                    $fatal(1,"P8-D/P8-E conv1 tile=%0d differs from the isolated layer result",id);
                if (layer == 2 && d !== e)
                    $fatal(1,"P8-D/P8-E conv2 tile=%0d timing or coverage differs",id);

                tile_info = tile_at(id);
                $fdisplay(csv,"%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                          layer,id,tile_info.y,tile_info.x,tile_info.channel_base,d.cycles,e.cycles,
                          d.cycles-e.cycles,d.start_cycle,d.last_readback_cycle,e.start_cycle,e.last_readback_cycle,
                          d.activation_writes8,e.activation_writes8,e.weight_writes64,e.pair_feeds,
                          e.valid_reads,e.tail_reads,masked);
                if ((id+1)%16 == 0) begin
                    $fflush(csv);
                    $display("P8-D/P8-E block conv%0d %0d/%0d y=%0d x=%0d oc=%0d p8d=%0d p8e=%0d",
                             layer,id+1,TILES,tile_info.y,tile_info.x,tile_info.channel_base,d.cycles,e.cycles);
                end
            end
        end
    endtask

    task automatic cycle_row(input int csv, input string metric, input int d, e);
        $fdisplay(csv,"%s,%0d,%0d,%0d,%0.6f",metric,d,e,d-e,100.0*(d-e)/d);
        $display("PERF P8-D/P8-E block %s p8d=%0d p8e=%0d saved=%0d reduction_pct=%0.4f",
                 metric,d,e,d-e,100.0*(d-e)/d);
    endtask

    initial begin : compare_paths
        string dir;
        int tiles_csv, cycles_csv, d_gap, e_gap, saved;
        block_timing_t d, e;
        if (!$value$plusargs("P7H_LAYER41_DATA_DIR=%s",dir)) dir = "reference/p7h_layer4_1";
        load_vectors(dir);
        p8d_layer41_conv1_8tiles_fixture::load_vectors(dir);
        tiles_csv = $fopen(TILES_CSV,"w");
        if (!tiles_csv) $fatal(1,"P8-E cannot create %s",TILES_CSV);
        $fdisplay(tiles_csv,"%s",{"conv,tile,origin_y,origin_x,channel_base,p8d_cycles,p8e_cycles,cycles_saved,",
                                  "p8d_start,p8d_last_readback,p8e_start,p8e_last_readback,",
                                  "p8d_activation_writes8,p8e_activation_writes8,weight_writes64,pair_FEED,",
                                  "valid_reads,tail_reads,p8e_masked_nonzero8"});
        repeat (4) @(negedge clk);
        rst_n = 1;
        fork
            p8d.run_block(d);
            p8e.run_block(e);
            write_tile_results(tiles_csv);
        join
        $fclose(tiles_csv);

        for (int idx = 0; idx < PLANE; idx++) begin
            if ($isunknown(p8d.conv1.conv1_hwc[idx]) || p8d.conv1.conv1_hwc[idx] !== p8e.conv1.conv1_hwc[idx])
                $fatal(1,"P8-D/P8-E live conv1 handoff differs at HWC index %0d",idx);
        end
        d_gap = int'(d.block_elapsed)-int'(d.conv1_elapsed)-int'(d.conv2_elapsed);
        e_gap = int'(e.block_elapsed)-int'(e.conv1_elapsed)-int'(e.conv2_elapsed);
        saved = int'(d.conv1_sum)-int'(e.conv1_sum);
        if (d.conv2_sum != e.conv2_sum || d.conv2_elapsed != e.conv2_elapsed || d_gap <= 0 || d_gap != e_gap ||
            int'(d.conv1_elapsed)-int'(e.conv1_elapsed) != saved || int'(d.block_elapsed)-int'(e.block_elapsed) != saved)
            $fatal(1,"P8-D/P8-E block timing mismatch conv1_saved=%0d p8d_gap=%0d p8e_gap=%0d",saved,d_gap,e_gap);

        cycles_csv = $fopen(CYCLES_CSV,"w");
        if (!cycles_csv) $fatal(1,"P8-E cannot create %s",CYCLES_CSV);
        $fdisplay(cycles_csv,"metric,p8d_cycles,p8e_cycles,cycles_saved,reduction_pct");
        cycle_row(cycles_csv,"conv1_sum_start_to_done",d.conv1_sum,e.conv1_sum);
        cycle_row(cycles_csv,"conv1_first_start_to_last_readback",d.conv1_elapsed,e.conv1_elapsed);
        cycle_row(cycles_csv,"conv1_to_conv2_gap",d_gap,e_gap);
        cycle_row(cycles_csv,"conv2_sum_start_to_done",d.conv2_sum,e.conv2_sum);
        cycle_row(cycles_csv,"conv2_first_start_to_last_readback",d.conv2_elapsed,e.conv2_elapsed);
        cycle_row(cycles_csv,"conv1_first_start_to_conv2_last_readback",d.block_elapsed,e.block_elapsed);
        $fclose(cycles_csv);
        $display("PASS: P8-D/P8-E layer4.1 residual block 512-tile comparison");
        $finish;
    end
endmodule
