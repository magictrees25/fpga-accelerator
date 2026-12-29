`timescale 1ns / 1ps

// Compile the P8-F single-Tile TB first for its fixture and performance packages.
// G1 uses the original top-left Tile. G2 enables the physical-center mask.
module p8g1_layer31_tile_case #(
    parameter bit SQUARE = 0,
    parameter bit MASK_TAIL_CENTERS = 0,
    parameter bit FULL_LAYER = 0
) (
    input logic clk, launch,
    input int origin_y, origin_x, oc_base, segment_csv, readback_csv,
    input logic [255:0] tail_lanes,
    output logic completed,
    output p8f_layer31_tile_perf::perf_t result
);
    import p8f_layer31_fixture::*;
    import p8f_layer31_tile_perf::*;

    localparam string VARIANT = SQUARE ? "reuse_2x2" : "reuse_1x4";
    localparam int GROUPS = 4, SLOTS = 4, PAIRS_PER_SEGMENT = K/2;
    localparam int WINDOW_ROWS = SQUARE ? 4 : 3;
    localparam int WINDOW_COLS = SQUARE ? 4 : 6;
    localparam int WINDOW_BYTES = WINDOW_ROWS*WINDOW_COLS*CHUNK_C;
    localparam int LOADS = GROUPS*CHUNKS;
    localparam logic [2:0] IDLE = 3'd0, LOAD = 3'd1, START_K = 3'd2, WAIT_K = 3'd3,
                           SEND_POST = 3'd4, WAIT_POST = 3'd5, FINISH = 3'd6;

    logic rst_n = 0, start = 0, load_done = 0;
    logic [1:0] cfg_mode = 2'd2;  // P7-F's 3x3/s1 mode for layer3.1.conv1.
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
    wire [255:0] skip_wr_data = 256'd0;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n || !tile_active) skip_step <= '0;
        else if (skip_step <= POSITIONS) skip_step <= skip_step + 5'd1;
    end

    wire [1:0] actual_group;
    if (SQUARE) begin : g_tile
        fpga_system_top_p8g1_layer3_1_reuse2x2_tile #(
            .ACT_REUSE(1'b1), .MASK_TAIL_CENTERS(MASK_TAIL_CENTERS)
        ) dut (.*);
        assign sum_valid = dut.sum_wr_en;
        assign sum_data = dut.next_sum;
        assign actual_group = dut.group_id;
    end else begin : g_tile
        fpga_system_top_p8f_layer3_1_reuse4_tile #(
            .ACT_REUSE(1'b1), .MASK_TAIL_CENTERS(MASK_TAIL_CENTERS)
        ) dut (.*);
        assign sum_valid = dut.sum_wr_en;
        assign sum_data = dut.next_sum;
        assign actual_group = dut.m_idx[3:2];
    end

    // A live mask change after start must not affect a running Tile.
    if (MASK_TAIL_CENTERS) begin : check_mask
        always @(posedge clk) begin
            if (rst_n && busy && g_tile.dut.gen_tail_mask.valid_positions_q !== expected_mask)
                $fatal(1, "P8-G2 %s latched mask mismatch", VARIANT);
            if (rst_n && g_tile.dut.pair_req_en &&
                g_tile.dut.gen_tail_mask.valid_center_q !== expected_mask[load_m_addr])
                $fatal(1, "P8-G2 %s center mask mismatch m=%0d", VARIANT, load_m_addr);
        end
    end

    wire [1:0] actual_slot = g_tile.dut.slot_idx;
    wire [2:0] tile_state = g_tile.dut.state;
    wire [1:0] act_banks = g_tile.dut.u_activation.bank_wr_en;
    wire [1:0] wgt_banks = g_tile.dut.u_weight.bank_wr_en;
    wire [15:0] act_bank_wr_addr = g_tile.dut.u_activation.bank_wr_addr;
    wire [15:0] wgt_bank_wr_addr = g_tile.dut.u_weight.bank_wr_addr;
    wire [15:0] act_pair_addr = g_tile.dut.u_activation.rd_addr;
    wire pair_req = g_tile.dut.pair_req_en;
    wire feed_valid = g_tile.dut.feed_valid;
    wire [15:0] fetch_k = g_tile.dut.fetch_k_base;
    wire [15:0] feed_k = g_tile.dut.k_base;
    wire act_rsp_valid = g_tile.dut.act_valid;
    wire [1:0] wgt_rsp_valid = g_tile.dut.wgt_rsp_valid;
    wire [15:0] raw_pair = g_tile.dut.u_activation.rd_data;
    wire [15:0] act_pair = g_tile.dut.act_pair_packed;
    wire [127:0] wgt_pair = g_tile.dut.wgt_pair_packed;
    wire [7:0] post_valid = g_tile.dut.post_valid;
    wire [255:0] post_data = g_tile.dut.post_data;
    wire post_write = g_tile.dut.u_output.wr_en;
    wire [15:0] post_addr = g_tile.dut.u_output.wr_addr;

    tile_t active_tile;
    perf_t stats;
    int starts, dones, skips, sums, posts, post_starts;
    int seg_act_writes, seg_wgt_writes, seg_reqs, seg_feeds;
    int ack_act_writes, ack_wgt_writes;
    logic [1:0] ack_group, ack_ct, ack_slot;
    logic [3:0] ack_m;
    bit prev_pair_req, prev_read_req;
    bit [POSITIONS-1:0] posted;
    logic signed [31:0] readback[0:POSITIONS*LANES-1];
    time deadline;

    // The monitor uses explicit physical positions, independent of the RTL bit order.
    function automatic int expected_m(input int group_id, slot);
        logic [15:0] positions;
        if (!SQUARE) return group_id*SLOTS + slot;
        // Each hexadecimal digit is one physical m, slot 0 at the left.
        case (group_id)
            0: positions = 16'h0145;
            1: positions = 16'h2367;
            2: positions = 16'h89cd;
            3: positions = 16'habef;
            default: $fatal(1, "P8-G1 %s invalid group=%0d", VARIANT, group_id);
        endcase
        return int'(positions[15-4*slot -: 4]);
    endfunction

    function automatic bit is_padding(input int y, x);
        return y < 0 || y >= SIDE || x < 0 || x >= SIDE;
    endfunction

    function automatic logic [7:0] window_byte(input int group_id, ct, addr);
        int gy, gx, y, x, ci;
        gy = SQUARE ? 2*(group_id/2) : group_id;
        gx = SQUARE ? 2*(group_id%2) : 0;
        y = active_tile.y + gy + addr/(WINDOW_COLS*CHUNK_C) - 1;
        x = active_tile.x + gx + (addr/CHUNK_C)%WINDOW_COLS - 1;
        ci = ct*CHUNK_C + addr%CHUNK_C;
        if (is_padding(y,x)) return 8'd0;
        return input_q[(y*SIDE+x)*CHANNELS+ci];
    endfunction

    // The G2 top supplies the checked tail.mem values for this output group.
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

    // Window writes count geometric padding. FEED also counts all taps of masked centers.
    function automatic int padding_bytes(input bit window);
        int pixels, m, rows, cols, count;
        pixels = 0;
        count = window ? GROUPS : POSITIONS;
        rows = window ? WINDOW_ROWS : 3;
        cols = window ? WINDOW_COLS : 3;
        for (int i=0; i<count; i++) begin
            m = window ? expected_m(i,0) : i;
            for (int y=0; y<rows; y++)
                for (int x=0; x<cols; x++)
                    if ((!window && !valid_m(active_tile,m)) ||
                        is_padding(active_tile.y + m/TILE + y - 1,
                                   active_tile.x + m%TILE + x - 1)) pixels++;
        end
        return pixels*CHANNELS;
    endfunction

    always @(posedge clk) begin : observe
        int g, ct, s, m, base_m, k, want_addr, act_bytes, wgt_words, post_m;
        int y, x, channel;
        logic signed [31:0] want;
        logic [7:0] want_byte;
        logic [15:0] want_act, want_raw;
        logic [63:0] want_pe;
        logic [127:0] want_wgt;

        if (!rst_n || !tile_active) begin
            if (rst_n && (busy || done || load_req || feed_valid || sum_valid ||
                          post_valid !== 8'h00 || out_rd_valid))
                $fatal(1, "P8-G1 %s activity outside Tile t=%0t", VARIANT, $time);
            stats = '0;
            starts = 0; dones = 0; skips = 0; sums = 0; posts = 0; post_starts = 0;
            seg_act_writes = 0; seg_wgt_writes = 0; seg_reqs = 0; seg_feeds = 0;
            prev_pair_req = 0; prev_read_req = 0; posted = '0;
        end else begin
            if ($time >= deadline)
                $fatal(1, "P8-G1 %s timeout sums=%0d posts=%0d state=%0d", VARIANT, sums, posts, tile_state);
            if ($isunknown({tile_state, start, done, busy, load_req, load_act_req, load_weight_req,
                            load_done, load_m_addr, load_c_tile, actual_group, actual_slot,
                            skip_wr_en, fmap_wr_en, weight_wr_en, out_rd_en, out_rd_valid,
                            out_rd_lane_valid, pair_req, feed_valid, sum_valid, post_valid, post_write,
                            g_tile.dut.raw_valid, g_tile.dut.k_done}) || any_overflow !== 1'b0)
                $fatal(1, "P8-G1 %s unknown control or overflow segment=%0d t=%0t", VARIANT, sums, $time);
            if (busy !== (tile_state != IDLE && tile_state != FINISH) ||
                done !== (tile_state == FINISH) || load_req !== (tile_state == LOAD) ||
                g_tile.dut.raw_valid !== (tile_state == SEND_POST) ||
                sum_valid !== (tile_state == WAIT_K && g_tile.dut.k_done) ||
                post_write !== (post_valid == 8'hff))
                $fatal(1, "P8-G1 %s state/enable mismatch state=%0d t=%0t", VARIANT, tile_state, $time);
            // Single-Tile runs sample the first read on the FINISH edge.
            if (done) begin
                if (starts != 1 || dones != 0 || sums != SEGMENTS || posts != POSITIONS || !(&posted))
                    $fatal(1, "P8-G1 %s early or duplicate done sums=%0d posts=%0d", VARIANT, sums, posts);
                dones++;
            end
            if (out_rd_en && (busy || dones != 1))
                $fatal(1, "P8-G1 %s illegal read state=%0d busy=%b dones=%0d t=%0t",
                       VARIANT, tile_state, busy, dones, $time);
            if ((fmap_wr_en && weight_wr_en) || (load_done && (fmap_wr_en || weight_wr_en)) ||
                (skip_wr_en && (starts != 0 || start)))
                $fatal(1, "P8-G1 %s overlapping transfers t=%0t", VARIANT, $time);
            if (out_rd_valid !== prev_read_req || out_rd_lane_valid !== prev_read_req)
                $fatal(1, "P8-G1 %s read latency mismatch t=%0t", VARIANT, $time);
            prev_read_req = out_rd_en;
            if (skip_wr_en) begin
                if (skips >= POSITIONS || skip_wr_addr !== 4'(skips) || skip_wr_data !== 256'd0)
                    $fatal(1, "P8-G %s skip preload expected_m=%0d actual_m=%h data=%h step=%0d t=%0t",
                           VARIANT, skips, skip_wr_addr, skip_wr_data, skip_step, $time);
                skips++;
            end
            if (start) begin
                if (tile_state != IDLE || starts != 0 || skips != POSITIONS ||
                    cfg_mode !== 2'd2 || cfg_valid_positions !== expected_mask ||
                    $isunknown({channel_bias,channel_multiplier}))
                    $fatal(1, "P8-G1 %s invalid start t=%0t", VARIANT, $time);
                starts++;
            end
            case (tile_state)
                LOAD:      stats.load_cycles++;
                START_K:   stats.start_k_cycles++;
                WAIT_K:    stats.wait_k_cycles++;
                SEND_POST: stats.send_post_cycles++;
                WAIT_POST: stats.wait_post_cycles++;
                IDLE, FINISH: ;
                default: $fatal(1, "P8-G1 %s invalid state=%0d", VARIANT, tile_state);
            endcase

            // Segment identity comes from the number of completed sums.
            // During the final four posts sums is already 64.
            if (tile_state == LOAD || tile_state == START_K || tile_state == WAIT_K) begin
                if (sums >= SEGMENTS || starts != 1)
                    $fatal(1, "P8-G1 %s unexpected segment=%0d", VARIANT, sums);
                g = sums/(CHUNKS*SLOTS);
                ct = (sums/SLOTS)%CHUNKS;
                s = sums%SLOTS;
                m = expected_m(g,s);
                base_m = expected_m(g,0);
                act_bytes = (s == 0) ? WINDOW_BYTES : 0;
                wgt_words = (s == 0) ? K : 0;
                if (actual_group !== 2'(g) || actual_slot !== 2'(s) ||
                    load_m_addr !== 4'(m) || load_c_tile !== 2'(ct) || posts != g*SLOTS ||
                    load_act_req !== (load_req && s == 0) || load_weight_req !== (load_req && s == 0))
                    $fatal(1, "P8-G1 %s segment=%0d expected g=%0d ct=%0d s=%0d m=%0d got g=%0d ct=%0d s=%0d m=%0d act=%b wgt=%b",
                           VARIANT, sums, g, ct, s, m, actual_group, load_c_tile, actual_slot,
                           load_m_addr, load_act_req, load_weight_req);
            end else if (load_act_req || load_weight_req || load_done || fmap_wr_en || weight_wr_en ||
                         pair_req || feed_valid || sum_valid) begin
                $fatal(1, "P8-G1 %s unexpected segment activity state=%0d", VARIANT, tile_state);
            end

            if (act_banks !== (fmap_wr_en ? (2'b01 << fmap_wr_addr[0]) : 2'b00) ||
                wgt_banks !== (weight_wr_en ? (2'b01 << weight_wr_addr[0]) : 2'b00))
                $fatal(1, "P8-G1 %s bank write mismatch segment=%0d act=%b wgt=%b", VARIANT, sums, act_banks, wgt_banks);
            if (|act_banks) begin
                if (!load_act_req || seg_act_writes >= act_bytes || seg_wgt_writes != 0 ||
                    fmap_wr_addr !== 16'(seg_act_writes) || act_bank_wr_addr !== 16'(seg_act_writes/2))
                    $fatal(1, "P8-G1 %s activation address segment=%0d got=%0d expected=%0d",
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
                    $fatal(1, "P8-G1 %s activation data segment=%0d addr=%0d got=%h expected=%h",
                           VARIANT, sums, fmap_wr_addr, fmap_wr_data, want_byte);
                seg_act_writes++;
                stats.activation_writes8++;
            end
            if (|wgt_banks) begin
                if (!load_weight_req || seg_act_writes != act_bytes || seg_wgt_writes >= wgt_words ||
                    weight_wr_addr !== 16'(seg_wgt_writes) || wgt_bank_wr_addr !== 16'(seg_wgt_writes/2) ||
                    $isunknown(weight_wr_data) || weight_wr_data !== weight_word(active_tile.oc_base,ct,seg_wgt_writes))
                    $fatal(1, "P8-G1 %s weight write segment=%0d addr=%0d expected=%0d",
                           VARIANT, sums, weight_wr_addr, seg_wgt_writes);
                seg_wgt_writes++;
                stats.weight_writes64++;
            end
            if (load_done) begin
                if (!load_req || stats.load_acks != sums || seg_act_writes != act_bytes || seg_wgt_writes != wgt_words)
                    $fatal(1, "P8-G1 %s ack segment=%0d act=%0d/%0d wgt=%0d/%0d",
                           VARIANT, sums, seg_act_writes, act_bytes, seg_wgt_writes, wgt_words);
                // Retain the observed identity and counts until the matching sum write.
                ack_group = actual_group;
                ack_ct = load_c_tile;
                ack_slot = actual_slot;
                ack_m = load_m_addr;
                ack_act_writes = seg_act_writes;
                ack_wgt_writes = seg_wgt_writes;
                stats.load_acks++;
                if (seg_act_writes != 0) stats.act_loads++;
                if (seg_wgt_writes != 0) stats.weight_loads++;
                if (seg_act_writes == 0 && seg_wgt_writes == 0) stats.empty_acks++;
                seg_act_writes = 0;
                seg_wgt_writes = 0;
            end

            if (g_tile.dut.clear_pipe !== (pair_req && seg_reqs == 0) ||
                g_tile.dut.clear_acc !== g_tile.dut.clear_pipe ||
                g_tile.dut.valid_reset !== g_tile.dut.clear_pipe ||
                g_tile.dut.data_valid_in !== (feed_valid && seg_feeds == 0))
                $fatal(1, "P8-G1 %s PE control mismatch segment=%0d k=%0d", VARIANT, sums, feed_k);
            if (feed_valid !== prev_pair_req || act_rsp_valid !== prev_pair_req ||
                wgt_rsp_valid !== {2{prev_pair_req}})
                $fatal(1, "P8-G1 %s pair latency segment=%0d k=%0d", VARIANT, sums, feed_k);
            prev_pair_req = pair_req;
            if (pair_req) begin
                k = 2*seg_reqs;
                y = m/TILE - base_m/TILE + k/(3*CHUNK_C);
                x = m%TILE - base_m%TILE + (k/CHUNK_C)%3;
                want_addr = (y*WINDOW_COLS + x)*(CHUNK_C/2) + (k%CHUNK_C)/2;
                if (tile_state != WAIT_K || stats.load_acks != sums+1 || seg_reqs >= PAIRS_PER_SEGMENT ||
                    want_addr < 0 || want_addr >= WINDOW_BYTES/2 ||
                    fetch_k !== 16'(k) || act_pair_addr !== 16'(want_addr) ||
                    g_tile.dut.u_activation.rd_accept !== 1'b1 ||
                    g_tile.dut.u_weight.bank_rd_en !== 2'b11 ||
                    g_tile.dut.u_weight.bank_rd_addr[0] !== 16'(k/2) ||
                    g_tile.dut.u_weight.bank_rd_addr[1] !== 16'(k/2))
                    $fatal(1, "P8-G1 %s request segment=%0d k=%0d/%0d act_addr=%0d/%0d",
                           VARIANT, sums, fetch_k, k, act_pair_addr, want_addr);
                seg_reqs++;
                stats.pair_reqs++;
            end
            if (feed_valid) begin
                k = 2*seg_feeds;
                if (tile_state != WAIT_K || seg_feeds >= PAIRS_PER_SEGMENT || feed_k !== 16'(k))
                    $fatal(1, "P8-G1 %s FEED sequence segment=%0d k=%0d/%0d", VARIANT, sums, feed_k, k);
                // Read the image directly, independently of window construction and pair addressing.
                want_raw = {raw_activation(active_tile,m,ct,k+1),raw_activation(active_tile,m,ct,k)};
                want_act = {activation(active_tile,m,ct,k+1),activation(active_tile,m,ct,k)};
                want_wgt = {weight_word(active_tile.oc_base,ct,k+1),weight_word(active_tile.oc_base,ct,k)};
                if ($isunknown(want_raw) || raw_pair !== want_raw)
                    $fatal(1, "P8-G Tile %s raw BRAM m=%0d ct=%0d k=%0d got=%h expected=%h",
                           VARIANT, m, ct, k, raw_pair, want_raw);
                if (!valid_m(active_tile,m)) begin
                    if (raw_pair[7:0] != 0) stats.masked_nonzero_bytes++;
                    if (raw_pair[15:8] != 0) stats.masked_nonzero_bytes++;
                end
                if ($isunknown({want_act,want_wgt}) || act_pair !== want_act || wgt_pair !== want_wgt)
                    $fatal(1, "P8-G1 %s FEED data m=%0d ct=%0d k=%0d act=%h/%h wgt=%h/%h",
                           VARIANT, m, ct, k, act_pair, want_act, wgt_pair, want_wgt);
                want_pe = '0;
                want_pe[(k%LANES)*8 +: 16] = want_act;
                if (g_tile.dut.act_in_packed !== want_pe || g_tile.dut.wgt_pair_in_packed !== want_wgt ||
                    g_tile.dut.array_enable !== 1'b1)
                    $fatal(1, "P8-G1 %s PE inputs m=%0d ct=%0d k=%0d", VARIANT, m, ct, k);
                if (kernel_padding(m,k)) stats.pad_feed8++;
                if (kernel_padding(m,k+1)) stats.pad_feed8++;
                seg_feeds++;
                stats.pair_feeds++;
            end

            if (sum_valid) begin
                if (stats.load_acks != sums+1 || seg_reqs != PAIRS_PER_SEGMENT || seg_feeds != PAIRS_PER_SEGMENT ||
                    {ack_group,ack_ct,ack_slot,ack_m} !== {actual_group,load_c_tile,actual_slot,load_m_addr})
                    $fatal(1, "P8-G1 %s sum segment=%0d reqs=%0d feeds=%0d", VARIANT, sums, seg_reqs, seg_feeds);
                for (int lane=0; lane<LANES; lane++) begin
                    want = expected_sum(active_tile,m,ct,lane);
                    if ($isunknown(want) || sum_data[lane*32 +: 32] !== want)
                        $fatal(1, "P8-G1 %s INT32 m=%0d ct=%0d lane=%0d got=%0d expected=%0d",
                               VARIANT, m, ct, lane, $signed(sum_data[lane*32 +: 32]), want);
                end
                if (ct == CHUNKS-1) stats.final_acc_checked += LANES;
                else stats.prefixes_checked += LANES;
                if (MASK_TAIL_CENTERS)
                    $fdisplay(segment_csv, "%s,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                              VARIANT, active_tile.y, active_tile.x, active_tile.oc_base, sums,
                              ack_group, ack_ct, ack_slot, ack_m, ack_act_writes, ack_wgt_writes, seg_feeds);
                else
                    $fdisplay(segment_csv, "%s,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                              VARIANT, sums, ack_group, ack_ct, ack_slot, ack_m, ack_act_writes, ack_wgt_writes, seg_feeds);
                $fflush(segment_csv);
                seg_reqs = 0;
                seg_feeds = 0;
                sums++;
            end

            if (tile_state == SEND_POST || tile_state == WAIT_POST) begin
                if (posts >= POSITIONS)
                    $fatal(1, "P8-G1 %s extra post=%0d", VARIANT, posts);
                post_m = expected_m(posts/SLOTS,posts%SLOTS);
                if (sums != (posts/SLOTS+1)*SLOTS*CHUNKS || actual_group !== 2'(posts/SLOTS) ||
                    actual_slot !== 2'(posts%SLOTS) || load_m_addr !== 4'(post_m) ||
                    load_c_tile !== 2'(CHUNKS-1) || posted[post_m] ||
                    g_tile.dut.skip_mem[post_m] !== 256'd0 || post_addr !== 16'(post_m))
                    $fatal(1, "P8-G1 %s post identity p=%0d m=%0d/%0d sums=%0d",
                           VARIANT, posts, load_m_addr, post_m, sums);
                if (tile_state == SEND_POST) begin
                    if (post_starts != posts)
                        $fatal(1, "P8-G1 %s duplicate post launch m=%0d", VARIANT, post_m);
                    post_starts++;
                end
                if (post_starts != posts+1)
                    $fatal(1, "P8-G1 %s missing post launch m=%0d", VARIANT, post_m);
                for (int lane=0; lane<LANES; lane++) begin
                    want = expected_sum(active_tile,post_m,CHUNKS-1,lane);
                    if ($isunknown(want) || g_tile.dut.post_input[lane*32 +: 32] !== want)
                        $fatal(1, "P8-G1 %s post input m=%0d lane=%0d", VARIANT, post_m, lane);
                end
            end
            if (post_valid != 8'h00) begin
                if (tile_state != WAIT_POST || post_valid != 8'hff || !post_write ||
                    g_tile.dut.u_output.wr_mask !== 8'hff || g_tile.dut.u_output.wr_data !== post_data)
                    $fatal(1, "P8-G1 %s invalid BRAM write m=%0d valid=%h", VARIANT, load_m_addr, post_valid);
                for (int lane=0; lane<LANES; lane++) begin
                    want = expected_post(post_m,lane);
                    if ($isunknown(want) || post_data[lane*32 +: 32] !== want)
                        $fatal(1, "P8-G1 %s post m=%0d lane=%0d got=%0d expected=%0d",
                               VARIANT, post_m, lane, $signed(post_data[lane*32 +: 32]), want);
                end
                posted[post_m] = 1;
                posts++;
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
        int m, lane;
        logic signed [31:0] want;
        if (start) accepted = $time;
        if (out_rd_en) begin
            m = stats.sync_reads/LANES;
            lane = stats.sync_reads%LANES;
            if (stats.sync_reads == POSITIONS*LANES-1) last_read_edge = $time;
            #2;
            want = expected_post(m,lane);
            if ($isunknown(want) || out_rd_valid !== 1'b1 || out_rd_lane_valid !== 1'b1 ||
                out_rd_data !== want || !posted[m])
                $fatal(1, "P8-G1 %s read m=%0d lane=%0d got=%0d expected=%0d",
                       VARIANT, m, lane, out_rd_data, want);
            previous = out_rd_data;
            readback[m*LANES+lane] = out_rd_data;
            if (MASK_TAIL_CENTERS)
                $fdisplay(readback_csv, "%s,%0d,%0d,%0d,%0d,%0d,%0d",
                          VARIANT, active_tile.y, active_tile.x, active_tile.oc_base, m, lane, $signed(out_rd_data));
            else
                $fdisplay(readback_csv, "%s,%0d,%0d,%0d", VARIANT, m, lane, $signed(out_rd_data));
            if (valid_m(active_tile,m)) stats.valid_reads++;
            else stats.tail_reads++;
            stats.sync_reads++;
        end
    end

    task automatic check_tile(input time elapsed);
        if (elapsed == 0 || elapsed % CLOCK_PERIOD != 0)
            $fatal(1, "P8-G1 %s done off clock grid t=%0t", VARIANT, $time);
        if (starts != 1 || dones != 1 || skips != POSITIONS || sums != SEGMENTS ||
            posts != POSITIONS || post_starts != POSITIONS || !(&posted) ||
            stats.load_acks != SEGMENTS || stats.act_loads != LOADS || stats.weight_loads != LOADS ||
            stats.empty_acks != SEGMENTS-LOADS ||
            stats.activation_writes8 != LOADS*WINDOW_BYTES || stats.weight_writes64 != LOADS*K ||
            stats.pad_write8 != padding_bytes(1) || stats.pad_feed8 != padding_bytes(0) ||
            stats.pair_reqs != SEGMENTS*PAIRS_PER_SEGMENT || stats.pair_feeds != SEGMENTS*PAIRS_PER_SEGMENT ||
            stats.prefixes_checked != (CHUNKS-1)*POSITIONS*LANES || stats.final_acc_checked != POSITIONS*LANES ||
            stats.post_values != POSITIONS*LANES || stats.sync_reads != POSITIONS*LANES ||
            stats.valid_reads != $countones(expected_mask)*LANES ||
            stats.tail_reads != POSITIONS*LANES-stats.valid_reads ||
            (stats.tail_reads != 0 && stats.masked_nonzero_bytes == 0))
            $fatal(1, "P8-G1 %s coverage acks=%0d act=%0d wgt=%0d pad_write=%0d pad_feed=%0d req=%0d feed=%0d sums=%0d post=%0d reads=%0d",
                   VARIANT, stats.load_acks, stats.activation_writes8, stats.weight_writes64,
                   stats.pad_write8, stats.pad_feed8, stats.pair_reqs, stats.pair_feeds,
                   sums, stats.post_values, stats.sync_reads);
        stats.start_to_done = int'(elapsed/CLOCK_PERIOD);
        if (stats.start_to_done != stats.load_cycles + stats.start_k_cycles + stats.wait_k_cycles +
                                   stats.send_post_cycles + stats.wait_post_cycles)
            $fatal(1, "P8-G1 %s FSM total differs from start-to-done=%0d", VARIANT, stats.start_to_done);
    endtask

    always @(negedge clk) begin : drive
        int g, ct, s, m, lane;
        completed = 0;
        start = 0;
        load_done = 0;
        fmap_wr_en = 0;
        weight_wr_en = 0;
        out_rd_en = 0;
        case (driver_state)
            DR_IDLE: if (launch) begin
                if (origin_y < 0 || origin_y >= SIDE || origin_x < 0 || origin_x >= SIDE ||
                    oc_base < 0 || oc_base+LANES > CHANNELS)
                    $fatal(1, "P8-G Tile %s invalid origin or output channel group", VARIANT);
                active_tile = {origin_y,origin_x,oc_base};
                expected_mask = requested_mask;
                if (!MASK_TAIL_CENTERS && expected_mask != 16'hffff)
                    $fatal(1, "P8-G Tile %s tail requires center masking", VARIANT);
                cfg_valid_positions = expected_mask;
                for (int i=0; i<LANES; i++) begin
                    channel_bias[i*32 +: 32] = biases[oc_base+i];
                    channel_multiplier[i*32 +: 32] = multipliers[oc_base+i];
                end
                reset_left = 4;
                drive_segment = 0;
                drive_addr = 0;
                previous = '0;
                elapsed = 0;
                last_read_edge = 0;
                tile_active = 1;
                deadline = $time + 250_000*CLOCK_PERIOD;
                // P8-F resets once per sweep and preloads skip on every Tile.
                driver_state = rst_n ? DR_PRELOAD : DR_RESET;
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
                    $fatal(1, "P8-G Tile %s missing first LOAD t=%0t", VARIANT, $time);
                cfg_valid_positions = '1;
                driver_state = DR_WAIT;
            end
            DR_WAIT, DR_ACT, DR_READ: begin
                if (FULL_LAYER && done) begin
                    // Match the P8-F HOST_WAIT -> HOST_READ transition.
                    driver_state = DR_READ;
                end else if (done || driver_state == DR_READ) begin
                    if (drive_segment != SEGMENTS || stats.sync_reads >= POSITIONS*LANES)
                        $fatal(1, "P8-G Tile %s invalid read entry segment=%0d", VARIANT, drive_segment);
                    m = stats.sync_reads/LANES;
                    lane = stats.sync_reads%LANES;
                    out_rd_en = 1;
                    out_rd_addr = 16'(m);
                    out_rd_lane_sel = 3'(lane);
                    if (stats.sync_reads == POSITIONS*LANES-1) driver_state = DR_DRAIN;
                    else driver_state = DR_READ;
                    #1;
                    if (out_rd_valid !== (stats.sync_reads != 0) ||
                        out_rd_lane_valid !== (stats.sync_reads != 0) ||
                        (stats.sync_reads != 0 && out_rd_data !== previous))
                        $fatal(1, "P8-G Tile %s asynchronous read m=%0d lane=%0d", VARIANT, m, lane);
                end else if (load_req) begin
                    // Select the payload from the host schedule, independently of the DUT request bits.
                    g = drive_segment/(CHUNKS*SLOTS);
                    ct = (drive_segment/SLOTS)%CHUNKS;
                    s = drive_segment%SLOTS;
                    if (s == 0 && drive_addr < WINDOW_BYTES) begin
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
                ct = (drive_segment/SLOTS)%CHUNKS;
                if (drive_segment%SLOTS == 0 && drive_addr < K) begin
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
                    $fatal(1, "P8-G Tile %s unconsumed ack segment=%0d", VARIANT, drive_segment);
                drive_segment++;
                drive_addr = 0;
                driver_state = DR_WAIT;
            end
            DR_DRAIN: driver_state = DR_CHECK;
            DR_CHECK: begin
                if (out_rd_valid !== 1'b0 || out_rd_lane_valid !== 1'b0)
                    $fatal(1, "P8-G Tile %s stale read response t=%0t", VARIANT, $time);
                check_tile(elapsed);
                result = stats;
                $fflush(readback_csv);
                tile_active = 0;
                if (!FULL_LAYER) rst_n = 0;
                driver_state = DR_IDLE;
                completed = 1;
            end
            default: $fatal(1, "P8-G Tile %s bad driver state", VARIANT);
        endcase
    end
endmodule

module tb_p8g1_layer31_tile_perf;
    import p8f_layer31_fixture::*;
    import p8f_layer31_tile_perf::*;
    logic clk = 0;
    always #(CLOCK_PERIOD/2) clk = ~clk;

    int perf_csv, segment_csv, readback_csv;
    logic launch_baseline = 0, launch_square = 0;
    wire baseline_done, square_done;
    perf_t a, b;
    p8g1_layer31_tile_case #(.SQUARE(1'b0)) baseline (
        .clk(clk), .launch(launch_baseline), .origin_y(0), .origin_x(0), .oc_base(0), .tail_lanes('0),
        .segment_csv(segment_csv), .readback_csv(readback_csv), .completed(baseline_done), .result(a)
    );
    p8g1_layer31_tile_case #(.SQUARE(1'b1)) square (
        .clk(clk), .launch(launch_square), .origin_y(0), .origin_x(0), .oc_base(0), .tail_lanes('0),
        .segment_csv(segment_csv), .readback_csv(readback_csv), .completed(square_done), .result(b)
    );
    task automatic report(input string variant, input perf_t s);
        $display("PERF P8-G1 %s start_to_done=%0d acks=%0d act_loads=%0d weight_loads=%0d weight_writes64=%0d activation_writes8=%0d pair_FEED=%0d empty_acks=%0d",
                 variant,s.start_to_done,s.load_acks,s.act_loads,s.weight_loads,s.weight_writes64,s.activation_writes8,s.pair_feeds,s.empty_acks);
        $display("P8-G1 %s LOAD=%0d START_K=%0d WAIT_K=%0d SEND_POST=%0d WAIT_POST=%0d",
                 variant,s.load_cycles,s.start_k_cycles,s.wait_k_cycles,s.send_post_cycles,s.wait_post_cycles);
        $fdisplay(perf_csv,"%s,1,0,0,0,1,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,0,%0d,%0d,%0d,%0d,%0d,%0d",
                  variant,s.start_to_done,s.load_acks,s.act_loads,s.weight_loads,s.weight_writes64,
                  s.activation_writes8,s.pad_write8,s.pair_reqs,s.pair_feeds,s.pad_feed8,s.prefixes_checked,
                  s.final_acc_checked,s.post_values,s.sync_reads,s.empty_acks,s.load_cycles,s.start_k_cycles,
                  s.wait_k_cycles,s.send_post_cycles,s.wait_post_cycles);
        $fflush(perf_csv);
    endtask

    // Covers stalled waits even if the driver never receives a request or done.
    initial begin
        #(510_000*CLOCK_PERIOD);
        $fatal(1, "P8-G1 top watchdog expired");
    end

    initial begin
        string dir;
        int saved, bytes_saved;
        if (!$value$plusargs("P7F_LAYER31_DATA_DIR=%s",dir))
            $fatal(1, "P8-G1 requires +P7F_LAYER31_DATA_DIR");
        $display("P8-G1 layer3.1.conv1 origin=(0,0) oc=0..7 vectors=%s", dir);
        load_vectors(dir);
        perf_csv = $fopen("p8g1_tile_perf.csv","w");
        segment_csv = $fopen("p8g1_segments.csv","w");
        readback_csv = $fopen("p8g1_readback.csv","w");
        if (!perf_csv || !segment_csv || !readback_csv)
            $fatal(1, "P8-G1 cannot create CSV files");
        $fdisplay(perf_csv,"variant,conv,origin_y,origin_x,oc_base,pipelined_post,start_to_done,load_acks,act_loads,weight_loads,weight_writes64,activation_writes8,pad_write8,pair_req,pair_FEED,pad_feed8,prefix_int32,final_int32,post_values,sync_int8_reads,errors,empty_acks,load_cycles,start_k_cycles,wait_k_cycles,send_post_cycles,wait_post_cycles");
        $fdisplay(segment_csv, "variant,segment,group_id,ct,slot,m,activation_writes8,weight_writes64,pair_FEED");
        $fdisplay(readback_csv, "variant,m,lane,value");

        @(posedge clk);
        launch_baseline = 1;
        @(posedge clk); launch_baseline = 0;
        @(posedge baseline_done);
        @(posedge clk);
        launch_square = 1;
        @(posedge clk); launch_square = 0;
        @(posedge square_done);
        for (int i=0; i<POSITIONS*LANES; i++) begin
            if (baseline.readback[i] !== square.readback[i])
                $fatal(1, "P8-G1 mismatch m=%0d lane=%0d 1x4=%0d 2x2=%0d",
                       i/LANES, i%LANES, baseline.readback[i], square.readback[i]);
        end
        report("reuse_1x4",a);
        report("reuse_2x2",b);
        $fclose(perf_csv);
        $fclose(segment_csv);
        $fclose(readback_csv);

        saved = int'(a.start_to_done) - int'(b.start_to_done);
        bytes_saved = int'(a.activation_writes8) - int'(b.activation_writes8);
        $display("PERF P8-G1 measured 1x4->2x2 saved_cycles=%0d reduction_pct=%0.4f speedup=%0.4f extra_cost=%0d",
                 saved, 100.0*saved/a.start_to_done, real'(a.start_to_done)/real'(b.start_to_done),
                 bytes_saved-saved);
        $display("PASS: P8-G1 layer3.1.conv1 tile 1x4 vs 2x2 functional checks");
        $finish;
    end
endmodule
