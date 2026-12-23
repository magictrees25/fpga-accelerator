`timescale 1ns / 1ps

module tb_fpga_system_top_p8e_layer4_1_conv1_full;
    import p8d_layer41_conv1_full_fixture::*;

    typedef struct packed {
        int baseline_cycles, candidate_cycles, baseline_act, candidate_act;
        int weights, feeds, acks, empty_acks, masked, prefixes, final_acc, valid_reads, tail_reads;
    } full_stats_t;

    logic clk = 0, rst_n = 0;
    always #(CLOCK_PERIOD/2) clk = ~clk;

    p8d_layer41_conv1_full_case #(.REUSE4(1)) reuse4 (.clk(clk), .rst_n(rst_n));
    p8e_layer41_conv1_window_case #(.TILE_COUNT(TILES)) window_reuse4 (.clk(clk), .rst_n(rst_n));

    task automatic run_window_suite;
        tile_t tile_info;
        for (int id = 0; id < TILES; id++) begin
            tile_info = tile_at(id);
            window_reuse4.run_tile(id,tile_info.y,tile_info.x,tile_info.channel_base);
        end
    endtask

    task automatic compare_tiles(input int csv, output full_stats_t total);
        tile_t tile_info;
        tile_stats_t b;
        int c_cycles, c_act, c_weight, c_feeds, c_valid, c_tail, saved;
        total = '0;
        for (int id = 0; id < TILES; id++) begin
            // A Tile becomes visible here after its last output has been checked.
            wait (reuse4.completed_tiles > id && window_reuse4.completed_tiles > id);
            tile_info = tile_at(id);
            b = reuse4.results[id];
            c_cycles = int'(window_reuse4.results[id].core.cycles);
            c_act = int'(window_reuse4.results[id].core.activation_writes8);
            c_weight = int'(window_reuse4.results[id].core.weight_writes64);
            c_feeds = int'(window_reuse4.results[id].core.pair_feeds);
            c_valid = int'(window_reuse4.results[id].core.valid_reads);
            c_tail = int'(window_reuse4.results[id].core.tail_reads);
            saved = int'(b.cycles) - c_cycles;
            if (b.cycles != 131425 || b.weight_writes64 != c_weight || b.pair_feeds != c_feeds ||
                b.valid_reads != c_valid || b.tail_reads != c_tail ||
                saved != int'(b.activation_writes8)-c_act)
                $fatal(1,"P8-E full Tile %0d timing or coverage mismatch y=%0d x=%0d oc=%0d p8d=%0d p8e=%0d write_delta=%0d",
                       id,tile_info.y,tile_info.x,tile_info.channel_base,b.cycles,c_cycles,int'(b.activation_writes8)-c_act);

            $fdisplay(csv,"%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                      id,tile_info.y,tile_info.x,tile_info.channel_base,b.cycles,c_cycles,saved,
                      b.start_cycle,b.last_readback_cycle,window_reuse4.results[id].start_cycle,window_reuse4.results[id].last_readback_cycle,
                      b.activation_writes8,c_act,b.weight_writes64,c_weight,b.pair_feeds,c_feeds,
                      window_reuse4.results[id].acks,window_reuse4.results[id].empty_acks,
                      window_reuse4.results[id].masked_nonzero_bytes,c_valid,c_tail,
                      window_reuse4.results[id].core.prefixes_checked,window_reuse4.results[id].core.final_acc_checked);
            total.baseline_cycles += int'(b.cycles);
            total.candidate_cycles += c_cycles;
            total.baseline_act += int'(b.activation_writes8);
            total.candidate_act += c_act;
            total.weights += c_weight;
            total.feeds += c_feeds;
            total.acks += int'(window_reuse4.results[id].acks);
            total.empty_acks += int'(window_reuse4.results[id].empty_acks);
            total.masked += int'(window_reuse4.results[id].masked_nonzero_bytes);
            total.prefixes += int'(window_reuse4.results[id].core.prefixes_checked);
            total.final_acc += int'(window_reuse4.results[id].core.final_acc_checked);
            total.valid_reads += c_valid;
            total.tail_reads += c_tail;
            if ((id+1)%16 == 0) begin
                $fflush(csv);
                $display("P8-D/P8-E full %0d/%0d y=%0d x=%0d oc=%0d p8d_cycles=%0d p8e_cycles=%0d",
                         id+1,TILES,tile_info.y,tile_info.x,tile_info.channel_base,b.cycles,c_cycles);
            end
        end
    endtask

    initial begin : compare_schedules
        string dir;
        int csv, candidate_elapsed, saved;
        int unsigned baseline_sum, baseline_elapsed;
        full_stats_t total;
        if (!$value$plusargs("P7H_LAYER41_DATA_DIR=%s",dir)) dir = "reference/p7h_layer4_1";
        load_vectors(dir);
        p8d_layer41_conv1_8tiles_fixture::load_vectors(dir);

        csv = $fopen("p8e_layer41_conv1_full.csv","w");
        if (!csv) $fatal(1,"P8-E cannot create p8e_layer41_conv1_full.csv");
        $fdisplay(csv,"%s",{"tile,origin_y,origin_x,channel_base,p8d_cycles,p8e_cycles,cycles_saved,",
                            "p8d_start,p8d_last_readback,p8e_start,p8e_last_readback,",
                            "p8d_activation_writes8,p8e_activation_writes8,p8d_weight_writes64,p8e_weight_writes64,",
                            "p8d_pair_FEED,p8e_pair_FEED,p8e_acks,p8e_empty_acks,p8e_masked_nonzero8,",
                            "valid_reads,tail_reads,prefix_int32,final_int32"});
        repeat (4) @(negedge clk);
        rst_n = 1;
        fork
            reuse4.run_suite();
            run_window_suite();
            compare_tiles(csv,total);
        join
        $fclose(csv);

        reuse4.check_suite(baseline_sum,baseline_elapsed);
        window_reuse4.check_seen(1);
        candidate_elapsed = int'(window_reuse4.results[TILES-1].last_readback_cycle);
        saved = total.baseline_cycles-total.candidate_cycles;
        if (total.baseline_cycles != baseline_sum || total.valid_reads != VALID_READS ||
            total.tail_reads != SYNC_READS-VALID_READS || total.final_acc != SYNC_READS ||
            total.prefixes != (CHUNKS-1)*SYNC_READS || total.acks != TILES*SEGMENTS ||
            candidate_elapsed <= total.candidate_cycles || int'(baseline_elapsed)-candidate_elapsed != saved)
            $fatal(1,"P8-E full totals mismatch valid=%0d tail=%0d prefix=%0d final=%0d acks=%0d p8d_elapsed=%0d p8e_elapsed=%0d",
                   total.valid_reads,total.tail_reads,total.prefixes,total.final_acc,total.acks,baseline_elapsed,candidate_elapsed);
        $display("TOTAL P8-E full tiles=%0d valid_INT8=%0d tail_reads=%0d prefix_INT32=%0d final_INT32=%0d sync_reads=%0d acks=%0d empty_acks=%0d masked_nonzero8=%0d",
                 TILES,total.valid_reads,total.tail_reads,total.prefixes,total.final_acc,total.valid_reads+total.tail_reads,
                 total.acks,total.empty_acks,total.masked);
        $display("PERF P8-D/P8-E full sum_start_to_done p8d=%0d p8e=%0d saved=%0d reduction_pct=%0.4f",
                 total.baseline_cycles,total.candidate_cycles,saved,100.0*saved/total.baseline_cycles);
        $display("PERF P8-D/P8-E full first_start_to_last_readback p8d=%0d p8e=%0d saved=%0d",
                 baseline_elapsed,candidate_elapsed,int'(baseline_elapsed)-candidate_elapsed);
        $display("PERF P8-E full activation_writes8=%0d->%0d weight_writes64=%0d pair_FEED=%0d report=p8e_layer41_conv1_full.csv",
                 total.baseline_act,total.candidate_act,total.weights,total.feeds);
        $display("PASS: P8-D/P8-E layer4.1.conv1 full 256-tile comparison");
        $finish;
    end
endmodule
