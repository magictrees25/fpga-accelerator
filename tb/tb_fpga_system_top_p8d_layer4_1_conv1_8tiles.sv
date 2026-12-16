`timescale 1ns / 1ps

package p8d_layer41_conv1_8tiles_fixture;
    localparam time CLOCK_PERIOD = 10ns, TILE_TIMEOUT = 250_000 * CLOCK_PERIOD;
    localparam int SIDE = 7, CHANNELS = 512, TILE = 4, LANES = 8, CHUNK_C = 64;
    localparam int POSITIONS = TILE*TILE, CHUNKS = CHANNELS/CHUNK_C, K = 9*CHUNK_C;
    localparam int PLANE = SIDE*SIDE*CHANNELS, WEIGHTS = 9*CHANNELS*CHANNELS;
    localparam int SEGMENTS = POSITIONS*CHUNKS, TILES = 8;
    localparam int VALID_READS = SIDE*SIDE*2*LANES;

    // The P7-H files contain conv1 first, then conv2. All indices below use conv1.
    logic signed [7:0] input_q [0:PLANE-1], weights [0:2*WEIGHTS-1];
    logic signed [31:0] biases [0:2*CHANNELS-1], multipliers [0:2*CHANNELS-1];
    logic signed [31:0] prefixes [0:2*(CHUNKS-1)*PLANE-1];
    logic signed [31:0] accum [0:2*PLANE-1], golden [0:2*PLANE-1], tail_post [0:2*CHANNELS-1];

    typedef struct packed {
        int y, x, channel_base;
    } tile_t;

    typedef struct packed {
        int unsigned starts, dones, cycles;
        int unsigned weight_loads, weight_writes64, activation_writes8, pair_feeds;
        int unsigned prefixes_checked, final_acc_checked, valid_reads, tail_reads;
    } tile_stats_t;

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
        int row, group_index;
        // Switch both the spatial origin and the channel group on every start.
        row = id/4;
        group_index = id%2;
        tile_info.y = (row ^ group_index)*TILE;
        tile_info.x = ((id/2)%2)*TILE;
        tile_info.channel_base = group_index*(CHANNELS-LANES);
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

    function automatic logic [7:0] activation(input tile_t tile_info, input int m, ct, k);
        int y, x;
        if (!valid_m(tile_info, m)) return 8'd0;
        y = tile_info.y + m/TILE + k/(3*CHUNK_C) - 1;
        x = tile_info.x + m%TILE + (k/CHUNK_C)%3 - 1;
        if (y < 0 || x < 0 || y >= SIDE || x >= SIDE) return 8'd0;
        return input_q[(y*SIDE+x)*CHANNELS + ct*CHUNK_C + k%CHUNK_C];
    endfunction

    function automatic logic [63:0] weight_word(input int channel_base, ct, k);
        int base;
        base = ((k/CHUNK_C)*CHANNELS + ct*CHUNK_C + k%CHUNK_C)*CHANNELS + channel_base;
        for (int lane = 0; lane < LANES; lane++)
            weight_word[lane*8 +: 8] = weights[base+lane];
    endfunction

    function automatic logic signed [31:0] expected_sum(input tile_t tile_info, input int m, ct, lane);
        int idx;
        if (!valid_m(tile_info, m)) return 32'sd0;
        idx = output_idx(tile_info, m, lane);
        if (ct == CHUNKS-1) return accum[idx];
        return prefixes[ct*PLANE+idx];
    endfunction
endpackage


module p8d_layer41_conv1_8tiles_case #(
    parameter bit REUSE4 = 0
) (input logic clk, rst_n);
    import p8d_layer41_conv1_8tiles_fixture::*;

    localparam string VARIANT = REUSE4 ? "reuse4" : "position";
    localparam int WEIGHT_LOADS = REUSE4 ? SEGMENTS/TILE : SEGMENTS;

    // P7-H uses mode 2 for the 512-input-channel convolution with 8 chunks.
    wire [1:0] cfg_mode = 2'd2;
    wire [255:0] skip_wr_data = '0;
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
        fpga_system_top_p7g_layer4_0_tile #(.PIPELINED_POST(1)) dut (.*);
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
    bit tile_active = 0;
    tile_t active_tile;
    tile_stats_t count, results [0:TILES-1];
    int sums, acks, output_writes;
    time accepted;

    function automatic string tile_label;
        return $sformatf("P8-D %s y=%0d x=%0d oc_base=%0d", VARIANT,
                         active_tile.y, active_tile.x, active_tile.channel_base);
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
                        want = expected_sum(active_tile, m, ct, lane);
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
            fmap_wr_data = activation(active_tile, m, ct, k);
        end
        @(negedge clk); fmap_wr_en = 0;
        if (load_weight_req) begin
            for (int k = 0; k < K; k++) begin
                @(negedge clk); weight_wr_en = 1; weight_wr_addr = 16'(k);
                weight_wr_data = weight_word(active_tile.channel_base, ct, k);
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
                    want = golden[idx];
                end else begin
                    want = tail_post[active_tile.channel_base+lane];
                end
                @(negedge clk); out_rd_en = 1; out_rd_addr = 16'(m); out_rd_lane_sel = 3'(lane);
                #1;
                if (out_rd_valid !== previous_valid || out_rd_lane_valid !== previous_valid ||
                    (previous_valid && out_rd_data !== previous))
                    $fatal(1, "%s asynchronous read response M=%0d lane=%0d oc=%0d",
                           tile_label(), m, lane, active_tile.channel_base+lane);
                @(posedge clk); #2;
                if ($isunknown(want) || out_rd_valid !== 1'b1 || out_rd_lane_valid !== 1'b1 || out_rd_data !== want)
                    $fatal(1, "%s INT8 read M=%0d lane=%0d oc=%0d tail=%b got=%0d expected=%0d",
                           tile_label(), m, lane, active_tile.channel_base+lane, !in_image, out_rd_data, want);
                if (in_image) begin
                    if (seen[idx]) $fatal(1, "%s duplicate HWC index %0d", tile_label(), idx);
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
        time elapsed;
        int rows, cols, valid_lanes;
        @(negedge clk);
        tile_active = 1;
        active_tile = tile_at(id);
        count = '0;
        sums = 0; acks = 0; output_writes = 0;
        for (int lane = 0; lane < LANES; lane++) begin
            channel_bias[lane*32 +: 32] = biases[active_tile.channel_base+lane];
            channel_multiplier[lane*32 +: 32] = multipliers[active_tile.channel_base+lane];
        end
        for (int m = 0; m < POSITIONS; m++) begin
            @(negedge clk); skip_wr_en = 1; skip_wr_addr = 4'(m);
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
        elapsed = $time - accepted;
        if (elapsed == 0 || elapsed % CLOCK_PERIOD != 0)
            $fatal(1, "%s invalid start-to-done interval %0t", tile_label(), elapsed);
        count.cycles = int'(elapsed/CLOCK_PERIOD);
        read_tile();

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
        $display("%s tile=%0d start_to_done=%0d valid=%0d tail=%0d",
                 tile_label(), id, count.cycles, count.valid_reads, count.tail_reads);
        @(negedge clk); tile_active = 0;
    endtask

    task automatic run_suite;
        for (int id = 0; id < TILES; id++) run_tile(id);
    endtask

    task automatic check_suite(output int unsigned cycles);
        tile_stats_t total;
        bit selected;
        total = '0;
        for (int id = 0; id < TILES; id++) begin
            total.starts += results[id].starts;
            total.dones += results[id].dones;
            total.cycles += results[id].cycles;
            total.prefixes_checked += results[id].prefixes_checked;
            total.final_acc_checked += results[id].final_acc_checked;
            total.valid_reads += results[id].valid_reads;
            total.tail_reads += results[id].tail_reads;
        end
        for (int idx = 0; idx < PLANE; idx++) begin
            selected = idx%CHANNELS < LANES || idx%CHANNELS >= CHANNELS-LANES;
            if (seen[idx] != selected)
                $fatal(1, "P8-D %s HWC coverage mismatch at index %0d", VARIANT, idx);
        end
        if (total.starts != TILES || total.dones != TILES ||
            total.prefixes_checked != TILES*(CHUNKS-1)*POSITIONS*LANES ||
            total.final_acc_checked != TILES*POSITIONS*LANES || total.valid_reads != VALID_READS ||
            total.tail_reads != TILES*POSITIONS*LANES-VALID_READS)
            $fatal(1, "P8-D %s bad totals starts=%0d dones=%0d prefix=%0d acc=%0d valid=%0d tail=%0d",
                   VARIANT, total.starts, total.dones, total.prefixes_checked, total.final_acc_checked,
                   total.valid_reads, total.tail_reads);
        cycles = total.cycles;
        $display("TOTAL P8-D %s cycles=%0d starts=%0d dones=%0d prefix_INT32=%0d final_INT32=%0d sync_reads=%0d valid_INT8=%0d tail_reads=%0d",
                 VARIANT, cycles, total.starts, total.dones, total.prefixes_checked, total.final_acc_checked,
                 total.valid_reads+total.tail_reads, total.valid_reads, total.tail_reads);
    endtask
endmodule


module tb_fpga_system_top_p8d_layer4_1_conv1_8tiles;
    import p8d_layer41_conv1_8tiles_fixture::*;
    logic clk = 0, rst_n = 0;
    always #(CLOCK_PERIOD/2) clk = ~clk;

    p8d_layer41_conv1_8tiles_case position (.clk(clk), .rst_n(rst_n));
    p8d_layer41_conv1_8tiles_case #(.REUSE4(1)) reuse4 (.clk(clk), .rst_n(rst_n));

    initial begin : compare_schedules
        string dir;
        int csv;
        int unsigned position_cycles, reuse4_cycles;
        tile_t tile_info;
        tile_stats_t p, r;
        if (!$value$plusargs("P7H_LAYER41_DATA_DIR=%s", dir)) dir = "reference/p7h_layer4_1";
        load_vectors(dir);
        csv = $fopen("p8d_layer41_conv1_8tiles.csv", "w");
        if (!csv) $fatal(1, "P8-D cannot create p8d_layer41_conv1_8tiles.csv");
        $fdisplay(csv, "%s", {"tile,origin_y,origin_x,channel_base,position_cycles,reuse4_cycles,cycles_saved,",
                              "position_weight_loads,position_weight_writes64,position_activation_writes8,position_pair_FEED,",
                              "position_valid_reads,position_tail_reads,",
                              "reuse4_weight_loads,reuse4_weight_writes64,reuse4_activation_writes8,reuse4_pair_FEED,",
                              "reuse4_valid_reads,reuse4_tail_reads"});

        repeat (4) @(negedge clk);
        rst_n = 1;
        fork
            position.run_suite();
            reuse4.run_suite();
        join

        for (int id = 0; id < TILES; id++) begin
            tile_info = tile_at(id);
            p = position.results[id];
            r = reuse4.results[id];
            $fdisplay(csv, "%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                      id, tile_info.y, tile_info.x, tile_info.channel_base, p.cycles, r.cycles,
                      int'(p.cycles)-int'(r.cycles),
                      p.weight_loads, p.weight_writes64, p.activation_writes8, p.pair_feeds, p.valid_reads, p.tail_reads,
                      r.weight_loads, r.weight_writes64, r.activation_writes8, r.pair_feeds, r.valid_reads, r.tail_reads);
        end
        position.check_suite(position_cycles);
        reuse4.check_suite(reuse4_cycles);
        $fclose(csv);
        $display("PERF P8-D layer4.1.conv1 8 tiles cycles_saved=%0d report=p8d_layer41_conv1_8tiles.csv",
                 int'(position_cycles)-int'(reuse4_cycles));
        $display("PASS: P8-D layer4.1.conv1 8-tile comparison");
        $finish;
    end
endmodule
