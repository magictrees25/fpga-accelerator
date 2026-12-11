`timescale 1ns / 1ps

// Full host-scheduled layer4.0 block on one Tile, with one reset across all phases.
module tb_fpga_system_top_p8c_layer4_0_block #(
    parameter bit CHAIN_MODE = 1'b0
);
    localparam int PROJECTION = 0, CONV1 = 1, CONV2 = 2;
    localparam int INPUT_SIDE = 14, INPUT_C = 256, SIDE = 7, CHANNELS = 512;
    localparam int INPUTS = INPUT_SIDE*INPUT_SIDE*INPUT_C, PLANE = SIDE*SIDE*CHANNELS;
    localparam int TILE = 4, POSITIONS = TILE*TILE, SLOTS = 4, LANES = 8, CHUNK_C = 64;
    localparam int TILES_PER_AXIS = (SIDE+TILE-1)/TILE, OC_GROUPS = CHANNELS/LANES;
    localparam int PHASE_TILES = TILES_PER_AXIS*TILES_PER_AXIS*OC_GROUPS, TILES = 3*PHASE_TILES;
    localparam time CLOCK_PERIOD = 10ns, TILE_TIMEOUT = 250_000*CLOCK_PERIOD;

    logic clk = 0;
    always #(CLOCK_PERIOD/2) clk = ~clk;
    logic rst_n, start, load_req, load_weight_req, load_done;
    logic [1:0] cfg_mode;
    logic [3:0] load_m_addr, skip_wr_addr;
    logic [2:0] load_c_tile, out_rd_lane_sel;
    logic [255:0] channel_bias, channel_multiplier, skip_wr_data;
    logic fmap_wr_en, weight_wr_en, skip_wr_en, out_rd_en;
    logic [15:0] fmap_wr_addr, weight_wr_addr, out_rd_addr;
    logic [7:0] fmap_wr_data;
    logic [63:0] weight_wr_data;
    logic signed [31:0] out_rd_data;
    logic out_rd_valid, out_rd_lane_valid, busy, done, any_overflow;
    fpga_system_top_p8c_layer4_0_block_tile dut (.*);

    logic signed [7:0] input_q [0:INPUTS-1], conv1_actual [0:PLANE-1];
    logic signed [31:0] shortcut_actual [0:PLANE-1];
    logic signed [7:0] w_proj [0:INPUT_C*CHANNELS-1], w_conv1 [0:9*INPUT_C*CHANNELS-1];
    logic signed [7:0] w_conv2 [0:9*CHANNELS*CHANNELS-1];
    logic signed [31:0] biases [0:3*CHANNELS-1], multipliers [0:3*CHANNELS-1], tail_post [0:3*CHANNELS-1];
    logic signed [31:0] prefixes [0:13*PLANE-1], accum [0:3*PLANE-1], golden [0:3*PLANE-1];
    bit seen [0:2][0:PLANE-1];
    int phase = PROJECTION, k_len = 64, chunks = 4, origin_y, origin_x, channel_base, tile_no = 0;
    int negative_stored = 0, negative_used = 0;
    string data_dir;

    logic signed [7:0] chain_input [0:(CHAIN_MODE ? INPUTS : 1)-1];
    logic signed [7:0] final_actual [0:(CHAIN_MODE ? PLANE : 1)-1];
    int chain_samples = 0;
    bit vectors_ready, chain_done;

    task automatic accept_chain_sample(input int index, input logic signed [7:0] sample);
        if (!CHAIN_MODE || !vectors_ready || index < 0 || index >= INPUTS || index != chain_samples)
            $fatal(1, "P8-C unexpected layer3.1 handoff index=%0d received=%0d", index, chain_samples);
        if ($isunknown(sample) || sample < 0 || sample !== input_q[index])
            $fatal(1, "P8-C layer3.1 handoff mismatch at HWC index %0d", index);
        chain_input[index] = sample;
        chain_samples++;
    endtask

    function automatic logic signed [7:0] get_chain_sample(input int index);
        if (!CHAIN_MODE || !chain_done || index < 0 || index >= PLANE || !seen[CONV2][index])
            $fatal(1, "P8-C invalid layer4.0 readback index %0d", index);
        return final_actual[index];
    endfunction

    function automatic string fixture(input string name);
        string path;
        int fd;
        path = {data_dir, "/", name};
        fd = $fopen(path, "r");
        if (!fd) $fatal(1, "Missing P7-G fixture %s", path);
        $fclose(fd);
        return path;
    endfunction

    task automatic load_vectors;
        int fd;
        if (CHAIN_MODE) begin
            if (!$value$plusargs("P7N_LAYER40_DATA_DIR=%s", data_dir)) begin
                data_dir = "reference/p7n_layer4_head/layer4_0";
                fd = $fopen({data_dir, "/output.mem"}, "r");
                if (fd) $fclose(fd);
                else data_dir = "../../../../../reference/p7n_layer4_head/layer4_0";
            end
        end else if (!$value$plusargs("P7G_LAYER40_DATA_DIR=%s", data_dir)) begin
            data_dir = "reference/p7g_layer4_0";
            fd = $fopen({data_dir, "/output.mem"}, "r");
            if (fd) $fclose(fd);
            else data_dir = "../../../../../reference/p7g_layer4_0";
        end
        $readmemh(fixture("input.mem"), input_q);
        $readmemh(fixture("weight0.mem"), w_proj);
        $readmemh(fixture("weight1.mem"), w_conv1);
        $readmemh(fixture("weight2.mem"), w_conv2);
        $readmemh(fixture("biases.mem"), biases);
        $readmemh(fixture("multipliers.mem"), multipliers);
        $readmemh(fixture("prefix.mem"), prefixes);
        $readmemh(fixture("acc.mem"), accum);
        $readmemh(fixture("output.mem"), golden);
        $readmemh(fixture("tail.mem"), tail_post);
    endtask

    int baseline_cycles [0:TILES-1];
    int baseline_elapsed;

    task automatic load_baseline;
        string path;
        reg [8*256-1:0] line;
        int fd, fields, id, mode, y, x, oc, first, last, rd, cycles, first_start, previous_read;
        if (!$value$plusargs("P8B_TILES_CSV=%s", path))
            path = {data_dir, "/../../reports/P8AB_layer4_full_20261207_152933_27396/tiles_b.csv"};
        fd = $fopen(path, "r");
        if (!fd) $fatal(1, "Missing P8-B Tile CSV %s", path);
        if (!$fgets(line, fd)) $fatal(1, "Empty P8-B CSV %s", path);
        previous_read = -1;
        for (int i = 0; i < TILES; i++) begin
            if (!$fgets(line, fd)) $fatal(1, "P8-B CSV ended at Tile %0d", i);
            fields = $sscanf(line, "%d,%d,%d,%d,%d,%d,%d,%d,%d", id, mode, y, x, oc, first, last, rd, cycles);
            if (fields != 9 || id != i || mode != i/PHASE_TILES ||
                y != TILE*((i/(OC_GROUPS*TILES_PER_AXIS))%TILES_PER_AXIS) ||
                x != TILE*((i/OC_GROUPS)%TILES_PER_AXIS) || oc != LANES*(i%OC_GROUPS) ||
                first <= previous_read || cycles <= 0 || last-first != cycles || rd <= last)
                $fatal(1, "Invalid P8-B coordinates or timestamps at Tile %0d in %s", i, path);
            if (i == 0) first_start = first;
            previous_read = rd;
            baseline_cycles[i] = cycles;
        end
        if ($fgets(line, fd)) $fatal(1, "Extra rows after P8-B Tile %0d", TILES-1);
        $fclose(fd);
        baseline_elapsed = previous_read-first_start;
    endtask

    function automatic bit valid_m(input int m);
        return origin_y+m/TILE < SIDE && origin_x+m%TILE < SIDE;
    endfunction

    function automatic int output_index(input int m, lane);
        return ((origin_y+m/TILE)*SIDE + origin_x+m%TILE)*CHANNELS + channel_base+lane;
    endfunction

    // Projection is 1x1/s2, conv1 is 3x3/s2 and conv2 is 3x3/s1.
    function automatic int source_index(input int m, ct, k);
        int y, x, side_in, channels_in;
        if (!valid_m(m)) return -1;
        y = origin_y+m/TILE;
        x = origin_x+m%TILE;
        if (phase != CONV2) begin y *= 2; x *= 2; end
        if (phase != PROJECTION) begin y += k/(3*CHUNK_C)-1; x += (k/CHUNK_C)%3-1; end
        side_in = (phase == CONV2) ? SIDE : INPUT_SIDE;
        channels_in = (phase == CONV2) ? CHANNELS : INPUT_C;
        if (y < 0 || x < 0 || y >= side_in || x >= side_in) return -1;
        return (y*side_in+x)*channels_in + ct*CHUNK_C + k%CHUNK_C;
    endfunction

    function automatic logic [7:0] activation(input int idx);
        if (idx < 0) return 8'd0;
        if (phase != CONV2) return CHAIN_MODE ? chain_input[idx] : input_q[idx];
        if (!seen[CONV1][idx]) $fatal(1, "Missing conv1 readback at HWC index %0d", idx);
        return conv1_actual[idx];
    endfunction

    function automatic logic signed [31:0] shortcut(input int m, lane);
        int idx;
        if (phase != CONV2 || !valid_m(m)) return 32'sd0;
        idx = output_index(m, lane);
        if (!seen[PROJECTION][idx]) $fatal(1, "Missing projection readback at HWC index %0d", idx);
        return shortcut_actual[idx];
    endfunction

    function automatic logic [63:0] weight_word(input int ct, k);
        int channels_in, base;
        channels_in = (phase == CONV2) ? CHANNELS : INPUT_C;
        base = ((k/CHUNK_C)*channels_in + ct*CHUNK_C + k%CHUNK_C)*CHANNELS + channel_base;
        for (int lane = 0; lane < LANES; lane++) begin
            case (phase)
                PROJECTION: weight_word[lane*8 +: 8] = w_proj[base+lane];
                CONV1:      weight_word[lane*8 +: 8] = w_conv1[base+lane];
                default:    weight_word[lane*8 +: 8] = w_conv2[base+lane];
            endcase
        end
    endfunction

    function automatic logic signed [31:0] reference_sum(input int m, ct, lane);
        int idx;
        if (!valid_m(m)) return 32'sd0;
        idx = output_index(m, lane);
        if (ct == chunks-1) return accum[phase*PLANE+idx];
        return prefixes[(3*phase+ct)*PLANE+idx];
    endfunction

    function automatic logic signed [31:0] reference_post(input int m, lane);
        if (!valid_m(m)) return tail_post[phase*CHANNELS+channel_base+lane];
        return golden[phase*PLANE+output_index(m, lane)];
    endfunction

    typedef struct packed {
        int segments, acks, clears, weight_loads, act_writes, weight_writes, feeds;
        int halo_bytes, tail_bytes, prefixes, accumulators, raw_positions, post_positions, valid_reads, tail_reads;
    } tile_counts_t;
    tile_counts_t count = '0;
    int seg_acts = 0, seg_weights = 0, seg_feeds = 0, seg_requests = 0;
    int starts = 0, dones = 0, saved_m, saved_ct;
    bit check_saved;
    time accepted_start, block_start, last_readback_edge;

    function automatic int cycles_between(input time first_edge, last_edge);
        if (last_edge < first_edge || (last_edge-first_edge)%CLOCK_PERIOD != 0)
            $fatal(1, "Tile %0d timestamps off clock grid: %0t to %0t", tile_no, first_edge, last_edge);
        return int'((last_edge-first_edge)/CLOCK_PERIOD);
    endfunction

    always @(posedge clk) if (rst_n && !chain_done) begin : monitor
        int m, ct, k, idx, completed_for_post;
        bit need_weights;
        logic signed [31:0] want, previous;
        if (phase == CONV2) begin
            m = (count.segments/(SLOTS*chunks))*SLOTS + count.segments%SLOTS;
            ct = (count.segments/SLOTS)%chunks;
        end else begin
            m = count.segments/chunks;
            ct = count.segments%chunks;
        end
        need_weights = (phase != CONV2 || m%SLOTS == 0);
        if ($isunknown({busy, done, load_req, load_weight_req, dut.k_done, dut.feed_valid, dut.sum_wr_en}) ||
            any_overflow !== 1'b0)
            $fatal(1, "Tile %0d invalid status at segment %0d", tile_no, count.segments);
        if (start) begin
            if (busy || done || starts != tile_no || dones != tile_no)
                $fatal(1, "Tile %0d unexpected start", tile_no);
            accepted_start = $time;
            if (starts == 0) block_start = accepted_start;
            starts++;
        end
        if (done) begin
            if (busy || dones != tile_no || starts != dones+1 ||
                count.segments != POSITIONS*chunks || count.post_positions != POSITIONS)
                $fatal(1, "Tile %0d early or duplicate done", tile_no);
            dones++;
        end
        if (starts != dones && $time-accepted_start >= TILE_TIMEOUT)
            $fatal(1, "Tile %0d timeout y=%0d x=%0d oc=%0d M=%0d C=%0d segments=%0d FEED=%0d",
                   tile_no, origin_y, origin_x, channel_base, load_m_addr, load_c_tile, count.segments, count.feeds);
        if (load_req || dut.clear_pipe || dut.feed_valid || dut.k_done)
            if (!busy || starts != dones+1 || m >= POSITIONS || load_m_addr !== 4'(m) || load_c_tile !== 3'(ct))
                $fatal(1, "Tile %0d schedule mismatch, want M=%0d C=%0d", tile_no, m, ct);
        if (load_weight_req !== (load_req && need_weights) ||
            dut.sum_wr_en !== (phase == CONV2 && dut.k_done))
            $fatal(1, "Tile %0d wrong weight request or slot write at M=%0d C=%0d", tile_no, m, ct);

        // Measure physical bank writes and reject dropped/extra host writes.
        if (dut.u_activation.bank_wr_en !== (fmap_wr_en ? (2'b01 << fmap_wr_addr[0]) : 2'b00) ||
            dut.u_weight.bank_wr_en !== (weight_wr_en ? (2'b01 << weight_wr_addr[0]) : 2'b00))
            $fatal(1, "Tile %0d host/bank write mismatch M=%0d C=%0d", tile_no, m, ct);
        if (|dut.u_activation.bank_wr_en) begin
            if (!load_req || seg_acts >= k_len || fmap_wr_addr !== 16'(seg_acts))
                $fatal(1, "Bad activation write M=%0d C=%0d K=%0d", m, ct, seg_acts);
            seg_acts++;
            count.act_writes++;
        end
        if (|dut.u_weight.bank_wr_en) begin
            if (!load_weight_req || seg_acts != k_len || seg_weights >= k_len || weight_wr_addr !== 16'(seg_weights))
                $fatal(1, "Bad weight write M=%0d C=%0d K=%0d", m, ct, seg_weights);
            seg_weights++;
            count.weight_writes++;
        end
        if (load_done) begin
            if (!load_req || count.acks != count.segments || seg_acts != k_len || seg_weights != (need_weights ? k_len : 0))
                $fatal(1, "Incomplete or duplicate load M=%0d C=%0d", m, ct);
            if (load_weight_req) count.weight_loads++;
            seg_acts = 0;
            seg_weights = 0;
            count.acks++;
        end
        if (dut.clear_pipe) begin
            if (dut.clear_acc !== (phase == CONV2 || ct == 0) || count.acks != count.segments+1 || count.clears != count.segments)
                $fatal(1, "Bad PE clear M=%0d C=%0d", m, ct);
            count.clears++;
        end
        if (dut.pair_req_en) begin
            if (seg_requests >= k_len/2 || dut.fetch_k_base !== 16'(2*seg_requests) ||
                dut.u_activation.rd_addr !== 16'(seg_requests) ||
                dut.u_weight.bank_rd_addr[0] !== 16'(seg_requests) || dut.u_weight.bank_rd_addr[1] !== 16'(seg_requests))
                $fatal(1, "Tile %0d invalid K request at M=%0d C=%0d pair=%0d", tile_no, m, ct, seg_requests);
            seg_requests++;
        end
        if (dut.feed_valid) begin
            k = 2*seg_feeds;
            if (seg_feeds >= k_len/2 || dut.k_base !== 16'(k) || dut.act_valid !== 1'b1 ||
                dut.wgt_rsp_valid !== 2'b11 || $isunknown({dut.act_pair_packed, dut.wgt_pair_packed}))
                $fatal(1, "Invalid FEED M=%0d C=%0d K=%0d", m, ct, k);
            for (int p = 0; p < 2; p++) begin
                idx = source_index(m, ct, k+p);
                if (dut.act_pair_packed[p*8 +: 8] !== activation(idx) ||
                    dut.wgt_pair_packed[p*64 +: 64] !== weight_word(ct, k+p))
                    $fatal(1, "Tile %0d FEED data mismatch M=%0d C=%0d K=%0d", tile_no, m, ct, k+p);
                if (!valid_m(m)) count.tail_bytes++;
                else if (idx < 0) count.halo_bytes++;
            end
            seg_feeds++;
            count.feeds++;
        end

        // Check the actual written slot on the edge following the conv2 chunk.
        if (check_saved) begin
            for (int lane = 0; lane < LANES; lane++) begin
                want = reference_sum(saved_m, saved_ct, lane);
                if ($isunknown(want) || $signed(dut.partial_sum[saved_m%SLOTS][lane*32 +: 32]) !== want)
                    $fatal(1, "Tile %0d saved sum mismatch at M=%0d C=%0d lane=%0d", tile_no, saved_m, saved_ct, lane);
            end
        end
        check_saved = dut.sum_wr_en;
        if (dut.k_done) begin
            if (seg_requests != k_len/2 || seg_feeds != k_len/2 ||
                count.clears != count.segments+1 || count.acks != count.segments+1)
                $fatal(1, "Tile %0d incomplete dot product M=%0d C=%0d", tile_no, m, ct);
            for (int lane = 0; lane < LANES; lane++) begin
                want = reference_sum(m, ct, lane);
                if ($isunknown(want)) $fatal(1, "Missing INT32 reference at Tile %0d", tile_no);
                if (phase == CONV2 && ct != 0) begin
                    previous = reference_sum(m, ct-1, lane);
                    if ($signed(dut.selected_sum[lane*32 +: 32]) !== previous)
                        $fatal(1, "Tile %0d wrong position history M=%0d C=%0d lane=%0d", tile_no, m, ct, lane);
                    want -= previous;
                end
                if ($signed(dut.chunk_result[lane*32 +: 32]) !== want)
                    $fatal(1, "Tile %0d wrong PE result at M=%0d C=%0d lane=%0d", tile_no, m, ct, lane);
            end
            if (ct == chunks-1) count.accumulators += LANES;
            else count.prefixes += LANES;
            saved_m = m;
            saved_ct = ct;
            seg_feeds = 0;
            seg_requests = 0;
            count.segments++;
        end
        if (dut.raw_valid) begin
            m = count.raw_positions;
            completed_for_post = (phase == CONV2) ? (m/SLOTS+1)*SLOTS*chunks : (m+1)*chunks;
            if (!busy || m >= POSITIONS || dut.m_idx !== 4'(m) || m != count.post_positions ||
                count.segments != completed_for_post)
                $fatal(1, "Tile %0d unexpected post input M=%0d", tile_no, m);
            for (int lane = 0; lane < LANES; lane++) begin
                want = shortcut(m, lane);
                if ($isunknown(want) || $signed(dut.skip_mem[m][lane*32 +: 32]) !== want ||
                    $signed(dut.post_input[lane*32 +: 32]) !== reference_sum(m, chunks-1, lane))
                    $fatal(1, "Tile %0d incorrect post input/shortcut M=%0d lane=%0d", tile_no, m, lane);
                if (phase == CONV2 && want < 0) negative_used++;
            end
            count.raw_positions++;
        end
        if (dut.u_output.wr_en) begin
            m = count.post_positions;
            if (!busy || m >= POSITIONS || count.raw_positions != m+1 || dut.post_valid !== 8'hff ||
                dut.u_output.wr_addr !== 16'(m) || dut.u_output.wr_mask !== 8'hff)
                $fatal(1, "Tile %0d bad output write M=%0d", tile_no, m);
            for (int lane = 0; lane < LANES; lane++) begin
                want = reference_post(m, lane);
                if ($isunknown(want) || (phase != PROJECTION && (want < 0 || want > 127)) || $signed(dut.u_output.wr_data[lane*32 +: 32]) !== want)
                    $fatal(1, "Tile %0d post M=%0d lane=%0d got=%0d want=%0d", tile_no, m, lane,
                           $signed(dut.u_output.wr_data[lane*32 +: 32]), want);
            end
            count.post_positions++;
        end
    end

    task automatic load_segment(input int m, ct);
        // Same falling-edge drive, serialized byte writes, inter-phase idle
        // edge and acknowledgement as the P7-G host timed in P8-B.
        while (load_req !== 1'b1) begin @(posedge clk); #2; end
        if (load_m_addr !== 4'(m) || load_c_tile !== 3'(ct) || load_weight_req !== (phase != CONV2 || m%SLOTS == 0))
            $fatal(1, "P8-C wrong host request M=%0d C=%0d", m, ct);
        for (int k = 0; k < k_len; k++) begin
            @(negedge clk);
            fmap_wr_en = 1;
            fmap_wr_addr = 16'(k);
            fmap_wr_data = activation(source_index(m, ct, k));
        end
        @(negedge clk); fmap_wr_en = 0;
        if (load_weight_req) begin
            for (int k = 0; k < k_len; k++) begin
                @(negedge clk);
                weight_wr_en = 1;
                weight_wr_addr = 16'(k);
                weight_wr_data = weight_word(ct, k);
            end
        end
        @(negedge clk); weight_wr_en = 0; load_done = 1;
        @(negedge clk); load_done = 0;
        if (load_req !== 1'b0) $fatal(1, "P8-C acknowledgement not consumed M=%0d C=%0d", m, ct);
    endtask

    task automatic read_tile;
        int idx;
        bit have_previous;
        logic signed [31:0] last_data, want;
        have_previous = 0;
        for (int m = 0; m < POSITIONS; m++) begin
            for (int lane = 0; lane < LANES; lane++) begin
                @(negedge clk);
                out_rd_en = 1;
                out_rd_addr = 16'(m);
                out_rd_lane_sel = 3'(lane);
                #1;
                if (out_rd_valid !== have_previous || out_rd_lane_valid !== have_previous ||
                    (have_previous && out_rd_data !== last_data))
                    $fatal(1, "Tile %0d read changed before the clock M=%0d lane=%0d", tile_no, m, lane);
                @(posedge clk);
                if (m == POSITIONS-1 && lane == LANES-1) last_readback_edge = $time;
                #2;
                want = reference_post(m, lane);
                if (out_rd_valid !== 1'b1 || out_rd_lane_valid !== 1'b1 || $isunknown(want) || out_rd_data !== want)
                    $fatal(1, "Tile %0d sync read M=%0d lane=%0d got=%0d want=%0d", tile_no, m, lane, out_rd_data, want);
                last_data = out_rd_data;
                have_previous = 1;
                if (valid_m(m)) begin
                    idx = output_index(m, lane);
                    if (seen[phase][idx]) $fatal(1, "Tile %0d duplicate valid HWC index %0d", tile_no, idx);
                    if (phase == PROJECTION) begin
                        shortcut_actual[idx] = out_rd_data;
                        if (out_rd_data < 0) negative_stored++;
                    end else if (phase == CONV1) conv1_actual[idx] = out_rd_data[7:0];
                    else if (CHAIN_MODE) final_actual[idx] = out_rd_data[7:0];
                    seen[phase][idx] = 1;
                    count.valid_reads++;
                end else count.tail_reads++;
            end
        end
        @(negedge clk); out_rd_en = 0;
        @(posedge clk); #2;
        if (out_rd_valid !== 1'b0 || out_rd_lane_valid !== 1'b0) $fatal(1, "Tile %0d stale read valid", tile_no);
    endtask

    typedef struct packed {
        int new_cycles, old_cycles, valid_reads, tail_reads, prefixes, accumulators;
        int weight_loads, weight_writes, act_writes, feeds;
    } phase_counts_t;
    phase_counts_t measured [0:2];
    int total_pad = 0, total_tail_inputs = 0;
    int tile_file, summary_file;

    task automatic run_tile(input int y, x, oc);
        int rows, cols, valid_lanes, expected_loads, segments;
        int start_cycle, done_cycle, readback_cycle, cycles, base;
        @(negedge clk);
        if (busy !== 1'b0 || done !== 1'b0 || load_req !== 1'b0 || out_rd_valid !== 1'b0 ||
            starts != tile_no || dones != tile_no || seg_acts != 0 || seg_weights != 0 ||
            seg_requests != 0 || seg_feeds != 0 || check_saved)
            $fatal(1, "Tile %0d did not start from idle after previous readback", tile_no);
        origin_y = y; origin_x = x; channel_base = oc;
        count = '0;
        cfg_mode = 2'(phase);
        for (int lane = 0; lane < LANES; lane++) begin
            channel_bias[lane*32 +: 32] = biases[phase*CHANNELS+oc+lane];
            channel_multiplier[lane*32 +: 32] = multipliers[phase*CHANNELS+oc+lane];
        end
        if ($isunknown({channel_bias, channel_multiplier})) $fatal(1, "Tile %0d missing channel parameters", tile_no);
        for (int m = 0; m < POSITIONS; m++) begin
            @(negedge clk); skip_wr_en = 1; skip_wr_addr = 4'(m);
            for (int lane = 0; lane < LANES; lane++) skip_wr_data[lane*32 +: 32] = shortcut(m, lane);
        end
        @(negedge clk); skip_wr_en = 0;
        @(negedge clk); start = 1;
        @(negedge clk); start = 0; cfg_mode = 3; channel_bias = 'x; channel_multiplier = 'x;
        if (phase == CONV2) begin
            for (int group_i = 0; group_i < POSITIONS/SLOTS; group_i++)
                for (int ct = 0; ct < chunks; ct++)
                    for (int slot = 0; slot < SLOTS; slot++) load_segment(group_i*SLOTS+slot, ct);
        end else begin
            for (int m = 0; m < POSITIONS; m++)
                for (int ct = 0; ct < chunks; ct++) load_segment(m, ct);
        end

        // Same edges as the archived P8-B performance monitor. Readback is
        // sampled at the rising clock edge accepting address 15, lane 7.
        @(posedge done);
        start_cycle = cycles_between(block_start, accepted_start);
        done_cycle = cycles_between(block_start, $time);
        cycles = done_cycle-start_cycle;
        read_tile();
        readback_cycle = cycles_between(block_start, last_readback_edge);
        rows = (SIDE-y < TILE) ? SIDE-y : TILE;
        cols = (SIDE-x < TILE) ? SIDE-x : TILE;
        valid_lanes = rows*cols*LANES;
        segments = POSITIONS*chunks;
        expected_loads = (phase == CONV2) ? segments/SLOTS : segments;
        if (cycles <= 0 || readback_cycle <= done_cycle || starts != tile_no+1 || dones != starts ||
            count.segments != segments || count.acks != segments || count.clears != segments ||
            count.weight_loads != expected_loads || count.weight_writes != expected_loads*k_len ||
            count.act_writes != segments*k_len || count.feeds != segments*k_len/2 ||
            count.prefixes != POSITIONS*(chunks-1)*LANES || count.accumulators != POSITIONS*LANES ||
            count.raw_positions != POSITIONS || count.post_positions != POSITIONS ||
            count.valid_reads != valid_lanes || count.tail_reads != POSITIONS*LANES-valid_lanes)
            $fatal(1, "Tile %0d coverage mode=%0d y=%0d x=%0d oc=%0d segments=%0d weights=%0d FEED=%0d valid=%0d tail=%0d",
                   tile_no, phase, y, x, oc, count.segments, count.weight_writes, count.feeds, count.valid_reads, count.tail_reads);

        if (!CHAIN_MODE) begin
            base = baseline_cycles[tile_no];
            $fdisplay(tile_file, "%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                      tile_no, phase, y, x, oc, start_cycle, done_cycle, readback_cycle, cycles, base, base-cycles,
                      count.weight_loads, count.weight_writes, count.act_writes, count.feeds, count.valid_reads, count.tail_reads);
            measured[phase].old_cycles += base;
        end
        measured[phase].new_cycles += cycles;
        measured[phase].valid_reads += count.valid_reads;
        measured[phase].tail_reads += count.tail_reads;
        measured[phase].prefixes += count.prefixes;
        measured[phase].accumulators += count.accumulators;
        measured[phase].weight_loads += count.weight_loads;
        measured[phase].weight_writes += count.weight_writes;
        measured[phase].act_writes += count.act_writes;
        measured[phase].feeds += count.feeds;
        total_pad += count.halo_bytes;
        total_tail_inputs += count.tail_bytes;
        if (!CHAIN_MODE && (tile_no%32 == 31 || tile_no%PHASE_TILES == 0)) begin
            $fflush(tile_file);
            $display("PERF P8-C block %0d/%0d mode=%0d y=%0d x=%0d oc=%0d start_to_done=%0d P8B=%0d",
                     tile_no+1, TILES, phase, y, x, oc, cycles, base);
        end
        // Preserve the P8-B falling-edge handoff before the next Tile preload.
        @(negedge clk); tile_no++;
    endtask

    task automatic metric(input string name, input int old_cycles, new_cycles);
        $fdisplay(summary_file, "%s,%0d,%0d,%0d", name, old_cycles, new_cycles, old_cycles-new_cycles);
        $display("PERF P8-C block %s P8B=%0d P8C=%0d cycles_saved=%0d", name, old_cycles, new_cycles, old_cycles-new_cycles);
    endtask

    initial begin : stimulus
        int sum_new, sum_old, elapsed, sync_reads;
        rst_n = 0; cfg_mode = 0; start = 0; load_done = 0;
        fmap_wr_en = 0; weight_wr_en = 0; skip_wr_en = 0; out_rd_en = 0;
        fmap_wr_addr = 0; weight_wr_addr = 0; skip_wr_addr = 0; out_rd_addr = 0; out_rd_lane_sel = 0;
        fmap_wr_data = 0; weight_wr_data = 0; skip_wr_data = 0; channel_bias = 0; channel_multiplier = 0;
        foreach (measured[p]) measured[p] = '0;
        if (!CHAIN_MODE) begin
            tile_file = $fopen("p8c_block_tiles.csv", "w");
            summary_file = $fopen("p8c_block_summary.csv", "w");
            if (!tile_file || !summary_file) $fatal(1, "Cannot open P8-C block performance output");
            $fdisplay(tile_file, "tile,mode,origin_y,origin_x,channel_base,start_cycle,done_cycle,last_readback_cycle,p8c_tile_cycles,p8b_tile_cycles,cycles_saved,weight_loads,weight_writes64,activation_writes8,pair_FEED,valid_reads,tail_reads");
            $fdisplay(summary_file, "metric,p8b_cycles,p8c_cycles,cycles_saved");
        end
        load_vectors();
        vectors_ready = 1;
        if (CHAIN_MODE) wait (chain_samples == INPUTS);
        else load_baseline();
        repeat (4) @(negedge clk);
        rst_n = 1;
        sum_new = 0; sum_old = 0; sync_reads = 0;
        for (phase = PROJECTION; phase <= CONV2; phase++) begin
            k_len = (phase == PROJECTION) ? 64 : 576;
            chunks = (phase == CONV2) ? 8 : 4;
            for (int ty = 0; ty < TILES_PER_AXIS; ty++)
                for (int tx = 0; tx < TILES_PER_AXIS; tx++)
                    for (int ng = 0; ng < OC_GROUPS; ng++) run_tile(ty*TILE, tx*TILE, ng*LANES);
            for (int idx = 0; idx < PLANE; idx++)
                if (!seen[phase][idx]) $fatal(1, "Mode %0d missing HWC output %0d", phase, idx);
            if (tile_no != (phase+1)*PHASE_TILES || measured[phase].valid_reads != PLANE ||
                measured[phase].tail_reads != PHASE_TILES*POSITIONS*LANES-PLANE)
                $fatal(1, "Mode %0d invalid Tile/valid/tail coverage", phase);
            sum_new += measured[phase].new_cycles;
            sum_old += measured[phase].old_cycles;
            sync_reads += measured[phase].valid_reads+measured[phase].tail_reads;
            $display("PHASE PASS P8-C block mode=%0d tiles=%0d valid=%0d tail=%0d prefixes=%0d final_INT32=%0d weight_loads=%0d weight_writes64=%0d activation_writes8=%0d pair_FEED=%0d",
                     phase, PHASE_TILES, measured[phase].valid_reads, measured[phase].tail_reads,
                     measured[phase].prefixes, measured[phase].accumulators, measured[phase].weight_loads,
                     measured[phase].weight_writes, measured[phase].act_writes, measured[phase].feeds);
        end
        if (starts != TILES || dones != TILES || sync_reads != TILES*POSITIONS*LANES ||
            negative_stored == 0 || negative_used != negative_stored ||
            total_pad != 3293184 || total_tail_inputs != 6881280)
            $fatal(1, "Block coverage starts=%0d dones=%0d reads=%0d negative=%0d/%0d pad=%0d tail_inputs=%0d",
                   starts, dones, sync_reads, negative_used, negative_stored, total_pad, total_tail_inputs);
        if (CHAIN_MODE) begin
            chain_done = 1;
        end else begin
            elapsed = cycles_between(block_start, last_readback_edge);
            metric("projection_tile_cycles_sum", measured[PROJECTION].old_cycles, measured[PROJECTION].new_cycles);
            metric("conv1_tile_cycles_sum", measured[CONV1].old_cycles, measured[CONV1].new_cycles);
            metric("conv2_tile_cycles_sum", measured[CONV2].old_cycles, measured[CONV2].new_cycles);
            metric("all_tile_cycles_sum", sum_old, sum_new);
            metric("block_elapsed_cycles", baseline_elapsed, elapsed);
            $fclose(tile_file);
            $fclose(summary_file);
            $display("PASS: P8-C layer4.0 full block tiles=%0d starts=%0d dones=%0d final_INT8=%0d/%0d sync_reads=%0d negative_shortcuts=%0d",
                     tile_no, starts, dones, measured[CONV2].valid_reads, PLANE, sync_reads, negative_used);
            $finish;
        end
    end

    initial begin
        if (CHAIN_MODE) wait (chain_samples == INPUTS);
        #2s;
        if (!chain_done) $fatal(1, "P8-C block global timeout at Tile %0d mode %0d", tile_no, phase);
    end
endmodule
