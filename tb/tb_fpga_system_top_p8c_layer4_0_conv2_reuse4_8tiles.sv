`timescale 1ns / 1ps

// Run all four 4x4 origins with the first and last eight output channels on
// one DUT. Keep the single-tile host's load cadence and start/done clock edges.
module tb_fpga_system_top_p8c_layer4_0_conv2_reuse4_8tiles;
    localparam int SIDE = 7, CHANNELS = 512, PLANE = SIDE*SIDE*CHANNELS;
    localparam int TILE = 4, POSITIONS = TILE*TILE, SLOTS = 4, LANES = 8;
    localparam int CHUNKS = 8, CHUNK_C = 64, K = 9*CHUNK_C;
    localparam int SEGMENTS = POSITIONS*CHUNKS, TILES = 8;
    localparam int VALID_LANES = SIDE*SIDE*2*LANES;
    localparam time CLOCK_PERIOD = 10ns, TILE_TIMEOUT = 250_000*CLOCK_PERIOD;

    logic clk = 0;
    always #(CLOCK_PERIOD/2) clk = ~clk;
    logic rst_n, start, load_req, load_weight_req, load_done;
    logic [3:0] load_m_addr, skip_wr_addr;
    logic [2:0] load_c_tile, out_rd_lane_sel;
    logic [255:0] channel_bias, channel_multiplier, skip_wr_data;
    logic fmap_wr_en, weight_wr_en, skip_wr_en, out_rd_en;
    logic [15:0] fmap_wr_addr, weight_wr_addr, out_rd_addr;
    logic [7:0] fmap_wr_data;
    logic [63:0] weight_wr_data;
    logic signed [31:0] out_rd_data;
    logic out_rd_valid, out_rd_lane_valid, busy, done, any_overflow;
    fpga_system_top_p8c_layer4_0_conv2_reuse4 dut (.*);

    logic signed [7:0] weights [0:9*CHANNELS*CHANNELS-1];
    logic signed [31:0] biases [0:3*CHANNELS-1], multipliers [0:3*CHANNELS-1], tail_post [0:3*CHANNELS-1];
    logic signed [31:0] prefixes [0:13*PLANE-1], accum [0:3*PLANE-1], outputs [0:3*PLANE-1];
    bit seen [0:PLANE-1];  // indexed by real HWC output, across all starts
    int origin_y, origin_x, channel_base, tile_no = 0;
    string data_dir;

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
        if (!$value$plusargs("P7G_LAYER40_DATA_DIR=%s", data_dir)) begin
            data_dir = "reference/p7g_layer4_0";
            fd = $fopen({data_dir, "/output.mem"}, "r");
            if (fd) $fclose(fd);
            else data_dir = "../../../../../reference/p7g_layer4_0";
        end
        $readmemh(fixture("weight2.mem"), weights);
        $readmemh(fixture("biases.mem"), biases);
        $readmemh(fixture("multipliers.mem"), multipliers);
        $readmemh(fixture("prefix.mem"), prefixes);
        $readmemh(fixture("acc.mem"), accum);
        $readmemh(fixture("output.mem"), outputs);
        $readmemh(fixture("tail.mem"), tail_post);
    endtask

    // Index the P8-B report by spatial origin and output group. Simulation
    // order is deliberately different from CSV order.
    typedef struct packed {int id, cycles;} baseline_t;
    baseline_t baseline [0:1][0:1][0:1];
    task automatic load_baselines;
        string path;
        reg [8*256-1:0] line;
        int fd, fields, id, mode, y, x, oc, first, last, rd, cycles, matches_found;
        int ty, tx, ng;
        if (!$value$plusargs("P8B_TILES_CSV=%s", path))
            path = {data_dir, "/../../reports/P8AB_layer4_full_20261207_152933_27396/tiles_b.csv"};
        fd = $fopen(path, "r");
        if (!fd) $fatal(1, "Missing P8-B performance CSV %s (set +P8B_TILES_CSV=...)", path);
        if (!$fgets(line, fd)) $fatal(1, "Empty P8-B performance CSV %s", path);
        foreach (baseline[i,j,k]) baseline[i][j][k] = '0;
        matches_found = 0;
        while ($fgets(line, fd) != 0) begin
            fields = $sscanf(line, "%d,%d,%d,%d,%d,%d,%d,%d,%d",
                             id, mode, y, x, oc, first, last, rd, cycles);
            if (fields != 9) $fatal(1, "Invalid row in %s: %0s", path, line);
            if (mode != 2 || (y != 0 && y != TILE) || (x != 0 && x != TILE) ||
                (oc != 0 && oc != CHANNELS-LANES)) continue;
            ty = y/TILE; tx = x/TILE; ng = (oc != 0);
            if (baseline[ty][tx][ng].cycles != 0 || cycles <= 0 || last-first != cycles || rd <= last)
                $fatal(1, "Bad or duplicate P8-B row for y=%0d x=%0d oc=%0d", y, x, oc);
            baseline[ty][tx][ng].id = id;
            baseline[ty][tx][ng].cycles = cycles;
            matches_found++;
        end
        $fclose(fd);
        if (matches_found != TILES) $fatal(1, "Found %0d/%0d required P8-B rows in %s", matches_found, TILES, path);
    endtask

    function automatic bit valid_m(input int m);
        return origin_y+m/TILE < SIDE && origin_x+m%TILE < SIDE;
    endfunction

    // Called only for valid positions. Layout in the fixture is HWC.
    function automatic int output_index(input int m, lane);
        return ((origin_y+m/TILE)*SIDE + origin_x+m%TILE)*CHANNELS + channel_base + lane;
    endfunction

    function automatic int source_index(input int m, ct, k);
        int y, x;
        if (!valid_m(m)) return -1;  // P7-G tail: the whole window is zero
        y = origin_y + m/TILE + k/(3*CHUNK_C) - 1;
        x = origin_x + m%TILE + (k/CHUNK_C)%3 - 1;
        if (y < 0 || x < 0 || y >= SIDE || x >= SIDE) return -1;  // valid output, padded tap
        return (y*SIDE+x)*CHANNELS + ct*CHUNK_C + k%CHUNK_C;
    endfunction

    function automatic logic [7:0] activation(input int idx);
        if (idx < 0) return 8'd0;
        return outputs[PLANE + idx][7:0];  // conv1 ReLU output
    endfunction

    function automatic logic [63:0] weight_word(input int ct, k);
        int base;
        base = ((k/CHUNK_C)*CHANNELS + ct*CHUNK_C + k%CHUNK_C)*CHANNELS + channel_base;
        for (int lane = 0; lane < LANES; lane++)
            weight_word[lane*8 +: 8] = weights[base + lane];
    endfunction

    function automatic logic signed [31:0] reference_sum(input int m, ct, lane);
        int idx;
        if (!valid_m(m)) return 32'sd0;
        idx = output_index(m, lane);
        if (ct == CHUNKS-1) return accum[2*PLANE + idx];
        return prefixes[(6+ct)*PLANE + idx];
    endfunction

    function automatic logic signed [31:0] reference_skip(input int m, lane);
        if (!valid_m(m)) return 32'sd0;
        return outputs[output_index(m, lane)];  // signed projection
    endfunction

    function automatic logic signed [31:0] reference_post(input int m, lane);
        if (!valid_m(m)) return tail_post[2*CHANNELS + channel_base + lane];
        return outputs[2*PLANE + output_index(m, lane)];
    endfunction

    typedef struct packed {
        int segments, acks, clears, weight_loads;
        int act_writes, weight_writes, feeds, halo_bytes, tail_bytes;
        int prefixes, accumulators, raw_positions, post_positions, valid_reads, tail_reads;
    } tile_counts_t;
    tile_counts_t count = '0;
    int seg_acts = 0, seg_weights = 0, seg_feeds = 0;
    int starts = 0, dones = 0, saved_m, saved_ct;
    bit check_saved;
    time accepted_start;

    always @(posedge clk) if (rst_n) begin : monitor
        int m, ct, k, idx;
        logic signed [31:0] want, previous;
        m = (count.segments/(SLOTS*CHUNKS))*SLOTS + count.segments%SLOTS;
        ct = (count.segments/SLOTS)%CHUNKS;
        if ($isunknown({busy, done, load_req, load_weight_req, dut.feed_valid, dut.sum_wr_en}) ||
            any_overflow !== 1'b0)
            $fatal(1, "Tile %0d invalid status at segment %0d", tile_no, count.segments);
        if (start) begin
            if (busy || done || starts != tile_no || dones != tile_no)
                $fatal(1, "Tile %0d unexpected start", tile_no);
            accepted_start = $time;
            starts++;
        end
        if (done) begin
            if (busy || dones != tile_no || starts != dones+1 ||
                count.segments != SEGMENTS || count.post_positions != POSITIONS)
                $fatal(1, "Tile %0d early or duplicate done", tile_no);
            dones++;
        end
        if (starts != dones && $time-accepted_start >= TILE_TIMEOUT)
            $fatal(1, "Tile %0d timeout y=%0d x=%0d oc=%0d M=%0d C=%0d segments=%0d FEED=%0d",
                   tile_no, origin_y, origin_x, channel_base, load_m_addr, load_c_tile, count.segments, count.feeds);
        if (load_req || dut.clear_pipe || dut.feed_valid || dut.sum_wr_en)
            if (!busy || starts != dones+1 || m >= POSITIONS || load_m_addr !== 4'(m) || load_c_tile !== 3'(ct))
                $fatal(1, "Tile %0d schedule mismatch, want M=%0d C=%0d", tile_no, m, ct);
        if (load_weight_req !== (load_req && m%SLOTS == 0))
            $fatal(1, "Tile %0d wrong weight request M=%0d C=%0d", tile_no, m, ct);

        // Measure physical bank writes and reject dropped/extra host writes.
        if (dut.u_activation.bank_wr_en !== (fmap_wr_en ? (2'b01 << fmap_wr_addr[0]) : 2'b00) ||
            dut.u_weight.bank_wr_en !== (weight_wr_en ? (2'b01 << weight_wr_addr[0]) : 2'b00))
            $fatal(1, "Tile %0d host/bank write mismatch M=%0d C=%0d", tile_no, m, ct);
        if (|dut.u_activation.bank_wr_en) begin
            if (!load_req || seg_acts >= K || fmap_wr_addr !== 16'(seg_acts))
                $fatal(1, "Bad activation write M=%0d C=%0d K=%0d", m, ct, seg_acts);
            seg_acts++;
            count.act_writes++;
        end
        if (|dut.u_weight.bank_wr_en) begin
            if (!load_weight_req || seg_acts != K || seg_weights >= K || weight_wr_addr !== 16'(seg_weights))
                $fatal(1, "Bad weight write M=%0d C=%0d K=%0d", m, ct, seg_weights);
            seg_weights++;
            count.weight_writes++;
        end
        if (load_done) begin
            if (!load_req || count.acks != count.segments || seg_acts != K || seg_weights != (m%SLOTS == 0 ? K : 0))
                $fatal(1, "Incomplete or duplicate load M=%0d C=%0d", m, ct);
            if (load_weight_req) count.weight_loads++;
            seg_acts = 0;
            seg_weights = 0;
            count.acks++;
        end
        if (dut.clear_pipe) begin
            if (dut.clear_acc !== 1'b1 || count.acks != count.segments+1 || count.clears != count.segments)
                $fatal(1, "Bad PE clear M=%0d C=%0d", m, ct);
            count.clears++;
        end
        if (dut.feed_valid) begin
            k = 2*seg_feeds;
            if (seg_feeds >= K/2 || dut.k_base !== 16'(k) || dut.act_valid !== 1'b1 ||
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

        // The slot RAM has received the write by this clock edge.
        if (check_saved) begin
            for (int lane = 0; lane < LANES; lane++) begin
                want = reference_sum(saved_m, saved_ct, lane);
                if ($isunknown(want) || $signed(dut.partial_sum[saved_m%SLOTS][lane*32 +: 32]) !== want)
                    $fatal(1, "Tile %0d saved sum M=%0d C=%0d lane=%0d got=%0d want=%0d", tile_no,
                           saved_m, saved_ct, lane, $signed(dut.partial_sum[saved_m%SLOTS][lane*32 +: 32]), want);
            end
            if (saved_ct == CHUNKS-1) count.accumulators += LANES;
            else count.prefixes += LANES;
        end
        check_saved = dut.sum_wr_en;
        if (dut.sum_wr_en) begin
            if (seg_feeds != K/2 || count.clears != count.segments+1 || count.acks != count.segments+1)
                $fatal(1, "Incomplete dot product M=%0d C=%0d", m, ct);
            for (int lane = 0; lane < LANES; lane++) begin
                previous = (ct == 0) ? 32'sd0 : reference_sum(m, ct-1, lane);
                if (ct != 0 && $signed(dut.selected_sum[lane*32 +: 32]) !== previous)
                    $fatal(1, "Tile %0d wrong position history M=%0d C=%0d lane=%0d", tile_no, m, ct, lane);
                if ($signed(dut.chunk_result[lane*32 +: 32]) !== reference_sum(m, ct, lane) - previous)
                    $fatal(1, "Tile %0d chunk result mismatch M=%0d C=%0d lane=%0d", tile_no, m, ct, lane);
            end
            saved_m = m;
            saved_ct = ct;
            seg_feeds = 0;
            count.segments++;
        end
        if (dut.raw_valid) begin
            m = count.raw_positions;
            if (!busy || m >= POSITIONS || dut.m_idx !== 4'(m) || m != count.post_positions ||
                count.segments != (m/SLOTS + 1)*SLOTS*CHUNKS)
                $fatal(1, "Tile %0d unexpected post input M=%0d", tile_no, m);
            for (int lane = 0; lane < LANES; lane++) begin
                want = reference_skip(m, lane);
                if ($isunknown(want) || $signed(dut.skip_mem[m][lane*32 +: 32]) !== want ||
                    $signed(dut.selected_sum[lane*32 +: 32]) !== reference_sum(m, CHUNKS-1, lane))
                    $fatal(1, "Tile %0d post input/skip mismatch M=%0d lane=%0d", tile_no, m, lane);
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
                if ($isunknown(want) || want < 0 || want > 127 || $signed(dut.u_output.wr_data[lane*32 +: 32]) !== want)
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
        if (load_m_addr !== 4'(m) || load_c_tile !== 3'(ct) || load_weight_req !== (m%SLOTS == 0))
            $fatal(1, "reuse4 wrong host request M=%0d C=%0d", m, ct);
        for (int k = 0; k < K; k++) begin
            @(negedge clk);
            fmap_wr_en = 1;
            fmap_wr_addr = 16'(k);
            fmap_wr_data = activation(source_index(m, ct, k));
        end
        @(negedge clk); fmap_wr_en = 0;
        if (load_weight_req) begin
            for (int k = 0; k < K; k++) begin
                @(negedge clk);
                weight_wr_en = 1;
                weight_wr_addr = 16'(k);
                weight_wr_data = weight_word(ct, k);
            end
        end
        @(negedge clk); weight_wr_en = 0; load_done = 1;
        @(negedge clk); load_done = 0;
        if (load_req !== 1'b0) $fatal(1, "reuse4 acknowledgement not consumed M=%0d C=%0d", m, ct);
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
                @(posedge clk); #2;
                want = reference_post(m, lane);
                if (out_rd_valid !== 1'b1 || out_rd_lane_valid !== 1'b1 || $isunknown(want) || out_rd_data !== want)
                    $fatal(1, "Tile %0d sync read M=%0d lane=%0d got=%0d want=%0d", tile_no, m, lane, out_rd_data, want);
                last_data = out_rd_data;
                have_previous = 1;
                if (valid_m(m)) begin
                    idx = output_index(m, lane);
                    if (seen[idx]) $fatal(1, "Tile %0d duplicate valid HWC index %0d", tile_no, idx);
                    seen[idx] = 1;
                    count.valid_reads++;
                end else count.tail_reads++;
            end
        end
        @(negedge clk); out_rd_en = 0;
        @(posedge clk); #2;
        if (out_rd_valid !== 1'b0 || out_rd_lane_valid !== 1'b0) $fatal(1, "Tile %0d stale read valid", tile_no);
    endtask

    int csv;
    int sum_cycles = 0, sum_p8b = 0;
    int total_valid = 0, total_tail = 0, total_prefix = 0, total_acc = 0;

    task automatic run_tile(input int y, x, oc);
        int rows, cols, valid_positions, cycles;
        baseline_t p8b;
        @(negedge clk);
        if (busy !== 1'b0 || done !== 1'b0 || load_req !== 1'b0 || out_rd_valid !== 1'b0 ||
            starts != tile_no || dones != tile_no || seg_acts != 0 || seg_weights != 0 || seg_feeds != 0 || check_saved)
            $fatal(1, "Tile %0d did not start from idle after previous readback", tile_no);
        origin_y = y; origin_x = x; channel_base = oc;
        count = '0;  // Reset only the per-tile TB counters.
        p8b = baseline[y/TILE][x/TILE][oc != 0];
        $display("START reuse4 tile=%0d y=%0d x=%0d oc=%0d P8B_tile=%0d", tile_no, y, x, oc, p8b.id);
        for (int lane = 0; lane < LANES; lane++) begin
            channel_bias[lane*32 +: 32] = biases[2*CHANNELS + oc + lane];
            channel_multiplier[lane*32 +: 32] = multipliers[2*CHANNELS + oc + lane];
        end
        if ($isunknown({channel_bias, channel_multiplier})) $fatal(1, "Tile %0d missing channel parameters", tile_no);
        for (int m = 0; m < POSITIONS; m++) begin
            @(negedge clk); skip_wr_en = 1; skip_wr_addr = 4'(m);
            for (int lane = 0; lane < LANES; lane++)
                skip_wr_data[lane*32 +: 32] = reference_skip(m, lane);
        end
        @(negedge clk); skip_wr_en = 0;
        @(negedge clk); start = 1;
        @(negedge clk); start = 0; channel_bias = 'x; channel_multiplier = 'x;
        for (int group_i = 0; group_i < POSITIONS/SLOTS; group_i++)
            for (int ct = 0; ct < CHUNKS; ct++)
                for (int slot = 0; slot < SLOTS; slot++)
                    load_segment(group_i*SLOTS + slot, ct);

        // accepted_start is the rising clock edge sampling start. done rises
        // when the final postprocessed word has been written, before readback.
        @(posedge done);
        if (($time-accepted_start)%CLOCK_PERIOD != 0) $fatal(1, "Tile %0d done off clock grid", tile_no);
        cycles = int'(($time-accepted_start)/CLOCK_PERIOD);
        read_tile();
        rows = (SIDE-y < TILE) ? SIDE-y : TILE;
        cols = (SIDE-x < TILE) ? SIDE-x : TILE;
        valid_positions = rows*cols;
        // Each tested origin touches one image row edge and one column edge.
        // Each edge contributes three missing taps per position, sharing one corner tap.
        if (starts != tile_no+1 || dones != starts || count.segments != SEGMENTS || count.acks != SEGMENTS ||
            count.clears != SEGMENTS || count.weight_loads != SEGMENTS/SLOTS || count.act_writes != SEGMENTS*K ||
            count.weight_writes != SEGMENTS*K/SLOTS || count.feeds != SEGMENTS*K/2 ||
            count.halo_bytes != (3*(rows+cols)-1)*CHANNELS || count.tail_bytes != (POSITIONS-valid_positions)*CHUNKS*K ||
            count.prefixes != POSITIONS*(CHUNKS-1)*LANES || count.accumulators != POSITIONS*LANES ||
            count.raw_positions != POSITIONS || count.post_positions != POSITIONS ||
            count.valid_reads != valid_positions*LANES || count.tail_reads != (POSITIONS-valid_positions)*LANES)
            $fatal(1, "Tile %0d coverage y=%0d x=%0d oc=%0d seg=%0d wgt=%0d act=%0d FEED=%0d halo=%0d tail_bytes=%0d prefix=%0d acc=%0d valid=%0d tail=%0d",
                   tile_no, y, x, oc, count.segments, count.weight_writes, count.act_writes, count.feeds, count.halo_bytes,
                   count.tail_bytes, count.prefixes, count.accumulators, count.valid_reads, count.tail_reads);
        $display("PERF reuse4 tile=%0d y=%0d x=%0d oc=%0d start_to_done=%0d P8B=%0d cycles_saved=%0d weight_writes64=%0d activation_writes8=%0d pair_FEED=%0d valid=%0d tail=%0d",
                 tile_no, y, x, oc, cycles, p8b.cycles, p8b.cycles-cycles, count.weight_writes, count.act_writes,
                 count.feeds, count.valid_reads, count.tail_reads);
        $fdisplay(csv, "%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                  tile_no, y, x, oc, p8b.id, p8b.cycles, cycles, p8b.cycles-cycles, count.weight_loads,
                  count.weight_writes, count.act_writes, count.feeds, count.halo_bytes, count.tail_bytes,
                  count.valid_reads, count.tail_reads);
        sum_cycles += cycles;
        sum_p8b += p8b.cycles;
        total_valid += count.valid_reads;
        total_tail += count.tail_reads;
        total_prefix += count.prefixes;
        total_acc += count.accumulators;
        tile_no++;
    endtask

    initial begin : stimulus
        rst_n = 0; start = 0; load_done = 0;
        fmap_wr_en = 0; weight_wr_en = 0; skip_wr_en = 0; out_rd_en = 0;
        fmap_wr_addr = 0; weight_wr_addr = 0; skip_wr_addr = 0; out_rd_addr = 0; out_rd_lane_sel = 0;
        fmap_wr_data = 0; weight_wr_data = 0; skip_wr_data = 0; channel_bias = 0; channel_multiplier = 0;
        load_vectors();
        load_baselines();
        csv = $fopen("reuse4_8tiles.csv", "w");
        if (!csv) $fatal(1, "Cannot create reuse4_8tiles.csv");
        $fdisplay(csv, "tile,origin_y,origin_x,channel_base,p8b_tile,p8b_cycles,start_to_done,cycles_saved,weight_loads,weight_writes64,activation_writes8,pair_FEED,halo_bytes,tail_input_bytes,valid_reads,tail_reads");
        repeat (4) @(negedge clk);
        rst_n = 1;  // The only reset release in the eight-tile run.
        for (int ty = 0; ty < 2; ty++) begin
            for (int tx = 0; tx < 2; tx++) begin
                // Alternate channel groups and switch spatial origin on every start.
                run_tile(ty*TILE, tx*TILE, 0);
                run_tile((1-ty)*TILE, tx*TILE, CHANNELS-LANES);
            end
        end
        $fclose(csv);
        for (int idx = 0; idx < PLANE; idx++) begin
            if (seen[idx] != (idx%CHANNELS < LANES || idx%CHANNELS >= CHANNELS-LANES))
                $fatal(1, "Eight-tile HWC coverage mismatch at index %0d", idx);
        end
        if (starts != TILES || dones != TILES || tile_no != TILES || total_valid != VALID_LANES ||
            total_tail != TILES*POSITIONS*LANES-VALID_LANES || total_prefix != TILES*POSITIONS*(CHUNKS-1)*LANES ||
            total_acc != TILES*POSITIONS*LANES)
            $fatal(1, "Eight-tile totals: starts=%0d dones=%0d prefixes=%0d acc=%0d valid=%0d tail=%0d",
                   starts, dones, total_prefix, total_acc, total_valid, total_tail);
        $display("PERF reuse4 8tiles sum_start_to_done=%0d sum_P8B=%0d cycles_saved=%0d report=reuse4_8tiles.csv",
                 sum_cycles, sum_p8b, sum_p8b-sum_cycles);
        $display("PASS: reuse4 layer4.0.conv2 8 tiles: starts=%0d dones=%0d prefixes=%0d final_INT32=%0d valid_INT8=%0d tail_reads=%0d sync_reads=%0d",
                 starts, dones, total_prefix, total_acc, total_valid, total_tail, total_valid+total_tail);
        $finish;
    end
endmodule
