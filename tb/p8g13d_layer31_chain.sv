`timescale 1ns / 1ps

// Network adapter for a single G9 schedule. One instance per VCS process.
// P7-M supplies parameters and oracles. Only the layer3.0 driver may fill X.
module p8g13d_layer31_chain #(
    parameter bit SKIP = 0
) (
    input logic clk
);
    import p8g13a_conv2_fixture::*;
    localparam string PATH_NAME = SKIP ? "G_EE" : "G_BB";

    bit vectors_ready = 0, chain_done = 0, run_block = 0;
    int chain_samples = 0;
    logic signed [7:0] reference_x[0:PLANE-1], chain_input[0:PLANE-1];
    logic signed [31:0] tail_values[0:2*CHANNELS-1];
    bit input_seen[0:PLANE-1];
    int perf1, segments1, groups1, reads1, cycles1;
    int perf2, segments2, groups2, reads2, cycles2, post2;
    int handoff_csv, block_csv;
    wire finished;

    p8g13c_layer31_block_case #(
        .SKIP(SKIP), .EXPECTED_NONZERO_SKIP(22213), .EXPECTED_SHORTCUT_CHANGES(13737)
    ) active_block (
        .clk(clk), .run_block(run_block), .finished(finished),
        .perf1(perf1), .segments1(segments1), .groups1(groups1), .reads1(reads1), .cycles1(cycles1),
        .perf2(perf2), .segments2(segments2), .groups2(groups2), .reads2(reads2), .cycles2(cycles2),
        .post2(post2), .handoff_csv(handoff_csv), .block_csv(block_csv)
    );
    wire rst_n = active_block.conv1.rst_n;
    wire [63:0] first_start = active_block.conv1.first_start;
    wire [63:0] last_read_edge = active_block.conv2.previous_last_read;
    wire [31:0] chain_tiles = active_block.conv1.tile_id + active_block.conv2.tile_id;
    wire [31:0] conv1_valid = active_block.mid_count;
    wire [31:0] conv2_valid = active_block.final_count;

    task automatic accept_chain_sample(input int index, input logic signed [7:0] sample);
        if (!vectors_ready || run_block || chain_done || rst_n !== 1'b0 ||
            index < 0 || index >= PLANE || index != chain_samples)
            $fatal(1, "P8-G13d %s invalid layer3.0 -> layer3.1 index=%0d next=%0d",
                   PATH_NAME, index, chain_samples);
        if (input_seen[index] || $isunknown(sample) || sample !== reference_x[index])
            $fatal(1, "P8-G13d %s layer3.1 X mismatch HWC=%0d got=%0d expected=%0d",
                   PATH_NAME, index, sample, reference_x[index]);
        chain_input[index] = sample;
        p8f_layer31_fixture::input_q[index] = sample;
        shortcut_q[index] = sample;
        input_seen[index] = 1;
        chain_samples++;
    endtask

    function automatic logic signed [7:0] get_chain_sample(input int index);
        if (!chain_done || index < 0 || index >= PLANE)
            $fatal(1, "P8-G13d %s invalid layer3.1 output request HWC=%0d", PATH_NAME, index);
        if (!active_block.final_seen[index] || $isunknown(active_block.final_actual[index]))
            $fatal(1, "P8-G13d %s missing Y at HWC=%0d", PATH_NAME, index);
        return active_block.final_actual[index];
    endfunction

    function automatic int open_csv(input string name, header);
        int fd;
        fd = $fopen({"p8g13d_", name, ".csv"}, "w");
        if (!fd) $fatal(1, "P8-G13d cannot create %s", name);
        $fdisplay(fd, "%s", header);
        return fd;
    endfunction

    task automatic report_planes;
        int mid_fd, final_fd;
        mid_fd = $fopen("conv1_hwc.mem", "w");
        final_fd = $fopen("conv2_hwc.mem", "w");
        if (!mid_fd || !final_fd) $fatal(1, "P8-G13d cannot create HWC exports");
        for (int i=0; i<PLANE; i++) begin
            if (!input_seen[i] || !active_block.mid_seen[i] || !active_block.input_seen[i] ||
                !active_block.final_seen[i] || $isunknown({chain_input[i],active_block.mid_actual[i],
                                                           active_block.final_actual[i]}) ||
                chain_input[i] !== p8f_layer31_fixture::input_q[i] || chain_input[i] !== shortcut_q[i] ||
                active_block.mid_actual[i] !== input_q[i])
                $fatal(1, "P8-G13d %s incomplete X/M/Y at HWC=%0d", PATH_NAME, i);
            $fdisplay(mid_fd, "%02h", active_block.mid_actual[i]);
            $fdisplay(final_fd, "%02h", active_block.final_actual[i]);
        end
        $fclose(mid_fd);
        $fclose(final_fd);
    endtask

    initial begin : drive_layer31
        string dir;
        if (!$value$plusargs("P7M_LAYER31_DATA_DIR=%s", dir))
            $fatal(1, "P8-G13d missing P7M_LAYER31_DATA_DIR");
        p8f_layer31_fixture::load_vectors(dir);
        // Retain X solely for checking. Invalidate every live input until its producer supplies it.
        for (int i=0; i<PLANE; i++) begin
            reference_x[i] = p8f_layer31_fixture::input_q[i];
            if ($isunknown(reference_x[i])) $fatal(1, "P8-G13d unknown X reference HWC=%0d", i);
            p8f_layer31_fixture::input_q[i] = 'x;
            shortcut_q[i] = 'x;
            input_q[i] = 'x;
        end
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
        perf1 = open_csv("conv1_tile_perf",
                       "variant,conv,origin_y,origin_x,oc_base,pipelined_post,start_to_done,load_acks,act_loads,weight_loads,weight_writes64,activation_writes8,pad_write8,pair_req,pair_FEED,pad_feed8,prefix_int32,final_int32,post_values,sync_int8_reads,errors,empty_acks,load_cycles,start_k_cycles,wait_k_cycles,send_post_cycles,wait_post_cycles,valid_reads,tail_reads,logical_masked_nonzero8,skipped_loads,zeroed_feed_pairs,skip_load_en,skip_compute_en,bypass_groups,skipped_segments,bypass_zero_lanes,skip_output_en,skipped_groups,posted_mask,read_mask,start_to_last_read,tile,mask,start_cycle,last_readback_cycle,gap_cycles,reset_releases,written_before,written_after,stale_word_mask,stale_hits");
        segments1 = open_csv("conv1_segments",
                       "variant,origin_y,origin_x,oc_base,segment,group_id,ct,slot,m,activation_writes8,weight_writes64,pair_FEED,group_empty,skip_payload,zeroed_feed_pairs");
        groups1 = open_csv("conv1_groups",
                       "variant,origin_y,origin_x,oc_base,group_id,group_empty,bypass_compute,load_cycles,load_acks,activation_writes8,weight_writes64,k_starts,pair_req,pair_FEED,array_enable_cycles,sum_writes,post_starts,post_writes,bypass_zero_lanes,illegal_activity,skip_entire,read_reqs,bram_reads,read_responses");
        reads1 = open_csv("conv1_readback",
                       "variant,origin_y,origin_x,oc_base,m,lane,value,req_cycle");
        cycles1 = open_csv("conv1_layer_cycles",
                       "variant,tiles,reset_releases,valid_reads,tail_reads,stale_words,stale_hits,sum_start_to_done,read_cycles,gap_cycles,first_start_to_last_readback");
        perf2 = open_csv("conv2_tile_perf",
                       "variant,conv,origin_y,origin_x,oc_base,pipelined_post,start_to_done,load_acks,act_loads,weight_loads,weight_writes64,activation_writes8,pad_write8,pair_req,pair_FEED,pad_feed8,prefix_int32,final_int32,post_values,sync_int8_reads,errors,empty_acks,load_cycles,start_k_cycles,wait_k_cycles,send_post_cycles,wait_post_cycles,valid_reads,tail_reads,logical_masked_nonzero8,skipped_loads,zeroed_feed_pairs,skip_load_en,skip_compute_en,bypass_groups,skipped_segments,bypass_zero_lanes,skip_output_en,skipped_groups,posted_mask,read_mask,start_to_last_read,tile,mask,start_cycle,last_readback_cycle,gap_cycles,reset_releases,written_before,written_after,stale_word_mask,stale_hits,nonzero_skip,shortcut_changes,skip_preloads");
        segments2 = open_csv("conv2_segments",
                       "variant,origin_y,origin_x,oc_base,segment,group_id,ct,slot,m,activation_writes8,weight_writes64,pair_FEED,group_empty,skip_payload,zeroed_feed_pairs");
        groups2 = open_csv("conv2_groups",
                       "variant,origin_y,origin_x,oc_base,group_id,group_empty,bypass_compute,load_cycles,load_acks,activation_writes8,weight_writes64,k_starts,pair_req,pair_FEED,array_enable_cycles,sum_writes,post_starts,post_writes,bypass_zero_lanes,illegal_activity,skip_entire,read_reqs,bram_reads,read_responses");
        reads2 = open_csv("conv2_readback",
                       "variant,origin_y,origin_x,oc_base,m,lane,value,req_cycle");
        cycles2 = open_csv("conv2_layer_cycles",
                       "variant,tiles,reset_releases,valid_reads,tail_reads,stale_words,stale_hits,sum_start_to_done,read_cycles,gap_cycles,first_start_to_last_readback,nonzero_skip,shortcut_changes,skip_preloads");
        post2 = open_csv("conv2_post_inputs",
                       "variant,origin_y,origin_x,oc_base,m,lane,in_acc,in_bias,in_multiplier,in_skip,residual_en,relu_en");
        handoff_csv = open_csv("handoff",
                       "variant,hwc,conv1_value,conv2_input,first_tile");
        block_csv = open_csv("block_cycles",
                       "variant,conv1_tiles,conv2_tiles,conv1_first_start_ns,conv1_last_read_ns,conv2_first_start_ns,conv2_last_read_ns,conv1_span,conv2_span,handoff_cycles,block_sum_start_to_done,block_first_start_to_last_readback,mid_valid,conv2_input_valid,final_valid");

        vectors_ready = 1;
        wait (chain_samples == PLANE);
        run_block = 1;
        @(posedge finished);
        if (chain_tiles != 1024 || conv1_valid != PLANE || conv2_valid != PLANE ||
            active_block.input_count != PLANE || active_block.conv1.reset_releases != 1 ||
            active_block.conv2.reset_releases != 1 || active_block.conv2.out_rd_valid ||
            active_block.conv2.out_rd_lane_valid)
            $fatal(1, "P8-G13d %s incomplete layer3.1", PATH_NAME);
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
        report_planes();
        $display("P8-G13d %s live layer3.1 X=%0d M=%0d conv2_input=%0d Y=%0d tiles=%0d",
                 PATH_NAME, chain_samples, conv1_valid, active_block.input_count, conv2_valid, chain_tiles);
        chain_done = 1;
    end
endmodule
