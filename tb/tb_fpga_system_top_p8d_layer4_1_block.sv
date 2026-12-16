`timescale 1ns / 1ps

package p8d_layer41_block_fixture;
    localparam time CLOCK_PERIOD = 10ns, TILE_TIMEOUT = 250_000 * CLOCK_PERIOD;
    localparam int SIDE = 7, CHANNELS = 512, TILE = 4, LANES = 8, CHUNK_C = 64;
    localparam int POSITIONS = TILE*TILE, CHUNKS = CHANNELS/CHUNK_C, K = 9*CHUNK_C;
    localparam int PLANE = SIDE*SIDE*CHANNELS, WEIGHTS = 9*CHANNELS*CHANNELS;
    localparam int SEGMENTS = POSITIONS*CHUNKS, OC_GROUPS = CHANNELS/LANES;
    localparam int TILES_PER_AXIS = (SIDE+TILE-1)/TILE;
    localparam int TILES = TILES_PER_AXIS*TILES_PER_AXIS*OC_GROUPS, BLOCK_TILES = 2*TILES;
    localparam int SYNC_READS = TILES*POSITIONS*LANES, VALID_READS = PLANE;

    // The P7-H files store conv1 followed by conv2 for each layer-indexed tensor.
    logic signed [7:0] input_q [0:PLANE-1], weights [0:2*WEIGHTS-1];
    logic signed [31:0] biases [0:2*CHANNELS-1], multipliers [0:2*CHANNELS-1];
    logic signed [31:0] prefixes [0:2*(CHUNKS-1)*PLANE-1];
    logic signed [31:0] accum [0:2*PLANE-1], golden [0:2*PLANE-1], tail_post [0:2*CHANNELS-1];

    typedef struct packed {
        int y, x, channel_base;
    } tile_t;

    typedef struct packed {
        int unsigned starts, dones, cycles, start_cycle, last_readback_cycle;
        int unsigned weight_loads, weight_writes64, activation_writes8, pair_feeds;
        int unsigned prefixes_checked, final_acc_checked, valid_reads, tail_reads;
    } tile_stats_t;

    typedef struct packed {
        int unsigned conv1_sum, conv1_elapsed, conv2_sum, conv2_elapsed, block_elapsed;
    } block_timing_t;

    function automatic string fixture_file(input string dir, name);
        string file_path;
        int fd;
        file_path = {dir, "/", name, ".mem"};
        fd = $fopen(file_path, "r");
        if (!fd) $fatal(1, "P8-D cannot open %s", file_path);
        $fclose(fd);
        return file_path;
    endfunction

    task automatic load_vectors(input string dir);
        $readmemh(fixture_file(dir, "input"),       input_q);
        $readmemh(fixture_file(dir, "weights"),     weights);
        $readmemh(fixture_file(dir, "biases"),      biases);
        $readmemh(fixture_file(dir, "multipliers"), multipliers);
        $readmemh(fixture_file(dir, "prefix"),      prefixes);
        $readmemh(fixture_file(dir, "acc"),         accum);
        $readmemh(fixture_file(dir, "output"),      golden);
        $readmemh(fixture_file(dir, "tail"),        tail_post);
    endtask

    function automatic tile_t tile_at(input int id);
        tile_t tile_info;
        int spatial;
        // Sweep all 64 channel groups at each output-space origin.
        spatial = id/OC_GROUPS;
        tile_info.y = (spatial/TILES_PER_AXIS)*TILE;
        tile_info.x = (spatial%TILES_PER_AXIS)*TILE;
        tile_info.channel_base = (id%OC_GROUPS)*LANES;
        return tile_info;
    endfunction

    function automatic bit valid_m(input tile_t tile_info, input int m);
        return tile_info.y+m/TILE < SIDE && tile_info.x+m%TILE < SIDE;
    endfunction

    // Call only for in-image centers.
    function automatic int output_idx(input tile_t tile_info, input int m, lane);
        return ((tile_info.y+m/TILE)*SIDE + tile_info.x+m%TILE)*CHANNELS
               + tile_info.channel_base + lane;
    endfunction

    function automatic int input_idx(input tile_t tile_info, input int m, ct, k);
        int y, x;
        if (!valid_m(tile_info, m)) return -1;
        y = tile_info.y + m/TILE + k/(3*CHUNK_C) - 1;
        x = tile_info.x + m%TILE + (k/CHUNK_C)%3 - 1;
        if (y < 0 || x < 0 || y >= SIDE || x >= SIDE) return -1;
        return (y*SIDE+x)*CHANNELS + ct*CHUNK_C + k%CHUNK_C;
    endfunction

    function automatic logic [63:0] weight_word(input int layer, channel_base, ct, k);
        int base;
        base = layer*WEIGHTS + ((k/CHUNK_C)*CHANNELS + ct*CHUNK_C + k%CHUNK_C)*CHANNELS + channel_base;
        for (int lane = 0; lane < LANES; lane++)
            weight_word[lane*8 +: 8] = weights[base+lane];
    endfunction

    function automatic logic signed [31:0] expected_sum(input tile_t tile_info, input int layer, m, ct, lane);
        int idx;
        if (!valid_m(tile_info, m)) return 32'sd0;
        idx = output_idx(tile_info, m, lane);
        if (ct == CHUNKS-1) return accum[layer*PLANE+idx];
        return prefixes[(layer*(CHUNKS-1)+ct)*PLANE+idx];
    endfunction
endpackage


module p8d_layer41_block_stage #(
    parameter int LAYER = 0,
    parameter bit REUSE4_CONV1 = 0
) (input logic clk, rst_n);
    import p8d_layer41_block_fixture::*;

    localparam string VARIANT = REUSE4_CONV1 ? "reuse4_conv1" : "position_conv1";
    localparam bit REUSE4 = REUSE4_CONV1 && LAYER == 0;
    localparam int WEIGHT_LOADS = REUSE4 ? SEGMENTS/TILE : SEGMENTS;

    // P7-H uses mode 2 for the 512-input-channel convolution with 8 chunks.
    wire [1:0] cfg_mode = 2'd2;
    logic [255:0] skip_wr_data;
    logic start = 0, load_done = 0, fmap_wr_en = 0, weight_wr_en = 0, skip_wr_en = 0, out_rd_en = 0;
    logic [255:0] channel_bias, channel_multiplier;
    logic [15:0] fmap_wr_addr, weight_wr_addr, out_rd_addr;
    logic [3:0] skip_wr_addr;
    logic [2:0] out_rd_lane_sel;
    logic [7:0] fmap_wr_data;
    logic [63:0] weight_wr_data;
    wire load_req, load_weight_req, busy, done, any_overflow, out_rd_valid, out_rd_lane_valid;
    wire [3:0] load_m_addr;
    wire [2:0] load_c_tile;
    wire signed [31:0] out_rd_data;
    wire sum_valid;
    wire [255:0] sum_data;

    if (REUSE4) begin : g_tile
        fpga_system_top_p8c_layer4_0_block_tile dut (.*);
        assign sum_valid = dut.sum_wr_en;
        assign sum_data = dut.next_sum;
    end else begin : g_tile
        // Both paths use the P7-H full-block conv2 configuration (post=0).
        fpga_system_top_p7g_layer4_0_tile #(.PIPELINED_POST(LAYER == 0)) dut (.*);
        assign load_weight_req = load_req;
        assign sum_valid = dut.k_done;
        assign sum_data = dut.k_result_packed;
    end
    wire [1:0] act_banks = g_tile.dut.u_activation.bank_wr_en;
    wire [1:0] wgt_banks = g_tile.dut.u_weight.bank_wr_en;
    wire feed_valid = g_tile.dut.feed_valid;
    wire post_write = g_tile.dut.u_output.wr_en;
    wire [15:0] post_addr = g_tile.dut.u_output.wr_addr;

    bit seen [0:PLANE-1];
    // Conv1 captures live reads here. Conv2 receives the completed HWC plane.
    logic signed [7:0] conv1_hwc [0:PLANE-1];
    int handoff_samples = 0;
    bit tile_active = 0;
    tile_t active_tile;
    tile_stats_t count, results [0:TILES-1];
    int sums, acks, output_writes;
    int completed_tiles = 0;
    time accepted, first_start_edge, last_readback_edge;

    function automatic string tile_label;
        return $sformatf("P8-D %s conv%0d y=%0d x=%0d oc_base=%0d", VARIANT, LAYER+1,
                         active_tile.y, active_tile.x, active_tile.channel_base);
    endfunction

    function automatic logic [7:0] activation_at(input int m, ct, k);
        int idx;
        idx = input_idx(active_tile, m, ct, k);
        if (idx < 0) return 8'd0;
        if (LAYER == 0) return input_q[idx];
        return conv1_hwc[idx];
    endfunction

    function automatic logic signed [31:0] shortcut_at(input int m, lane);
        if (LAYER == 0 || !valid_m(active_tile, m)) return 32'sd0;
        return int'($signed(input_q[output_idx(active_tile, m, lane)]));
    endfunction

    task automatic accept_conv1_sample(input int idx, input logic signed [7:0] sample);
        if (LAYER != 1 || completed_tiles != 0 || idx >= PLANE || idx != handoff_samples || $isunknown(sample))
            $fatal(1, "P8-D %s invalid conv1 handoff index=%0d samples=%0d", VARIANT, idx, handoff_samples);
        conv1_hwc[idx] = sample;
        handoff_samples++;
    endtask

    function automatic int unsigned cycles_between(input time first_edge, last_edge);
        if (last_edge < first_edge || (last_edge-first_edge)%CLOCK_PERIOD != 0)
            $fatal(1, "%s invalid edge interval %0t to %0t", tile_label(), first_edge, last_edge);
        return int'((last_edge-first_edge)/CLOCK_PERIOD);
    endfunction

    always @(posedge clk) begin : observe
        int m, ct;
        logic signed [31:0] want;
        if (rst_n) begin
            if ($isunknown({load_req, load_weight_req, busy, done, feed_valid, sum_valid, post_write,
                            out_rd_valid, out_rd_lane_valid}) || any_overflow !== 1'b0)
                $fatal(1, "%s unknown control or overflow M=%0d C=%0d", tile_label(), load_m_addr, load_c_tile);
            if (!tile_active && (start || busy || done || load_req || feed_valid || sum_valid ||
                                 post_write || out_rd_valid || out_rd_lane_valid))
                $fatal(1, "%s unexpected activity between tiles", tile_label());

            if (tile_active) begin
                if (start) begin
                    if (busy || done || count.starts != 0 || $isunknown({channel_bias, channel_multiplier}))
                        $fatal(1, "%s invalid start or channel parameters", tile_label());
                    accepted = $time;
                    if (completed_tiles == 0) first_start_edge = accepted;
                    count.starts++;
                end
                if (count.starts == 1 && count.dones == 0 && $time-accepted >= TILE_TIMEOUT)
                    $fatal(1, "%s timeout M=%0d C=%0d acks=%0d sums=%0d",
                           tile_label(), load_m_addr, load_c_tile, acks, sums);
                if (done) begin
                    if (count.starts != 1 || count.dones != 0 || sums != SEGMENTS ||
                        acks != SEGMENTS || output_writes != POSITIONS)
                        $fatal(1, "%s early or duplicate done acks=%0d sums=%0d output_writes=%0d",
                               tile_label(), acks, sums, output_writes);
                    count.dones++;
                end

                // Count the write enables at the physical RAM banks.
                if (act_banks !== (fmap_wr_en ? (2'b01 << fmap_wr_addr[0]) : 2'b00) ||
                    wgt_banks !== (weight_wr_en ? (2'b01 << weight_wr_addr[0]) : 2'b00) ||
                    (fmap_wr_en && $isunknown(fmap_wr_data)) || (weight_wr_en && $isunknown(weight_wr_data)))
                    $fatal(1, "%s bad BRAM write M=%0d C=%0d act_addr=%0d weight_addr=%0d",
                           tile_label(), load_m_addr, load_c_tile, fmap_wr_addr, weight_wr_addr);
                if (|act_banks) count.activation_writes8++;
                if (|wgt_banks) count.weight_writes64++;
                if (feed_valid) count.pair_feeds++;
                if (load_done) begin
                    if (!load_req || fmap_wr_en || weight_wr_en)
                        $fatal(1, "%s bad load ack M=%0d C=%0d", tile_label(), load_m_addr, load_c_tile);
                    acks++;
                    if (load_weight_req) count.weight_loads++;
                end
                if (sum_valid) begin
                    m  = REUSE4 ? (sums/(TILE*CHUNKS))*TILE + sums%TILE : sums/CHUNKS;
                    ct = REUSE4 ? (sums/TILE)%CHUNKS : sums%CHUNKS;
                    if (sums >= SEGMENTS || load_m_addr !== 4'(m) || load_c_tile !== 3'(ct))
                        $fatal(1, "%s wrong sum destination M=%0d C=%0d expected M=%0d C=%0d",
                               tile_label(), load_m_addr, load_c_tile, m, ct);
                    for (int lane = 0; lane < LANES; lane++) begin
                        want = expected_sum(active_tile, LAYER, m, ct, lane);
                        if ($isunknown(want) || sum_data[lane*32 +: 32] !== want)
                            $fatal(1, "%s INT32 M=%0d C=%0d lane=%0d oc=%0d got=%0d expected=%0d",
                                   tile_label(), m, ct, lane, active_tile.channel_base+lane,
                                   $signed(sum_data[lane*32 +: 32]), want);
                    end
                    if (ct == CHUNKS-1) count.final_acc_checked += LANES;
                    else count.prefixes_checked += LANES;
                    sums++;
                end
                if (post_write) begin
                    if (output_writes >= POSITIONS || post_addr !== 16'(output_writes))
                        $fatal(1, "%s output BRAM write M=%0d expected M=%0d",
                               tile_label(), post_addr, output_writes);
                    for (int lane = 0; lane < LANES; lane++) begin
                        want = shortcut_at(output_writes, lane);
                        if ($isunknown(want) || g_tile.dut.skip_mem[output_writes][lane*32 +: 32] !== want)
                            $fatal(1, "%s shortcut mismatch M=%0d oc=%0d", tile_label(),
                                   output_writes, active_tile.channel_base+lane);
                    end
                    output_writes++;
                end
            end
        end
    end

    task automatic load_segment(input int m, ct);
        // Keep the single-tile falling-edge host cadence, including inter-phase gaps.
        while (load_req !== 1'b1) begin @(posedge clk); #2; end
        if (load_m_addr !== 4'(m) || load_c_tile !== 3'(ct) ||
            load_weight_req !== (!REUSE4 || m%TILE == 0))
            $fatal(1, "%s wrong load request M=%0d C=%0d weight=%b expected M=%0d C=%0d",
                   tile_label(), load_m_addr, load_c_tile, load_weight_req, m, ct);
        for (int k = 0; k < K; k++) begin
            @(negedge clk); fmap_wr_en = 1; fmap_wr_addr = 16'(k);
            fmap_wr_data = activation_at(m, ct, k);
        end
        @(negedge clk); fmap_wr_en = 0;
        if (load_weight_req) begin
            for (int k = 0; k < K; k++) begin
                @(negedge clk); weight_wr_en = 1; weight_wr_addr = 16'(k);
                weight_wr_data = weight_word(LAYER, active_tile.channel_base, ct, k);
            end
        end
        @(negedge clk); weight_wr_en = 0; load_done = 1;
        @(negedge clk); load_done = 0;
        if (load_req !== 1'b0)
            $fatal(1, "%s unconsumed load ack M=%0d C=%0d", tile_label(), m, ct);
    endtask

    task automatic read_tile;
        logic signed [31:0] want, previous;
        bit previous_valid, in_image;
        int idx;
        previous_valid = 0;
        previous = '0;
        for (int m = 0; m < POSITIONS; m++) begin
            in_image = valid_m(active_tile, m);
            for (int lane = 0; lane < LANES; lane++) begin
                if (in_image) begin
                    idx = output_idx(active_tile, m, lane);
                    want = golden[LAYER*PLANE+idx];
                end else begin
                    want = tail_post[LAYER*CHANNELS+active_tile.channel_base+lane];
                end
                @(negedge clk); out_rd_en = 1; out_rd_addr = 16'(m); out_rd_lane_sel = 3'(lane);
                #1;
                if (out_rd_valid !== previous_valid || out_rd_lane_valid !== previous_valid ||
                    (previous_valid && out_rd_data !== previous))
                    $fatal(1, "%s asynchronous read response M=%0d lane=%0d oc=%0d",
                           tile_label(), m, lane, active_tile.channel_base+lane);
                @(posedge clk);
                if (m == POSITIONS-1 && lane == LANES-1) last_readback_edge = $time;
                #2;
                if ($isunknown(want) || out_rd_valid !== 1'b1 || out_rd_lane_valid !== 1'b1 || out_rd_data !== want)
                    $fatal(1, "%s INT8 read M=%0d lane=%0d oc=%0d tail=%b got=%0d expected=%0d",
                           tile_label(), m, lane, active_tile.channel_base+lane, !in_image, out_rd_data, want);
                if (in_image) begin
                    if (seen[idx]) $fatal(1, "%s duplicate HWC index %0d", tile_label(), idx);
                    if (LAYER == 0) conv1_hwc[idx] = out_rd_data[7:0];
                    seen[idx] = 1;
                    count.valid_reads++;
                end else count.tail_reads++;
                previous = out_rd_data;
                previous_valid = 1;
            end
        end
        @(negedge clk); out_rd_en = 0;
        @(posedge clk); #2;
        if (out_rd_valid !== 1'b0 || out_rd_lane_valid !== 1'b0)
            $fatal(1, "%s stale read response", tile_label());
    endtask

    task automatic run_tile(input int id);
        int rows, cols, valid_lanes;
        @(negedge clk);
        tile_active = 1;
        active_tile = tile_at(id);
        count = '0;
        sums = 0; acks = 0; output_writes = 0;
        for (int lane = 0; lane < LANES; lane++) begin
            channel_bias[lane*32 +: 32] = biases[LAYER*CHANNELS+active_tile.channel_base+lane];
            channel_multiplier[lane*32 +: 32] = multipliers[LAYER*CHANNELS+active_tile.channel_base+lane];
        end
        for (int m = 0; m < POSITIONS; m++) begin
            @(negedge clk); skip_wr_en = 1; skip_wr_addr = 4'(m);
            for (int lane = 0; lane < LANES; lane++)
                skip_wr_data[lane*32 +: 32] = shortcut_at(m, lane);
        end
        @(negedge clk); skip_wr_en = 0;
        @(negedge clk); start = 1;
        @(negedge clk); start = 0;

        if (REUSE4) begin
            for (int row = 0; row < TILE; row++)
                for (int ct = 0; ct < CHUNKS; ct++)
                    for (int slot = 0; slot < TILE; slot++) load_segment(row*TILE+slot, ct);
        end else begin
            for (int m = 0; m < POSITIONS; m++)
                for (int ct = 0; ct < CHUNKS; ct++) load_segment(m, ct);
        end
        @(posedge done);
        count.cycles = cycles_between(accepted, $time);
        if (count.cycles == 0) $fatal(1, "%s zero start-to-done interval", tile_label());
        read_tile();

        // Report both edges relative to this DUT's first accepted start.
        count.start_cycle = cycles_between(first_start_edge, accepted);
        count.last_readback_cycle = cycles_between(first_start_edge, last_readback_edge);
        if (count.last_readback_cycle <= count.start_cycle + count.cycles ||
            (id > 0 && count.start_cycle <= results[id-1].last_readback_cycle))
            $fatal(1, "%s invalid layer timing tile=%0d start=%0d cycles=%0d last_read=%0d",
                   tile_label(), id, count.start_cycle, count.cycles, count.last_readback_cycle);

        rows = (SIDE-active_tile.y < TILE) ? SIDE-active_tile.y : TILE;
        cols = (SIDE-active_tile.x < TILE) ? SIDE-active_tile.x : TILE;
        valid_lanes = rows*cols*LANES;
        if (count.starts != 1 || count.dones != 1 || count.weight_loads != WEIGHT_LOADS ||
            count.weight_writes64 != WEIGHT_LOADS*K || count.activation_writes8 != SEGMENTS*K ||
            count.pair_feeds != SEGMENTS*K/2 || count.prefixes_checked != (CHUNKS-1)*POSITIONS*LANES ||
            count.final_acc_checked != POSITIONS*LANES || count.valid_reads != valid_lanes ||
            count.tail_reads != POSITIONS*LANES-valid_lanes)
            $fatal(1, "%s coverage starts=%0d dones=%0d weight_loads=%0d weight_writes64=%0d activation_writes8=%0d pair_FEED=%0d prefix=%0d acc=%0d valid=%0d tail=%0d",
                   tile_label(), count.starts, count.dones, count.weight_loads, count.weight_writes64,
                   count.activation_writes8, count.pair_feeds, count.prefixes_checked, count.final_acc_checked,
                   count.valid_reads, count.tail_reads);
        results[id] = count;
        completed_tiles++;
        @(negedge clk); tile_active = 0;
    endtask

    task automatic run_suite;
        if (LAYER == 1 && handoff_samples != PLANE)
            $fatal(1, "P8-D %s incomplete conv1 HWC handoff, got=%0d expected=%0d",
                   VARIANT, handoff_samples, PLANE);
        for (int id = 0; id < TILES; id++) run_tile(id);
    endtask

    task automatic check_suite(output int unsigned sum_cycles, elapsed_cycles);
        tile_stats_t total;
        total = '0;
        for (int id = 0; id < TILES; id++) begin
            total.starts += results[id].starts;
            total.dones += results[id].dones;
            total.cycles += results[id].cycles;
            total.weight_loads += results[id].weight_loads;
            total.weight_writes64 += results[id].weight_writes64;
            total.activation_writes8 += results[id].activation_writes8;
            total.pair_feeds += results[id].pair_feeds;
            total.prefixes_checked += results[id].prefixes_checked;
            total.final_acc_checked += results[id].final_acc_checked;
            total.valid_reads += results[id].valid_reads;
            total.tail_reads += results[id].tail_reads;
        end
        for (int idx = 0; idx < PLANE; idx++) begin
            if (!seen[idx])
                $fatal(1, "P8-D %s conv%0d missing HWC index %0d", VARIANT, LAYER+1, idx);
        end
        if (completed_tiles != TILES || total.starts != TILES || total.dones != TILES ||
            total.prefixes_checked != (CHUNKS-1)*SYNC_READS || total.final_acc_checked != SYNC_READS ||
            total.valid_reads != VALID_READS || total.tail_reads != SYNC_READS-VALID_READS)
            $fatal(1, "P8-D %s conv%0d bad totals tiles=%0d starts=%0d dones=%0d prefix=%0d acc=%0d valid=%0d tail=%0d",
                   VARIANT, LAYER+1, completed_tiles, total.starts, total.dones, total.prefixes_checked,
                   total.final_acc_checked, total.valid_reads, total.tail_reads);

        sum_cycles = total.cycles;
        elapsed_cycles = cycles_between(first_start_edge, last_readback_edge);
        if (elapsed_cycles <= sum_cycles || elapsed_cycles != results[TILES-1].last_readback_cycle)
            $fatal(1, "P8-D %s conv%0d invalid elapsed cycles=%0d sum=%0d", VARIANT, LAYER+1, elapsed_cycles, sum_cycles);
        $display("TOTAL P8-D %s conv%0d tiles=%0d starts=%0d dones=%0d prefix_INT32=%0d final_INT32=%0d sync_reads=%0d valid_INT8=%0d tail_reads=%0d",
                 VARIANT, LAYER+1, completed_tiles, total.starts, total.dones, total.prefixes_checked, total.final_acc_checked,
                 total.valid_reads+total.tail_reads, total.valid_reads, total.tail_reads);
        $display("PERF P8-D %s conv%0d sum_start_to_done=%0d first_start_to_last_readback=%0d weight_loads=%0d weight_writes64=%0d activation_writes8=%0d pair_FEED=%0d",
                 VARIANT, LAYER+1, sum_cycles, elapsed_cycles, total.weight_loads, total.weight_writes64,
                 total.activation_writes8, total.pair_feeds);
    endtask
endmodule


module p8d_layer41_block_path #(
    parameter bit REUSE4_CONV1 = 0
) (input logic clk, rst_n);
    import p8d_layer41_block_fixture::*;

    localparam string VARIANT = REUSE4_CONV1 ? "reuse4_conv1" : "position_conv1";

    p8d_layer41_block_stage #(.LAYER(0), .REUSE4_CONV1(REUSE4_CONV1)) conv1 (.clk(clk), .rst_n(rst_n));
    p8d_layer41_block_stage #(.LAYER(1), .REUSE4_CONV1(REUSE4_CONV1)) conv2 (.clk(clk), .rst_n(rst_n));

    task automatic run_block(output block_timing_t timing);
        conv1.run_suite();
        conv1.check_suite(timing.conv1_sum, timing.conv1_elapsed);

        // Transfer the checked live readbacks in HWC order at the layer boundary.
        // The host-side copy consumes no simulated clocks.
        for (int idx = 0; idx < PLANE; idx++)
            conv2.accept_conv1_sample(idx, conv1.conv1_hwc[idx]);
        $display("P8-D %s handed off %0d live conv1 HWC samples to conv2", VARIANT, conv2.handoff_samples);

        conv2.run_suite();
        conv2.check_suite(timing.conv2_sum, timing.conv2_elapsed);

        if (conv1.completed_tiles + conv2.completed_tiles != BLOCK_TILES ||
            conv2.first_start_edge <= conv1.last_readback_edge)
            $fatal(1, "P8-D %s invalid block coverage or layer transition", VARIANT);
        timing.block_elapsed = conv2.cycles_between(conv1.first_start_edge, conv2.last_readback_edge);
        $display("BLOCK P8-D %s tiles=%0d conv1_first_start_to_conv2_last_readback=%0d",
                 VARIANT, conv1.completed_tiles+conv2.completed_tiles, timing.block_elapsed);
    endtask
endmodule


module tb_fpga_system_top_p8d_layer4_1_block;
    import p8d_layer41_block_fixture::*;
    localparam string CSV_NAME = "p8d_layer41_block.csv";
    localparam int PROGRESS_INTERVAL = 16;

    logic clk = 0, rst_n = 0;
    always #(CLOCK_PERIOD/2) clk = ~clk;

    p8d_layer41_block_path position (.clk(clk), .rst_n(rst_n));
    p8d_layer41_block_path #(.REUSE4_CONV1(1)) reuse4 (.clk(clk), .rst_n(rst_n));

    task automatic write_schedule_stats(input int csv, input tile_stats_t s);
        $fwrite(csv, ",%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                s.weight_loads, s.weight_writes64, s.activation_writes8, s.pair_feeds,
                s.valid_reads, s.tail_reads, s.start_cycle, s.last_readback_cycle);
    endtask

    task automatic write_tile_results(input int csv);
        tile_t tile_info;
        tile_stats_t p, r;
        for (int layer = 1; layer <= 2; layer++) begin
            for (int id = 0; id < TILES; id++) begin
                if (layer == 1) begin
                    wait (position.conv1.completed_tiles > id && reuse4.conv1.completed_tiles > id);
                    p = position.conv1.results[id];
                    r = reuse4.conv1.results[id];
                end else begin
                    wait (position.conv2.completed_tiles > id && reuse4.conv2.completed_tiles > id);
                    p = position.conv2.results[id];
                    r = reuse4.conv2.results[id];
                end
                tile_info = tile_at(id);
                $fwrite(csv, "%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                        layer, id, tile_info.y, tile_info.x, tile_info.channel_base, p.cycles, r.cycles,
                        int'(p.cycles)-int'(r.cycles));
                write_schedule_stats(csv, p);
                write_schedule_stats(csv, r);
                $fdisplay(csv, "");
                $fflush(csv);
                if (id == 0 || (id+1)%PROGRESS_INTERVAL == 0 || id+1 == TILES)
                    $display("P8-D block conv%0d %0d/%0d y=%0d x=%0d oc=%0d position_cycles=%0d reuse4_cycles=%0d",
                             layer, id+1, TILES, tile_info.y, tile_info.x, tile_info.channel_base, p.cycles, r.cycles);
            end
        end
    endtask

    initial begin : compare_paths
        string dir;
        int csv;
        block_timing_t p, r;
        if (!$value$plusargs("P7H_LAYER41_DATA_DIR=%s", dir)) dir = "reference/p7h_layer4_1";
        load_vectors(dir);
        csv = $fopen(CSV_NAME, "w");
        if (!csv) $fatal(1, "P8-D cannot create %s", CSV_NAME);
        $fdisplay(csv, "%s", {"conv,tile,origin_y,origin_x,channel_base,position_cycles,reuse4_cycles,cycles_saved,",
                              "position_weight_loads,position_weight_writes64,position_activation_writes8,position_pair_FEED,",
                              "position_valid_reads,position_tail_reads,position_start_cycle,position_last_readback_cycle,",
                              "reuse4_weight_loads,reuse4_weight_writes64,reuse4_activation_writes8,reuse4_pair_FEED,",
                              "reuse4_valid_reads,reuse4_tail_reads,reuse4_start_cycle,reuse4_last_readback_cycle"});
        $fflush(csv);

        repeat (4) @(negedge clk);
        rst_n = 1;
        fork
            position.run_block(p);
            reuse4.run_block(r);
            write_tile_results(csv);
        join

        if (p.conv2_sum != r.conv2_sum || p.conv2_elapsed != r.conv2_elapsed)
            $fatal(1, "P8-D conv2 timing differs: position sum=%0d elapsed=%0d, reuse4 sum=%0d elapsed=%0d",
                   p.conv2_sum, p.conv2_elapsed, r.conv2_sum, r.conv2_elapsed);
        $fclose(csv);
        $display("PERF P8-D block comparison conv1_cycles_saved=%0d conv2_cycles_saved=%0d block_elapsed_cycles_saved=%0d report=%s",
                 int'(p.conv1_sum)-int'(r.conv1_sum), int'(p.conv2_sum)-int'(r.conv2_sum),
                 int'(p.block_elapsed)-int'(r.block_elapsed), CSV_NAME);
        $display("PASS: P8-D layer4.1 residual block 512-tile comparison");
        $finish;
    end
endmodule
