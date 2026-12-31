`timescale 1ns / 1ps

// Both variants use the same G9 DUT and an independent conv2 scoreboard.
module p8g13a_layer31_conv2_tile_case #(
    parameter bit SKIP_EMPTY_GROUP = 0,
    parameter bit SKIP_EMPTY_COMPUTE = 0,
    parameter bit SKIP_EMPTY_OUTPUT = 0
) (
    input logic clk, launch,
    input int origin_y, origin_x, oc_base, perf_csv, segment_csv, group_csv, readback_csv, guard_csv, post_csv,
    input logic [255:0] tail_lanes,
    output logic completed
);
    import p8g13a_conv2_fixture::*;

    localparam string VARIANT = SKIP_EMPTY_OUTPUT ? "reuse_2x2_full_skip" : "reuse_2x2";
    initial begin
        if (SKIP_EMPTY_GROUP != SKIP_EMPTY_OUTPUT || SKIP_EMPTY_COMPUTE != SKIP_EMPTY_OUTPUT)
            $fatal(1, "P8-G13a requires the B or E configuration");
    end
    localparam int GROUPS = 4, SLOTS = 4, PAIRS_PER_SEGMENT = K/2;
    localparam int WINDOW_ROWS = 4, WINDOW_COLS = 4;
    localparam int WINDOW_BYTES = WINDOW_ROWS*WINDOW_COLS*CHUNK_C;
    localparam int LOADS = GROUPS*CHUNKS;
    localparam logic [2:0] IDLE = 3'd0, LOAD = 3'd1, START_K = 3'd2, WAIT_K = 3'd3,
                           SEND_POST = 3'd4, WAIT_POST = 3'd5, FINISH = 3'd6;

    logic rst_n = 0, start = 0, load_done = 0;
    logic [1:0] cfg_mode = 2'd2;  // P7-F's 3x3/s1 mode for layer3.1.conv2.
    logic [15:0] cfg_valid_positions = '1;
    logic [15:0] expected_mask;
    logic [255:0] channel_bias, channel_multiplier;
    logic fmap_wr_en = 0, weight_wr_en = 0, out_rd_en = 0;
    logic [15:0] fmap_wr_addr, weight_wr_addr, out_rd_addr;
    logic [2:0] out_rd_lane_sel;
    logic [7:0] fmap_wr_data;
    logic [63:0] weight_wr_data;
    wire load_req, load_act_req, load_weight_req, busy, done, any_overflow;
    wire out_rd_valid, out_rd_lane_valid, sum_valid;
    wire [3:0] load_m_addr;
    wire [1:0] load_c_tile;
    wire signed [31:0] out_rd_data;
    wire [255:0] sum_data;

    // Step 0 releases reset. Steps 1..16 preload the physical skip addresses.
    // The last step holds the write port idle until the next Tile.
    bit tile_active = 0;
    logic [4:0] skip_step = '0;
    wire skip_wr_en = rst_n && skip_step != 0 && skip_step <= POSITIONS;
    wire [3:0] skip_wr_addr = skip_step[3:0] - 4'd1;
    tile_t active_tile;
    wire [255:0] skip_wr_data = skip_wr_en ? shortcut_word(active_tile, int'(skip_wr_addr)) : 256'd0;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n || !tile_active) skip_step <= '0;
        else if (skip_step <= POSITIONS) skip_step <= skip_step + 5'd1;
    end

    fpga_system_top_p8g9_layer31_shape_tile #(
        .ACT_REUSE(1'b1), .MASK_TAIL_CENTERS(1'b1), .SQUARE(1'b1),
        .SKIP_EMPTY_GROUP(SKIP_EMPTY_GROUP), .SKIP_EMPTY_COMPUTE(SKIP_EMPTY_COMPUTE),
        .SKIP_EMPTY_OUTPUT(SKIP_EMPTY_OUTPUT)
    ) dut (.*);
    assign sum_valid = dut.sum_wr_en;
    assign sum_data = dut.next_sum;
    wire [1:0] actual_group = dut.group_id;
    wire [1:0] actual_slot = dut.slot_idx;
    wire [2:0] tile_state = dut.state;
    wire [1:0] act_banks = dut.u_activation.bank_wr_en;
    wire [1:0] wgt_banks = dut.u_weight.bank_wr_en;
    wire [15:0] act_bank_wr_addr = dut.u_activation.bank_wr_addr;
    wire [15:0] wgt_bank_wr_addr = dut.u_weight.bank_wr_addr;
    wire [15:0] act_pair_addr = dut.u_activation.rd_addr;
    wire pair_req = dut.pair_req_en;
    wire feed_valid = dut.feed_valid;
    wire [15:0] fetch_k = dut.fetch_k_base;
    wire [15:0] feed_k = dut.k_base;
    wire act_rsp_valid = dut.act_valid;
    wire [1:0] wgt_rsp_valid = dut.wgt_rsp_valid;
    wire [15:0] raw_pair = dut.u_activation.rd_data;
    wire [15:0] act_pair = dut.act_pair_packed;
    wire [127:0] wgt_pair = dut.wgt_pair_packed;
    wire [7:0] post_valid = dut.post_valid;
    wire [255:0] post_data = dut.post_data;
    wire post_write = dut.u_output.wr_en;
    wire [15:0] post_addr = dut.u_output.wr_addr;

    // Mirror the actual postprocessor ports using constant hierarchical indices.
    wire [255:0] post_in_acc, post_in_bias, post_in_multiplier, post_in_skip;
    wire [LANES-1:0] post_in_valid, post_residual_en, post_relu_en;
    for (genvar pin=0; pin<LANES; pin++) begin : gen_post_probe
        assign post_in_acc[pin*32 +: 32] = dut.gen_lane[pin].u_post.in_acc;
        assign post_in_bias[pin*32 +: 32] = dut.gen_lane[pin].u_post.in_bias;
        assign post_in_multiplier[pin*32 +: 32] = dut.gen_lane[pin].u_post.in_multiplier;
        assign post_in_skip[pin*32 +: 32] = dut.gen_lane[pin].u_post.in_skip;
        assign post_in_valid[pin] = dut.gen_lane[pin].u_post.in_valid;
        assign post_residual_en[pin] = dut.gen_lane[pin].u_post.in_residual_en;
        assign post_relu_en[pin] = dut.gen_lane[pin].u_post.in_relu_en;
    end

    perf_t stats;
    int nonzero_skip, shortcut_changes;
    int guard_count = 0;
    int starts, dones, skips, sums, posts, post_starts;
    int seg_act_writes, seg_wgt_writes, seg_reqs, seg_feeds;
    int ack_act_writes, ack_wgt_writes;
    logic [1:0] ack_group, ack_ct, ack_slot;
    logic [3:0] ack_m;
    bit prev_pair_req, prev_read_req;
    bit [POSITIONS-1:0] posted;
    logic signed [31:0] readback[0:POSITIONS*LANES-1];
    time deadline;

    wire [127:0] raw_weight = dut.wgt_pair_mem;
    typedef struct packed {
        int unsigned load_cycles, load_acks, act_writes, weight_writes;
        int unsigned k_starts, requests, feeds, array_enables, sum_writes;
        int unsigned post_starts, post_writes, zero_lanes, illegal_activity;
        int unsigned read_reqs, bram_reads, read_responses;
    } group_stats_t;
    group_stats_t activity[0:GROUPS-1];

    // Original segment IDs and physical addresses survive gaps in the schedule.
    int exec_id[0:SEGMENTS-1], post_order[0:POSITIONS-1], read_order[0:POSITIONS*LANES-1];
    int posts_before[0:GROUPS-1], sums_after[0:GROUPS-1];
    int segment_count, post_count, read_count, load_count;
    bit [GROUPS-1:0] live, drop, direct, visited, bypassed;
    bit [POSITIONS-1:0] emit_mask, read_mask;
    bit [POSITIONS*LANES-1:0] lane_seen;
    int logical_masked_nonzero8, zeroed_feed_pairs, segment_zeroed, stale_hits;
    int bypass_zero_lanes, start_to_last_read;
    bit guarding = 0;

    // The monitor uses explicit physical positions, independent of the RTL bit order.
    function automatic int expected_m(input int group_id, slot);
        logic [15:0] positions;
        // Each hexadecimal digit is one physical m, slot 0 at the left.
        case (group_id)
            0: positions = 16'h0145;
            1: positions = 16'h2367;
            2: positions = 16'h89cd;
            3: positions = 16'habef;
            default: $fatal(1, "P8-G13a %s invalid group=%0d", VARIANT, group_id);
        endcase
        return int'(positions[15-4*slot -: 4]);
    endfunction

    function automatic bit is_padding(input int y, x);
        return y < 0 || y >= SIDE || x < 0 || x >= SIDE;
    endfunction

    // Check X independently of the preload generator, using the physical address.
    function automatic logic signed [31:0] expected_shortcut(input int m, lane);
        int y, x, idx;
        y = active_tile.y + m/TILE;
        x = active_tile.x + m%TILE;
        if (is_padding(y,x)) return 32'sd0;
        idx = (y*SIDE+x)*CHANNELS + active_tile.oc_base + lane;
        return int'($signed(shortcut_q[idx]));
    endfunction

    function automatic logic [7:0] window_byte(input int group_id, ct, addr);
        int gy, gx, y, x, ci;
        gy = 2*(group_id/2);
        gx = 2*(group_id%2);
        y = active_tile.y + gy + addr/(WINDOW_COLS*CHUNK_C) - 1;
        x = active_tile.x + gx + (addr/CHUNK_C)%WINDOW_COLS - 1;
        ci = ct*CHUNK_C + addr%CHUNK_C;
        if (is_padding(y,x)) return 8'd0;
        return input_q[(y*SIDE+x)*CHANNELS+ci];
    endfunction

    // The top supplies the checked conv2 tail.mem values for this output group.
    // Invalid physical centers have zero accumulation but still receive bias and Q24 scaling.
    function automatic logic signed [31:0] expected_post(input int m, lane);
        if (valid_m(active_tile,m))
            expected_post = expected_output(active_tile,m,lane);
        else
            expected_post = $signed(tail_lanes[lane*32 +: 32]);
    endfunction

    function automatic bit kernel_padding(input int m, k);
        return !valid_m(active_tile,m) ||
               is_padding(active_tile.y + m/TILE + k/(3*CHUNK_C) - 1,
                          active_tile.x + m%TILE + (k/CHUNK_C)%3 - 1);
    endfunction

    // The driver and scoreboard derive the schedule from the image bounds, not DUT requests.
    task automatic build_schedule;
        int m;
        segment_count = 0;
        post_count = 0;
        read_count = 0;
        load_count = 0;
        emit_mask = '0;
        live = '0;
        for (int g=0; g<GROUPS; g++) begin
            for (int s=0; s<SLOTS; s++)
                if (valid_m(active_tile,expected_m(g,s))) live[g] = 1;
            drop[g] = SKIP_EMPTY_OUTPUT && !live[g];
            direct[g] = SKIP_EMPTY_COMPUTE && !live[g] && !drop[g];
            posts_before[g] = post_count;
            if (!drop[g] && !direct[g]) begin
                if (!SKIP_EMPTY_GROUP || live[g]) load_count += CHUNKS;
                for (int ct=0; ct<CHUNKS; ct++)
                    for (int s=0; s<SLOTS; s++) begin
                        exec_id[segment_count] = (g*CHUNKS+ct)*SLOTS+s;
                        segment_count++;
                    end
            end
            sums_after[g] = segment_count;
            if (!drop[g]) begin
                for (int s=0; s<SLOTS; s++) begin
                    post_order[post_count] = g*SLOTS+s;
                    post_count++;
                    emit_mask[expected_m(g,s)] = 1;
                end
            end
        end
        for (int pos=0; pos<POSITIONS; pos++) begin
            if (emit_mask[pos])
                for (int lane=0; lane<LANES; lane++) begin
                    read_order[read_count] = pos*LANES+lane;
                    read_count++;
                end
        end
        // Reference only. This count includes the centers eliminated in D and E.
        logical_masked_nonzero8 = 0;
        for (int pos=0; pos<POSITIONS; pos++)
            if (!valid_m(active_tile,pos))
                for (int ct=0; ct<CHUNKS; ct++)
                    for (int k=0; k<K; k++)
                        if (raw_activation(active_tile,pos,ct,k) != 0) logical_masked_nonzero8++;
    endtask

    function automatic int padding_bytes(input bit window);
        int pixels, m, rows, cols;
        pixels = 0;
        rows = window ? WINDOW_ROWS : 3;
        cols = window ? WINDOW_COLS : 3;
        for (int g=0; g<GROUPS; g++) begin
            if (!drop[g] && !direct[g] && (!window || !SKIP_EMPTY_GROUP || live[g])) begin
                for (int slot=0; slot<(window ? 1 : SLOTS); slot++) begin
                    m = expected_m(g,slot);
                    for (int y=0; y<rows; y++)
                        for (int x=0; x<cols; x++)
                            if ((!window && !valid_m(active_tile,m)) ||
                                is_padding(active_tile.y + m/TILE + y - 1,
                                           active_tile.x + m%TILE + x - 1)) pixels++;
                end
            end
        end
        return pixels*CHANNELS;
    endfunction

    always @(posedge clk) begin : observe
        int g, ct, s, m, base_m, k, want_addr, act_bytes, wgt_words, post_m, n;
        bit omit;
        bit group_end, check_first_sum;
        int next_group, sum_slot;
        logic [255:0] first_sum;
        int y, x, channel;
        logic signed [31:0] want, want_skip, without_skip;
        logic [7:0] want_byte;
        logic [15:0] want_act, want_raw;
        logic [63:0] want_pe;
        logic [127:0] want_wgt;

        if (!rst_n) begin
            group_end = 0;
            check_first_sum = 0;
            stats = '0;
            nonzero_skip = 0;
            shortcut_changes = 0;
            starts = 0; dones = 0; skips = 0; sums = 0; posts = 0; post_starts = 0;
            seg_act_writes = 0; seg_wgt_writes = 0; seg_reqs = 0; seg_feeds = 0;
            prev_pair_req = 0; prev_read_req = 0; posted = '0;
            lane_seen = '0; read_mask = '0; visited = '0; bypassed = '0;
            zeroed_feed_pairs = 0; segment_zeroed = 0; stale_hits = 0; bypass_zero_lanes = 0;
            for (int i=0; i<GROUPS; i++) activity[i] = '0;
        end else if (!tile_active) begin
            if (busy || done || load_req || feed_valid || sum_valid || post_valid !== 8'h00 ||
                post_write || (!guarding && (out_rd_valid || out_rd_lane_valid)))
                $fatal(1, "P8-G13a %s activity outside Tile t=%0t", VARIANT, $time);
        end else begin
            if ($time >= deadline)
                $fatal(1, "P8-G13a %s timeout sums=%0d posts=%0d state=%0d", VARIANT, sums, posts, tile_state);
            if ($isunknown({tile_state, start, done, busy, load_req, load_act_req, load_weight_req,
                            load_done, load_m_addr, load_c_tile, actual_group, actual_slot,
                            skip_wr_en, fmap_wr_en, weight_wr_en, out_rd_en, out_rd_valid,
                            out_rd_lane_valid, pair_req, feed_valid, sum_valid, post_valid, post_write,
                            dut.raw_valid, dut.k_done, dut.rd_accept, dut.u_output.rd_en,
                            dut.group_empty, dut.bypass_q, dut.array_enable, dut.u_kctrl.start}) || any_overflow !== 1'b0)
                $fatal(1, "P8-G13a %s unknown control or overflow segment=%0d t=%0t", VARIANT, sums, $time);
            if (busy !== (tile_state != IDLE && tile_state != FINISH) ||
                done !== (tile_state == FINISH) || load_req !== (tile_state == LOAD) ||
                dut.raw_valid !== (tile_state == SEND_POST) ||
                sum_valid !== (tile_state == WAIT_K && dut.k_done) ||
                post_write !== (post_valid == 8'hff))
                $fatal(1, "P8-G13a %s state/enable mismatch state=%0d t=%0t", VARIANT, tile_state, $time);
            // On the first edge after a group's last write, there is no scan cycle.
            if (group_end) begin
                if (posts == post_count) begin
                    if (tile_state !== FINISH || !done)
                        $fatal(1, "P8-G13a %s missing FINISH after final write m=%0d", VARIANT, load_m_addr);
                end else if (actual_group !== 2'(next_group) || actual_slot !== 0 ||
                             tile_state !== (direct[next_group] ? SEND_POST : LOAD) ||
                             load_c_tile !== (direct[next_group] ? 2'(CHUNKS-1) : 2'd0) ||
                             dut.bypass_q !== direct[next_group] || posts != posts_before[next_group]) begin
                    $fatal(1, "P8-G13a %s group transition expected g=%0d got g=%0d state=%0d ct=%0d slot=%0d",
                           VARIANT, next_group, actual_group, tile_state, load_c_tile, actual_slot);
                end
                group_end = 0;
            end
            if (check_first_sum) begin
                if (dut.partial_sum[sum_slot] !== first_sum)
                    $fatal(1, "P8-G13a %s ct=0 failed to overwrite slot=%0d", VARIANT, sum_slot);
                check_first_sum = 0;
            end
            if (post_in_valid !== {LANES{dut.raw_valid}})
                $fatal(1, "P8-G13a %s inconsistent post input valid m=%0d", VARIANT, load_m_addr);
            if (busy) begin
                visited[actual_group] = 1;
                if (dut.mask_q !== expected_mask || dut.run_set !== (SKIP_EMPTY_OUTPUT ? live : 4'hf) ||
                    dut.group_empty !== !live[actual_group] ||
                    dut.omit_group !== (SKIP_EMPTY_GROUP && !live[actual_group]) ||
                    dut.bypass_q !== direct[actual_group])
                    $fatal(1, "P8-G13a %s group selection mismatch g=%0d mask=%h state=%0d",
                           VARIANT, actual_group, dut.mask_q, tile_state);
                if (drop[actual_group] || (direct[actual_group] &&
                    ({load_req, load_done, fmap_wr_en, weight_wr_en, dut.u_kctrl.start, pair_req,
                      feed_valid, dut.array_enable, dut.clear_acc, dut.clear_pipe, sum_valid} !== '0))) begin
                    activity[actual_group].illegal_activity++;
                    $fatal(1, "P8-G13a %s illegal activity g=%0d m=%0d state=%0d t=%0t",
                           VARIANT, actual_group, load_m_addr, tile_state, $time);
                end
            end
            if (dut.written_q !== posted)
                $fatal(1, "P8-G13a %s written mask %h expected %h", VARIANT, dut.written_q, posted);
            if (done) begin
                if (starts != 1 || dones != 0 || sums != segment_count || posts != post_count ||
                    posted != emit_mask || visited != ~drop)
                    $fatal(1, "P8-G13a %s early or duplicate done sums=%0d posts=%0d mask=%h",
                           VARIANT, sums, posts, posted);
                dones++;
            end
            if (out_rd_en !== dut.rd_accept || out_rd_en !== dut.u_output.rd_en ||
                (out_rd_en && (busy || dones != 1 || out_rd_addr >= POSITIONS ||
                               !emit_mask[out_rd_addr[3:0]])))
                $fatal(1, "P8-G13a %s invalid host read m=%0d lane=%0d accepted=%b",
                       VARIANT, out_rd_addr, out_rd_lane_sel, dut.rd_accept);
            if (out_rd_en) begin
                // Readback happens after FINISH. Decode the actual address instead of the FSM group.
                g = {out_rd_addr[3],out_rd_addr[1]};
                activity[g].read_reqs++;
                if (dut.u_output.rd_en) activity[g].bram_reads++;
            end
            if ((fmap_wr_en && weight_wr_en) || (load_done && (fmap_wr_en || weight_wr_en)) ||
                (skip_wr_en && (starts != 0 || start)))
                $fatal(1, "P8-G13a %s overlapping transfers t=%0t", VARIANT, $time);
            if (out_rd_valid !== prev_read_req || out_rd_lane_valid !== prev_read_req)
                $fatal(1, "P8-G13a %s read latency mismatch t=%0t", VARIANT, $time);
            prev_read_req = dut.rd_accept;
            if (skip_wr_en) begin
                if (tile_state != IDLE || skips >= POSITIONS || skip_wr_addr !== 4'(skips))
                    $fatal(1, "P8-G13a %s skip preload expected_m=%0d actual_m=%h data=%h step=%0d t=%0t",
                           VARIANT, skips, skip_wr_addr, skip_wr_data, skip_step, $time);
                for (int lane=0; lane<LANES; lane++) begin
                    want_skip = expected_shortcut(skips,lane);
                    if ($isunknown(want_skip) || skip_wr_data[lane*32 +: 32] !== want_skip)
                        $fatal(1, "P8-G13a %s preload m=%0d lane=%0d got=%0d expected=%0d",
                               VARIANT, skips, lane, $signed(skip_wr_data[lane*32 +: 32]), want_skip);
                end
                skips++;
            end
            if (start) begin
                if (tile_state != IDLE || starts != 0 || skips != POSITIONS ||
                    cfg_mode !== 2'd2 || cfg_valid_positions !== expected_mask ||
                    dut.first_pick !== 3'b100 || dut.written_q !== 16'd0 ||
                    $isunknown({channel_bias,channel_multiplier}))
                    $fatal(1, "P8-G13a %s invalid start t=%0t", VARIANT, $time);
                starts++;
            end
            case (tile_state)
                LOAD: begin
                    stats.load_cycles++;
                    activity[actual_group].load_cycles++;
                end
                START_K:   stats.start_k_cycles++;
                WAIT_K:    stats.wait_k_cycles++;
                SEND_POST: stats.send_post_cycles++;
                WAIT_POST: stats.wait_post_cycles++;
                IDLE, FINISH: ;
                default: $fatal(1, "P8-G13a %s invalid state=%0d", VARIANT, tile_state);
            endcase

            if (dut.u_kctrl.start) activity[actual_group].k_starts++;
            if (dut.array_enable) activity[actual_group].array_enables++;

            if (tile_state == LOAD || tile_state == START_K || tile_state == WAIT_K) begin
                if (sums >= segment_count || starts != 1)
                    $fatal(1, "P8-G13a %s unexpected segment=%0d", VARIANT, sums);
                n = exec_id[sums];
                g = n/(CHUNKS*SLOTS);
                ct = (n/SLOTS)%CHUNKS;
                s = n%SLOTS;
                m = expected_m(g,s);
                base_m = expected_m(g,0);
                omit = SKIP_EMPTY_GROUP && !live[g];
                act_bytes = (s == 0 && !omit) ? WINDOW_BYTES : 0;
                wgt_words = (s == 0 && !omit) ? K : 0;
                if (actual_group !== 2'(g) || actual_slot !== 2'(s) ||
                    load_m_addr !== 4'(m) || load_c_tile !== 2'(ct) || posts != posts_before[g] ||
                    load_act_req !== (load_req && act_bytes != 0) ||
                    load_weight_req !== (load_req && wgt_words != 0))
                    $fatal(1, "P8-G13a %s bad segment=%0d g=%0d ct=%0d slot=%0d m=%0d",
                           VARIANT, n, actual_group, load_c_tile, actual_slot, load_m_addr);
                if (tile_state == WAIT_K && dut.omit_segment_q !== omit)
                    $fatal(1, "P8-G13a %s bad segment protection n=%0d", VARIANT, n);
                if (pair_req && dut.gen_tail_mask.valid_center_q !== expected_mask[m])
                    $fatal(1, "P8-G13a %s invalid center flag m=%0d", VARIANT, m);
            end else if (load_act_req || load_weight_req || load_done || fmap_wr_en || weight_wr_en ||
                         pair_req || feed_valid || sum_valid) begin
                $fatal(1, "P8-G13a %s unexpected segment activity state=%0d", VARIANT, tile_state);
            end

            if (act_banks !== (fmap_wr_en ? (2'b01 << fmap_wr_addr[0]) : 2'b00) ||
                wgt_banks !== (weight_wr_en ? (2'b01 << weight_wr_addr[0]) : 2'b00))
                $fatal(1, "P8-G13a %s bank write mismatch segment=%0d act=%b wgt=%b", VARIANT, sums, act_banks, wgt_banks);
            if (|act_banks) begin
                if (!load_act_req || seg_act_writes >= act_bytes || seg_wgt_writes != 0 ||
                    fmap_wr_addr !== 16'(seg_act_writes) || act_bank_wr_addr !== 16'(seg_act_writes/2))
                    $fatal(1, "P8-G13a %s activation address segment=%0d got=%0d expected=%0d",
                           VARIANT, sums, fmap_wr_addr, seg_act_writes);
                // Derive coordinates from the monitor's physical group origin.
                y = active_tile.y + base_m/TILE + seg_act_writes/(WINDOW_COLS*CHUNK_C) - 1;
                x = active_tile.x + base_m%TILE + (seg_act_writes/CHUNK_C)%WINDOW_COLS - 1;
                channel = ct*CHUNK_C + seg_act_writes%CHUNK_C;
                if (is_padding(y,x)) begin
                    want_byte = 8'd0;
                    stats.pad_write8++;
                end else begin
                    want_byte = input_q[(y*SIDE+x)*CHANNELS+channel];
                end
                if ($isunknown(want_byte) || fmap_wr_data !== want_byte)
                    $fatal(1, "P8-G13a %s activation data segment=%0d addr=%0d got=%h expected=%h",
                           VARIANT, sums, fmap_wr_addr, fmap_wr_data, want_byte);
                seg_act_writes++;
                stats.activation_writes8++;
                activity[g].act_writes++;
            end
            if (|wgt_banks) begin
                if (!load_weight_req || seg_act_writes != act_bytes || seg_wgt_writes >= wgt_words ||
                    weight_wr_addr !== 16'(seg_wgt_writes) || wgt_bank_wr_addr !== 16'(seg_wgt_writes/2) ||
                    $isunknown(weight_wr_data) || weight_wr_data !== weight_word(active_tile.oc_base,ct,seg_wgt_writes))
                    $fatal(1, "P8-G13a %s weight write segment=%0d addr=%0d expected=%0d",
                           VARIANT, sums, weight_wr_addr, seg_wgt_writes);
                seg_wgt_writes++;
                stats.weight_writes64++;
                activity[g].weight_writes++;
            end
            if (load_done) begin
                if (!load_req || stats.load_acks != sums || seg_act_writes != act_bytes || seg_wgt_writes != wgt_words)
                    $fatal(1, "P8-G13a %s ack segment=%0d act=%0d/%0d wgt=%0d/%0d",
                           VARIANT, sums, seg_act_writes, act_bytes, seg_wgt_writes, wgt_words);
                // Retain the observed identity and counts until the matching sum write.
                ack_group = actual_group;
                ack_ct = load_c_tile;
                ack_slot = actual_slot;
                ack_m = load_m_addr;
                ack_act_writes = seg_act_writes;
                ack_wgt_writes = seg_wgt_writes;
                stats.load_acks++;
                activity[g].load_acks++;
                if (seg_act_writes != 0) stats.act_loads++;
                if (seg_wgt_writes != 0) stats.weight_loads++;
                if (seg_act_writes == 0 && seg_wgt_writes == 0) stats.empty_acks++;
                seg_act_writes = 0;
                seg_wgt_writes = 0;
            end

            if (dut.clear_pipe !== (pair_req && seg_reqs == 0) ||
                dut.clear_acc !== dut.clear_pipe ||
                dut.valid_reset !== dut.clear_pipe ||
                dut.data_valid_in !== (feed_valid && seg_feeds == 0))
                $fatal(1, "P8-G13a %s PE control mismatch segment=%0d k=%0d", VARIANT, sums, feed_k);
            if (feed_valid !== prev_pair_req || act_rsp_valid !== prev_pair_req ||
                wgt_rsp_valid !== {2{prev_pair_req}})
                $fatal(1, "P8-G13a %s pair latency segment=%0d k=%0d", VARIANT, sums, feed_k);
            prev_pair_req = pair_req;
            if (pair_req) begin
                k = 2*seg_reqs;
                y = m/TILE - base_m/TILE + k/(3*CHUNK_C);
                x = m%TILE - base_m%TILE + (k/CHUNK_C)%3;
                want_addr = (y*WINDOW_COLS + x)*(CHUNK_C/2) + (k%CHUNK_C)/2;
                if (tile_state != WAIT_K || stats.load_acks != sums+1 || seg_reqs >= PAIRS_PER_SEGMENT ||
                    want_addr < 0 || want_addr >= WINDOW_BYTES/2 ||
                    fetch_k !== 16'(k) || act_pair_addr !== 16'(want_addr) ||
                    dut.u_activation.rd_accept !== 1'b1 ||
                    dut.u_weight.bank_rd_en !== 2'b11 ||
                    dut.u_weight.bank_rd_addr[0] !== 16'(k/2) ||
                    dut.u_weight.bank_rd_addr[1] !== 16'(k/2))
                    $fatal(1, "P8-G13a %s request segment=%0d k=%0d/%0d act_addr=%0d/%0d",
                           VARIANT, sums, fetch_k, k, act_pair_addr, want_addr);
                seg_reqs++;
                stats.pair_reqs++;
                activity[g].requests++;
            end
            if (feed_valid) begin
                k = 2*seg_feeds;
                if (tile_state != WAIT_K || seg_feeds >= PAIRS_PER_SEGMENT || feed_k !== 16'(k))
                    $fatal(1, "P8-G13a %s FEED sequence segment=%0d k=%0d/%0d", VARIANT, sums, feed_k, k);
                // The C path still reads the old window. Check the operands after isolation.
                want_act = {activation(active_tile,m,ct,k+1),activation(active_tile,m,ct,k)};
                if (omit) begin
                    want_wgt = '0;
                    if (!$isunknown({raw_pair,raw_weight}) && {raw_pair,raw_weight} != '0) begin
                        if (stale_hits == 0)
                            $display("P8-G13a %s first old data g=%0d m=%0d ct=%0d k=%0d act=%h wgt=%h",
                                     VARIANT, g, m, ct, k, raw_pair, raw_weight);
                        stale_hits++;
                    end
                end else begin
                    want_raw = {raw_activation(active_tile,m,ct,k+1),raw_activation(active_tile,m,ct,k)};
                    want_wgt = {weight_word(active_tile.oc_base,ct,k+1),weight_word(active_tile.oc_base,ct,k)};
                    if ($isunknown({want_raw,want_wgt}) || raw_pair !== want_raw || raw_weight !== want_wgt)
                        $fatal(1, "P8-G13a %s raw BRAM mismatch m=%0d ct=%0d k=%0d", VARIANT, m, ct, k);
                end
                if ($isunknown({want_act,want_wgt}) || act_pair !== want_act || wgt_pair !== want_wgt)
                    $fatal(1, "P8-G13a %s FEED data m=%0d ct=%0d k=%0d act=%h/%h wgt=%h/%h",
                           VARIANT, m, ct, k, act_pair, want_act, wgt_pair, want_wgt);
                want_pe = '0;
                want_pe[(k%LANES)*8 +: 16] = want_act;
                if (dut.act_in_packed !== want_pe || dut.wgt_pair_in_packed !== want_wgt ||
                    dut.array_enable !== 1'b1)
                    $fatal(1, "P8-G13a %s PE inputs m=%0d ct=%0d k=%0d", VARIANT, m, ct, k);
                if (omit) begin
                    segment_zeroed++;
                    zeroed_feed_pairs++;
                end
                if (kernel_padding(m,k)) stats.pad_feed8++;
                if (kernel_padding(m,k+1)) stats.pad_feed8++;
                seg_feeds++;
                stats.pair_feeds++;
                activity[g].feeds++;
            end

            if (sum_valid) begin
                if (stats.load_acks != sums+1 || seg_reqs != PAIRS_PER_SEGMENT || seg_feeds != PAIRS_PER_SEGMENT ||
                    {ack_group,ack_ct,ack_slot,ack_m} !== {actual_group,load_c_tile,actual_slot,load_m_addr})
                    $fatal(1, "P8-G13a %s sum segment=%0d reqs=%0d feeds=%0d", VARIANT, sums, seg_reqs, seg_feeds);
                for (int lane=0; lane<LANES; lane++) begin
                    want = expected_sum(active_tile,m,ct,lane);
                    if ($isunknown(want) || sum_data[lane*32 +: 32] !== want)
                        $fatal(1, "P8-G13a %s INT32 m=%0d ct=%0d lane=%0d got=%0d expected=%0d",
                               VARIANT, m, ct, lane, $signed(sum_data[lane*32 +: 32]), want);
                end
                if (ct == 0) begin
                    if (sum_data !== dut.chunk_result)
                        $fatal(1, "P8-G13a %s ct=0 used a previous partial sum n=%0d", VARIANT, n);
                    first_sum = sum_data;
                    sum_slot = s;
                    check_first_sum = 1;
                end
                if (ct == CHUNKS-1) stats.final_acc_checked += LANES;
                else stats.prefixes_checked += LANES;
                activity[g].sum_writes++;
                $fdisplay(segment_csv, "%s,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                          VARIANT, active_tile.y, active_tile.x, active_tile.oc_base, n,
                          ack_group, ack_ct, ack_slot, ack_m, ack_act_writes, ack_wgt_writes, seg_feeds,
                          !live[g], omit && ack_slot == 0, segment_zeroed);
                $fflush(segment_csv);
                seg_reqs = 0;
                seg_feeds = 0;
                segment_zeroed = 0;
                sums++;
            end

            if (tile_state == SEND_POST || tile_state == WAIT_POST) begin
                if (posts >= post_count)
                    $fatal(1, "P8-G13a %s extra post=%0d", VARIANT, posts);
                g = post_order[posts]/SLOTS;
                s = post_order[posts]%SLOTS;
                post_m = expected_m(g,s);
                if (sums != sums_after[g] || actual_group !== 2'(g) || actual_slot !== 2'(s) ||
                    load_m_addr !== 4'(post_m) || load_c_tile !== 2'(CHUNKS-1) || posted[post_m] ||
                    post_addr !== 16'(post_m))
                    $fatal(1, "P8-G13a %s post identity p=%0d m=%0d/%0d sums=%0d",
                           VARIANT, posts, load_m_addr, post_m, sums);
                for (int lane=0; lane<LANES; lane++) begin
                    want = expected_sum(active_tile,post_m,CHUNKS-1,lane);
                    want_skip = expected_shortcut(post_m,lane);
                    if ($isunknown(want_skip) || dut.skip_mem[post_m][lane*32 +: 32] !== want_skip)
                        $fatal(1, "P8-G13a %s skip memory mismatch m=%0d lane=%0d expected=%0d",
                               VARIANT, post_m, lane, want_skip);
                    if ($isunknown(want) || dut.post_input[lane*32 +: 32] !== want)
                        $fatal(1, "P8-G13a %s post input m=%0d lane=%0d", VARIANT, post_m, lane);
                end
                if (dut.raw_valid) begin
                    if (post_starts != posts)
                        $fatal(1, "P8-G13a %s duplicate post launch m=%0d", VARIANT, post_m);
                    for (int lane=0; lane<LANES; lane++) begin
                        channel = CHANNELS + active_tile.oc_base + lane;
                        want = expected_sum(active_tile,post_m,CHUNKS-1,lane);
                        want_skip = expected_shortcut(post_m,lane);
                        if ($isunknown({biases[channel],multipliers[channel]}) ||
                            post_in_acc[lane*32 +: 32] !== want ||
                            post_in_bias[lane*32 +: 32] !== biases[channel] ||
                            post_in_multiplier[lane*32 +: 32] !== multipliers[channel] ||
                            post_in_skip[lane*32 +: 32] !== want_skip ||
                            post_residual_en[lane] !== 1'b1 || post_relu_en[lane] !== 1'b1)
                            $fatal(1, "P8-G13a %s post ports m=%0d lane=%0d acc=%0d skip=%0d expected_skip=%0d",
                                   VARIANT, post_m, lane, $signed(post_in_acc[lane*32 +: 32]),
                                   $signed(post_in_skip[lane*32 +: 32]), want_skip);
                        if (valid_m(active_tile,post_m) && post_in_skip[lane*32 +: 32] != 0)
                            nonzero_skip++;
                        $fdisplay(post_csv, "%s,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                                  VARIANT, active_tile.y, active_tile.x, active_tile.oc_base,
                                  load_m_addr, lane, $signed(post_in_acc[lane*32 +: 32]),
                                  $signed(post_in_bias[lane*32 +: 32]), $signed(post_in_multiplier[lane*32 +: 32]),
                                  $signed(post_in_skip[lane*32 +: 32]), post_residual_en[lane], post_relu_en[lane]);
                    end
                    post_starts++;
                    activity[g].post_starts++;
                    if (dut.bypass_q) begin
                        bypassed[g] = 1;
                        activity[g].zero_lanes += LANES;
                        bypass_zero_lanes += LANES;
                    end
                end
                if (post_starts != posts+1)
                    $fatal(1, "P8-G13a %s missing post launch m=%0d", VARIANT, post_m);
            end
            if (post_valid != 8'h00) begin
                if (tile_state != WAIT_POST || post_valid != 8'hff || !post_write ||
                    dut.u_output.wr_mask !== 8'hff || dut.u_output.wr_data !== post_data)
                    $fatal(1, "P8-G13a %s invalid BRAM write m=%0d valid=%h", VARIANT, load_m_addr, post_valid);
                for (int lane=0; lane<LANES; lane++) begin
                    want = expected_post(post_m,lane);
                    if ($isunknown(want) || post_data[lane*32 +: 32] !== want)
                        $fatal(1, "P8-G13a %s post m=%0d lane=%0d got=%0d expected=%0d",
                               VARIANT, post_m, lane, $signed(post_data[lane*32 +: 32]), want);
                    if (valid_m(active_tile,post_m)) begin
                        without_skip = branch_only(active_tile,post_m,lane);
                        if ($isunknown(without_skip))
                            $fatal(1, "P8-G13a %s unknown branch-only value m=%0d lane=%0d", VARIANT, post_m, lane);
                        if (post_data[lane*32 +: 32] !== without_skip) shortcut_changes++;
                    end
                end
                posted[post_addr[3:0]] = 1;
                activity[{post_addr[3],post_addr[1]}].post_writes++;
                posts++;
                if (s == SLOTS-1) begin
                    group_end = 1;
                    if (posts == post_count) begin
                        if (dut.next_pick[2] !== 1'b0)
                            $fatal(1, "P8-G13a %s extra group after m=%0d", VARIANT, post_m);
                    end else begin
                        next_group = post_order[posts]/SLOTS;
                        if (dut.next_pick !== {1'b1, 2'(next_group)})
                            $fatal(1, "P8-G13a %s m=%0d next_pick=%b expected g=%0d",
                                   VARIANT, post_m, dut.next_pick, next_group);
                    end
                end
                stats.post_values += LANES;
            end
        end
    end

    // Only the top-level launch and completion pulses cross module boundaries.
    // The driver advances at falling edges, with the DUT and monitor sampling on rising edges.
    typedef enum logic [3:0] {
        DR_IDLE, DR_RESET, DR_PRELOAD, DR_START, DR_FIRST_LOAD, DR_WAIT,
        DR_ACT, DR_WEIGHT, DR_ACK, DR_READ, DR_DRAIN, DR_CHECK
    } driver_state_t;
    driver_state_t driver_state = DR_IDLE;
    int reset_left, drive_segment, drive_addr;
    time accepted, elapsed, last_read_edge;
    logic signed [31:0] previous;
    wire [15:0] requested_mask;
    for (genvar m=0; m<POSITIONS; m++) begin : gen_mask
        assign requested_mask[m] = (origin_y + m/TILE < SIDE) && (origin_x + m%TILE < SIDE);
    end

    always @(posedge done) elapsed = $time - accepted;

    always @(posedge clk) begin : sample_read
        int m, lane, addr, req_cycle;
        logic signed [31:0] want;
        if (start) accepted = $time;
        if (tile_active && out_rd_en) begin
            m = int'(out_rd_addr);
            lane = int'(out_rd_lane_sel);
            addr = m*LANES + lane;
            if (stats.sync_reads >= read_count || addr != read_order[stats.sync_reads] ||
                dut.u_output.rd_addr !== out_rd_addr || !dut.rd_accept || lane_seen[addr])
                $fatal(1, "P8-G13a %s unexpected or repeated read m=%0d lane=%0d", VARIANT, m, lane);
            req_cycle = int'(($time-accepted)/CLOCK_PERIOD);
            if (stats.sync_reads == read_count-1) last_read_edge = $time;
            #2;
            want = expected_post(m,lane);
            if ($isunknown(want) || out_rd_valid !== 1'b1 || out_rd_lane_valid !== 1'b1 ||
                out_rd_data !== want || !posted[m])
                $fatal(1, "P8-G13a %s read m=%0d lane=%0d got=%0d expected=%0d",
                       VARIANT, m, lane, out_rd_data, want);
            previous = out_rd_data;
            readback[addr] = out_rd_data;
            lane_seen[addr] = 1;
            if (&lane_seen[m*LANES +: LANES]) read_mask[m] = 1;
            activity[{m[3],m[1]}].read_responses++;
            $fdisplay(readback_csv, "%s,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                      VARIANT, active_tile.y, active_tile.x, active_tile.oc_base, m, lane,
                      $signed(out_rd_data), req_cycle);
            if (valid_m(active_tile,m)) stats.valid_reads++;
            else stats.tail_reads++;
            stats.sync_reads++;
        end
    end

    task automatic check_tile;
        int executed, emitted, loads;
        if (elapsed == 0 || elapsed % CLOCK_PERIOD != 0 ||
            last_read_edge != accepted + elapsed + stats.sync_reads*CLOCK_PERIOD)
            $fatal(1, "P8-G13a %s invalid timestamps", VARIANT);
        stats.start_to_done = int'(elapsed/CLOCK_PERIOD);
        start_to_last_read = int'((last_read_edge-accepted)/CLOCK_PERIOD);
        if (stats.start_to_done != stats.load_cycles + stats.start_k_cycles + stats.wait_k_cycles +
                                   stats.send_post_cycles + stats.wait_post_cycles)
            $fatal(1, "P8-G13a %s FSM cycle sum mismatch", VARIANT);
        if (starts != 1 || dones != 1 || skips != POSITIONS || drive_segment != segment_count ||
            sums != segment_count || posts != post_count || post_starts != post_count ||
            posted != emit_mask || read_mask != emit_mask || dut.written_q !== emit_mask ||
            visited != ~drop || bypassed != direct || stats.load_acks != segment_count ||
            stats.act_loads != load_count || stats.weight_loads != load_count ||
            stats.empty_acks != segment_count-load_count ||
            stats.activation_writes8 != load_count*WINDOW_BYTES || stats.weight_writes64 != load_count*K ||
            stats.pad_write8 != padding_bytes(1) || stats.pad_feed8 != padding_bytes(0) ||
            stats.pair_reqs != segment_count*PAIRS_PER_SEGMENT || stats.pair_feeds != stats.pair_reqs ||
            stats.prefixes_checked != (CHUNKS-1)*segment_count/SLOTS*LANES ||
            stats.final_acc_checked != segment_count/CHUNKS*LANES ||
            stats.final_acc_checked + bypass_zero_lanes != post_count*LANES ||
            stats.post_values != post_count*LANES || stats.sync_reads != read_count ||
            stats.valid_reads != $countones(expected_mask)*LANES ||
            stats.tail_reads != read_count-stats.valid_reads)
            $fatal(1, "P8-G13a %s coverage acks=%0d sums=%0d posts=%0d reads=%0d posted=%h read=%h",
                   VARIANT, stats.load_acks, sums, posts, stats.sync_reads, posted, read_mask);

        if (nonzero_skip == 0 || shortcut_changes == 0 || shortcut_changes > nonzero_skip ||
            nonzero_skip > stats.valid_reads)
            $fatal(1, "P8-G13a %s residual coverage nonzero=%0d changed=%0d",
                   VARIANT, nonzero_skip, shortcut_changes);
        if (zeroed_feed_pairs != 0 || stale_hits != 0 || bypassed != '0 || bypass_zero_lanes != 0)
            $fatal(1, "P8-G13a %s unexpected zeroed FEED, stale data or compute bypass", VARIANT);

        for (int g=0; g<GROUPS; g++) begin
            executed = drop[g] || direct[g] ? 0 : CHUNKS*SLOTS;
            emitted = drop[g] ? 0 : SLOTS;
            loads = SKIP_EMPTY_GROUP && !live[g] ? 0 : CHUNKS;
            if (activity[g].illegal_activity != 0 || activity[g].load_acks != executed ||
                activity[g].load_cycles != activity[g].act_writes + activity[g].weight_writes + 2*executed + (g==0) ||
                activity[g].act_writes != loads*WINDOW_BYTES || activity[g].weight_writes != loads*K ||
                activity[g].k_starts != executed || activity[g].sum_writes != executed ||
                activity[g].requests != executed*PAIRS_PER_SEGMENT || activity[g].feeds != activity[g].requests ||
                activity[g].array_enables != executed*302 ||
                activity[g].post_starts != emitted || activity[g].post_writes != emitted ||
                activity[g].zero_lanes != (direct[g] ? SLOTS*LANES : 0) ||
                activity[g].read_reqs != emitted*LANES || activity[g].bram_reads != emitted*LANES ||
                activity[g].read_responses != emitted*LANES)
                $fatal(1, "P8-G13a %s activity mismatch g=%0d K=%0d post=%0d reads=%0d",
                       VARIANT, g, activity[g].k_starts, activity[g].post_writes, activity[g].read_responses);
            $fdisplay(group_csv, "%s,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                      VARIANT, active_tile.y, active_tile.x, active_tile.oc_base, g, !live[g], bypassed[g],
                      activity[g].load_cycles, activity[g].load_acks, activity[g].act_writes,
                      activity[g].weight_writes, activity[g].k_starts, activity[g].requests, activity[g].feeds,
                      activity[g].array_enables, activity[g].sum_writes, activity[g].post_starts,
                      activity[g].post_writes, activity[g].zero_lanes, activity[g].illegal_activity,
                      !visited[g], activity[g].read_reqs, activity[g].bram_reads, activity[g].read_responses);
        end

        $fdisplay(perf_csv, "%s,2,%0d,%0d,%0d,1,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,0,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                  VARIANT, active_tile.y, active_tile.x, active_tile.oc_base, stats.start_to_done,
                  stats.load_acks, stats.act_loads, stats.weight_loads, stats.weight_writes64,
                  stats.activation_writes8, stats.pad_write8, stats.pair_reqs, stats.pair_feeds, stats.pad_feed8,
                  stats.prefixes_checked, stats.final_acc_checked, stats.post_values, stats.sync_reads,
                  stats.empty_acks, stats.load_cycles, stats.start_k_cycles, stats.wait_k_cycles,
                  stats.send_post_cycles, stats.wait_post_cycles, stats.valid_reads, stats.tail_reads,
                  logical_masked_nonzero8, LOADS-stats.act_loads, zeroed_feed_pairs, SKIP_EMPTY_GROUP,
                  SKIP_EMPTY_COMPUTE, $countones(bypassed), SEGMENTS-sums, bypass_zero_lanes,
                  SKIP_EMPTY_OUTPUT, GROUPS-$countones(visited), posted, read_mask, start_to_last_read,
                  nonzero_skip, shortcut_changes, skips);
        $fflush(perf_csv);
        $fflush(group_csv);
        $fflush(readback_csv);
        $fflush(post_csv);
        $display("P8-G13a %s origin=(%0d,%0d) oc_base=%0d flags=%b%b%b mask=%h start_ns=%0d done_ns=%0d last_req_ns=%0d",
                 VARIANT, active_tile.y, active_tile.x, active_tile.oc_base,
                 SKIP_EMPTY_GROUP, SKIP_EMPTY_COMPUTE, SKIP_EMPTY_OUTPUT, expected_mask,
                 accepted, accepted+elapsed, last_read_edge);
        $display("P8-G13a %s completed start_to_done=%0d start_to_last_read=%0d acks=%0d posts=%0d reads=%0d mask=%h",
                 VARIANT, stats.start_to_done, start_to_last_read, stats.load_acks, posts, stats.sync_reads, read_mask);
        $display("P8-G13a %s nonzero_skip=%0d shortcut_changes=%0d skip_preloads=%0d",
                 VARIANT, nonzero_skip, shortcut_changes, skips);
        $display("P8-G13a %s LOAD=%0d START_K=%0d WAIT_K=%0d SEND_POST=%0d WAIT_POST=%0d old_data_hits=%0d",
                 VARIANT, stats.load_cycles, stats.start_k_cycles, stats.wait_k_cycles,
                 stats.send_post_cycles, stats.wait_post_cycles, stale_hits);
    endtask

    // Probe a stale, lane-valid BRAM word after the last formal response drains.
    task automatic check_read_guard;
        int bad_m, good_m, good_lane;
        logic [15:0] written_mask;
        logic bad_accept, bad_bram_rd, bad_valid, bad_lane_valid;
        logic good_accept, good_bram_rd, good_valid, good_lane_valid;
        logic drain_valid, drain_lane_valid;
        logic signed [31:0] good_value, reference_value;

        if (active_tile.y == LAST_ORIGIN && active_tile.x == LAST_ORIGIN) begin
            bad_m = 2;
            good_m = 5;
            good_lane = 1;
        end else begin
            bad_m = (active_tile.x == LAST_ORIGIN) ? 2 : 8;
            good_m = (active_tile.x == LAST_ORIGIN) ? 13 : 7;
            good_lane = (active_tile.oc_base == 248) ? 1 : 0;
        end
        written_mask = dut.written_q;
        if (tile_active || written_mask !== emit_mask || written_mask[bad_m] ||
            !written_mask[good_m] || !lane_seen[good_m*LANES+good_lane] ||
            {out_rd_en, out_rd_valid, out_rd_lane_valid} !== '0)
            $fatal(1, "P8-G13a guard entered with incomplete readback mask=%h", written_mask);
        reference_value = expected_output(active_tile,good_m,good_lane);
        if ($isunknown(reference_value) || reference_value == 0 ||
            readback[good_m*LANES+good_lane] !== reference_value)
            $fatal(1, "P8-G13a guard missing reference m=%0d lane=%0d", good_m, good_lane);

        guarding = 1;
        dut.u_output.mem[bad_m] = {8{32'h12345678}};
        dut.u_output.mask_mem[bad_m] = 8'hff;
        out_rd_addr = 16'(bad_m);
        out_rd_lane_sel = 3'd0;
        out_rd_en = 1;
        #1;
        bad_accept = dut.rd_accept;
        bad_bram_rd = dut.u_output.rd_en;
        if (dut.u_output.mem[bad_m] !== {8{32'h12345678}} ||
            dut.u_output.mask_mem[bad_m] !== 8'hff || {bad_accept, bad_bram_rd} !== 2'b00)
            $fatal(1, "P8-G13a stale word or read enable mismatch m=%0d accept=%b bram=%b",
                   bad_m, bad_accept, bad_bram_rd);
        @(posedge clk); #2;
        bad_valid = out_rd_valid;
        bad_lane_valid = out_rd_lane_valid;
        if ({bad_valid, bad_lane_valid} !== 2'b00)
            $fatal(1, "P8-G13a stale output response m=%0d", bad_m);

        @(negedge clk);
        out_rd_addr = 16'(good_m);
        out_rd_lane_sel = 3'(good_lane);
        #1;
        good_accept = dut.rd_accept;
        good_bram_rd = dut.u_output.rd_en;
        if ({good_accept, good_bram_rd} !== 2'b11)
            $fatal(1, "P8-G13a guard blocked legal m=%0d lane=%0d", good_m, good_lane);
        @(posedge clk); #2;
        good_valid = out_rd_valid;
        good_lane_valid = out_rd_lane_valid;
        good_value = out_rd_data;
        if ({good_valid, good_lane_valid} !== 2'b11 ||
            good_value !== readback[good_m*LANES+good_lane] || good_value !== reference_value)
            $fatal(1, "P8-G13a guard legal response m=%0d lane=%0d got=%0d expected=%0d",
                   good_m, good_lane, good_value, reference_value);
        @(negedge clk); out_rd_en = 0;
        @(posedge clk); #2;
        drain_valid = out_rd_valid;
        drain_lane_valid = out_rd_lane_valid;
        if ({drain_valid, drain_lane_valid} !== 2'b00 || dut.written_q !== written_mask)
            $fatal(1, "P8-G13a unexpected response or write after guard test");

        $fdisplay(guard_csv, "%s,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                  VARIANT, active_tile.y, active_tile.x, active_tile.oc_base, written_mask,
                  bad_m, 0, bad_accept, bad_bram_rd, bad_valid, bad_lane_valid,
                  good_m, good_lane, good_accept, good_bram_rd, good_valid, good_lane_valid,
                  good_value, drain_valid, drain_lane_valid);
        $fflush(guard_csv);
        guard_count++;
        $display("P8-G13a guard origin=(%0d,%0d) oc_base=%0d rejected m=%0d, read m=%0d lane=%0d value=%0d t=%0t",
                 active_tile.y, active_tile.x, active_tile.oc_base, bad_m, good_m, good_lane, good_value, $time);
        guarding = 0;
    endtask

    always @(negedge clk) begin : drive
        int g, ct, s, m, lane, n;
        logic [15:0] want_mask;
        logic [3:0] want_live;
        completed = 0;
        start = 0;
        load_done = 0;
        fmap_wr_en = 0;
        weight_wr_en = 0;
        out_rd_en = 0;
        case (driver_state)
            DR_IDLE: if (launch) begin
                if (origin_y == 4 && origin_x == 4) begin
                    want_mask = 16'hffff;
                    want_live = 4'b1111;
                end else if (origin_y == 4 && origin_x == 12) begin
                    want_mask = 16'h3333;
                    want_live = 4'b0101;
                end else if (origin_y == 12 && origin_x == 4) begin
                    want_mask = 16'h00ff;
                    want_live = 4'b0011;
                end else if (origin_y == 12 && origin_x == 12) begin
                    want_mask = 16'h0033;
                    want_live = 4'b0001;
                end else $fatal(1, "P8-G13a unexpected origin=(%0d,%0d)", origin_y, origin_x);
                if (oc_base != 0 && oc_base != 248)
                    $fatal(1, "P8-G13a bad oc_base=%0d", oc_base);
                active_tile = {origin_y,origin_x,oc_base};
                expected_mask = requested_mask;
                build_schedule();
                if (expected_mask !== want_mask || live !== want_live ||
                    emit_mask !== (SKIP_EMPTY_OUTPUT ? want_mask : 16'hffff))
                    $fatal(1, "P8-G13a %s invalid schedule mask=%h live=%b emit=%h",
                           VARIANT, expected_mask, live, emit_mask);
                for (int i=0; i<POSITIONS*LANES; i++) readback[i] = 'x;
                cfg_valid_positions = expected_mask;
                for (int i=0; i<LANES; i++) begin
                    channel_bias[i*32 +: 32] = biases[CHANNELS+oc_base+i];
                    channel_multiplier[i*32 +: 32] = multipliers[CHANNELS+oc_base+i];
                end
                reset_left = 4;
                drive_segment = 0;
                drive_addr = 0;
                previous = '0;
                elapsed = 0;
                last_read_edge = 0;
                tile_active = 1;
                deadline = $time + 250_000*CLOCK_PERIOD;
                driver_state = DR_RESET;
            end
            DR_RESET: begin
                reset_left--;
                if (reset_left == 0) begin
                    rst_n = 1;
                    driver_state = DR_PRELOAD;
                end
            end
            DR_PRELOAD: if (skip_step == POSITIONS+1) driver_state = DR_START;
            DR_START: begin
                start = 1;
                driver_state = DR_FIRST_LOAD;
            end
            DR_FIRST_LOAD: begin
                if (starts != 1 || busy !== 1'b1 || load_req !== 1'b1)
                    $fatal(1, "P8-G13a Tile %s missing first LOAD t=%0t", VARIANT, $time);
                cfg_valid_positions = '1;
                driver_state = DR_WAIT;
            end
            DR_WAIT, DR_ACT, DR_READ: begin
                if (done || driver_state == DR_READ) begin
                    if (drive_segment != segment_count || stats.sync_reads >= read_count)
                        $fatal(1, "P8-G13a Tile %s invalid read entry segment=%0d", VARIANT, drive_segment);
                    m = read_order[stats.sync_reads]/LANES;
                    lane = read_order[stats.sync_reads]%LANES;
                    out_rd_en = 1;
                    out_rd_addr = 16'(m);
                    out_rd_lane_sel = 3'(lane);
                    if (stats.sync_reads == read_count-1) driver_state = DR_DRAIN;
                    else driver_state = DR_READ;
                    #1;
                    if (out_rd_valid !== (stats.sync_reads != 0) ||
                        out_rd_lane_valid !== (stats.sync_reads != 0) ||
                        (stats.sync_reads != 0 && out_rd_data !== previous))
                        $fatal(1, "P8-G13a Tile %s asynchronous read m=%0d lane=%0d", VARIANT, m, lane);
                end else if (load_req) begin
                    // Select the payload from the host schedule, independently of the DUT request bits.
                    if (drive_segment >= segment_count)
                        $fatal(1, "P8-G13a %s extra load request", VARIANT);
                    n = exec_id[drive_segment];
                    g = n/(CHUNKS*SLOTS);
                    ct = (n/SLOTS)%CHUNKS;
                    s = n%SLOTS;
                    if (s == 0 && (!SKIP_EMPTY_GROUP || live[g]) && drive_addr < WINDOW_BYTES) begin
                        fmap_wr_en = 1;
                        fmap_wr_addr = 16'(drive_addr);
                        fmap_wr_data = window_byte(g,ct,drive_addr);
                        drive_addr++;
                        driver_state = DR_ACT;
                    end else begin
                        // Keep the activation-to-weight gap even for empty loads.
                        drive_addr = 0;
                        driver_state = DR_WEIGHT;
                    end
                end
            end
            DR_WEIGHT: begin
                if (drive_segment >= segment_count)
                    $fatal(1, "P8-G13a %s extra weight request", VARIANT);
                n = exec_id[drive_segment];
                g = n/(CHUNKS*SLOTS);
                ct = (n/SLOTS)%CHUNKS;
                if (n%SLOTS == 0 && (!SKIP_EMPTY_GROUP || live[g]) && drive_addr < K) begin
                    weight_wr_en = 1;
                    weight_wr_addr = 16'(drive_addr);
                    weight_wr_data = weight_word(active_tile.oc_base,ct,drive_addr);
                    drive_addr++;
                end else begin
                    load_done = 1;
                    driver_state = DR_ACK;
                end
            end
            DR_ACK: begin
                if (load_req !== 1'b0)
                    $fatal(1, "P8-G13a Tile %s unconsumed ack segment=%0d", VARIANT, drive_segment);
                drive_segment++;
                drive_addr = 0;
                driver_state = DR_WAIT;
            end
            DR_DRAIN: driver_state = DR_CHECK;
            DR_CHECK: begin
                if (out_rd_valid !== 1'b0 || out_rd_lane_valid !== 1'b0)
                    $fatal(1, "P8-G13a Tile %s stale read response t=%0t", VARIANT, $time);
                check_tile();
                tile_active = 0;
                if (SKIP_EMPTY_OUTPUT && emit_mask != 16'hffff) check_read_guard();
                rst_n = 0;
                driver_state = DR_IDLE;
                completed = 1;
            end
            default: $fatal(1, "P8-G13a Tile %s bad driver state", VARIANT);
        endcase
    end
endmodule
