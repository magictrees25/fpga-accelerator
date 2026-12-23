`timescale 1ns / 1ps

module p8e_layer41_conv1_window_case #(
    parameter int TILE_COUNT = p8d_layer41_conv1_8tiles_fixture::TILES,
    parameter bit CAPTURE_HWC = 0
) (input logic clk, rst_n);
    import p8d_layer41_conv1_8tiles_fixture::*;

    localparam int WINDOW_COLS = TILE + 2;
    localparam int WINDOW_BYTES = 3*WINDOW_COLS*CHUNK_C;
    localparam int LOADS = SEGMENTS/TILE;
    localparam int PAIRS = K/2;

    typedef struct packed {
        tile_stats_t core;
        int unsigned acks, act_loads, empty_acks, reqs, masked_nonzero_bytes, load_cycles, start_cycle, last_readback_cycle;
    } window_stats_t;

    wire [1:0] cfg_mode = 2'd2;
    wire [255:0] skip_wr_data = '0;
    logic [15:0] cfg_valid_positions;
    logic start = 0, load_done = 0, fmap_wr_en = 0, weight_wr_en = 0, skip_wr_en = 0, out_rd_en = 0;
    logic [255:0] channel_bias, channel_multiplier;
    logic [15:0] fmap_wr_addr, weight_wr_addr, out_rd_addr;
    logic [3:0] skip_wr_addr;
    logic [2:0] out_rd_lane_sel;
    logic [7:0] fmap_wr_data;
    logic [63:0] weight_wr_data;
    wire load_req, load_act_req, load_weight_req, busy, done, any_overflow;
    wire out_rd_valid, out_rd_lane_valid;
    wire [3:0] load_m_addr;
    wire [2:0] load_c_tile;
    wire signed [31:0] out_rd_data;

    fpga_system_top_p8e_layer4_1_conv1_tile #(.MASK_TAIL_CENTERS(1)) dut (.*);

    wire [1:0] act_banks = dut.u_activation.bank_wr_en;
    wire [1:0] wgt_banks = dut.u_weight.bank_wr_en;
    wire pair_req = dut.pair_req_en;
    wire feed = dut.feed_valid;
    wire sum_valid = dut.sum_wr_en;
    wire [7:0] post_valid = dut.post_valid;

    bit seen [0:PLANE-1];
    logic signed [7:0] conv1_hwc [0:PLANE-1];
    bit active = 0, prev_req;
    tile_t current_tile;
    window_stats_t count, results [0:TILE_COUNT-1];
    int sums, posts, act_writes, wgt_writes, reqs, feeds;
    time accepted, first_start_edge, last_readback_edge;
    int completed_tiles = 0;

    function automatic string tile_label;
        return $sformatf("P8-E y=%0d x=%0d oc_base=%0d",
                         current_tile.y,current_tile.x,current_tile.channel_base);
    endfunction

    function automatic logic [7:0] input_byte(input int y, x, ci);
        if (y < 0 || y >= SIDE || x < 0 || x >= SIDE) return 8'd0;
        return input_q[(y*SIDE+x)*CHANNELS+ci];
    endfunction

    function automatic logic [31:0] expected_output(input int m, lane);
        if (valid_m(current_tile,m)) return golden[output_idx(current_tile,m,lane)];
        return tail_post[current_tile.channel_base+lane];
    endfunction

    always @(posedge clk) begin : observe
        int m, ct, k, pair_addr, y, x, ci;
        bit first;
        logic [15:0] expected_act, expected_raw;
        logic [127:0] expected_wgt;
        logic [31:0] expected_lane;
        if (rst_n) begin
            if ($isunknown({load_req,load_act_req,load_weight_req,busy,done,pair_req,feed,sum_valid,
                            out_rd_valid,out_rd_lane_valid}) || any_overflow !== 1'b0)
                $fatal(1,"%s invalid control or overflow t=%0t",tile_label(),$time);
            if (!active && (start || busy || done || load_req || pair_req || feed || sum_valid ||
                            post_valid !== 8'h00 || out_rd_valid))
                $fatal(1,"%s unexpected activity between tiles t=%0t",tile_label(),$time);

            if (active) begin
                m = (sums/(TILE*CHUNKS))*TILE + sums%TILE;
                ct = (sums/TILE)%CHUNKS;
                first = (m%TILE == 0);

                if (start) begin
                    if (busy || done || count.core.starts != 0 ||
                        $isunknown({channel_bias,channel_multiplier,cfg_valid_positions}))
                        $fatal(1,"%s unexpected start t=%0t",tile_label(),$time);
                    accepted = $time;
                    count.core.starts++;
                end
                if (count.core.starts == 1 && count.core.dones == 0 && $time-accepted >= TILE_TIMEOUT)
                    $fatal(1,"%s timeout M=%0d C=%0d acks=%0d sums=%0d",tile_label(),m,ct,count.acks,sums);
                if (load_req) count.load_cycles++;
                if (done) begin
                    if (count.core.starts != 1 || count.core.dones != 0 || count.acks != SEGMENTS ||
                        sums != SEGMENTS || posts != POSITIONS)
                        $fatal(1,"%s bad done acks=%0d sums=%0d posts=%0d",tile_label(),count.acks,sums,posts);
                    count.core.dones++;
                end

                if (act_banks !== (fmap_wr_en ? (2'b01 << fmap_wr_addr[0]) : 2'b00) ||
                    wgt_banks !== (weight_wr_en ? (2'b01 << weight_wr_addr[0]) : 2'b00))
                    $fatal(1,"%s BRAM enables M=%0d C=%0d act=%b wgt=%b",tile_label(),m,ct,act_banks,wgt_banks);
                if (|act_banks) begin
                    if (!first || !load_act_req || act_writes >= WINDOW_BYTES || $isunknown(fmap_wr_data) ||
                        fmap_wr_addr !== 16'(act_writes) || dut.u_activation.bank_wr_addr !== 16'(act_writes/2))
                        $fatal(1,"%s activation write M=%0d C=%0d addr=%0d expected=%0d",
                               tile_label(),m,ct,fmap_wr_addr,act_writes);
                    act_writes++;
                    count.core.activation_writes8++;
                end
                if (|wgt_banks) begin
                    if (!first || !load_weight_req || wgt_writes >= K || $isunknown(weight_wr_data) ||
                        weight_wr_addr !== 16'(wgt_writes) || dut.u_weight.bank_wr_addr !== 16'(wgt_writes/2))
                        $fatal(1,"%s weight write M=%0d C=%0d addr=%0d expected=%0d",
                               tile_label(),m,ct,weight_wr_addr,wgt_writes);
                    wgt_writes++;
                    count.core.weight_writes64++;
                end
                if (load_done) begin
                    if (!load_req || fmap_wr_en || weight_wr_en || count.acks != sums ||
                        load_m_addr !== 4'(m) || load_c_tile !== 3'(ct) ||
                        act_writes != (first ? WINDOW_BYTES : 0) || wgt_writes != (first ? K : 0))
                        $fatal(1,"%s bad ack M=%0d C=%0d act=%0d wgt=%0d",tile_label(),m,ct,act_writes,wgt_writes);
                    count.acks++;
                    if (act_writes != 0) count.act_loads++;
                    if (wgt_writes != 0) count.core.weight_loads++;
                    if (act_writes == 0 && wgt_writes == 0) count.empty_acks++;
                    act_writes = 0;
                    wgt_writes = 0;
                end

                if (feed !== prev_req || dut.act_valid !== prev_req || dut.wgt_rsp_valid !== {2{prev_req}})
                    $fatal(1,"%s pair response latency M=%0d C=%0d K=%0d prev_req=%b",
                           tile_label(),m,ct,dut.k_base,prev_req);
                prev_req = pair_req;
                if (pair_req) begin
                    k = 2*reqs;
                    pair_addr = ((k/(3*CHUNK_C))*WINDOW_COLS + m%TILE + (k/CHUNK_C)%3)
                                *(CHUNK_C/2) + (k%CHUNK_C)/2;
                    if (sums >= SEGMENTS || count.acks != sums+1 || reqs >= PAIRS ||
                        load_m_addr !== 4'(m) || load_c_tile !== 3'(ct) ||
                        dut.fetch_k_base !== 16'(k) || dut.act_rd_pair !== 16'(pair_addr))
                        $fatal(1,"%s bad request M=%0d C=%0d K=%0d/%0d pair_addr=%0d/%0d",
                               tile_label(),m,ct,dut.fetch_k_base,k,dut.act_rd_pair,pair_addr);
                    reqs++;
                    count.reqs++;
                end
                if (feed) begin
                    k = 2*feeds;
                    if (feeds >= PAIRS || dut.k_base !== 16'(k))
                        $fatal(1,"%s bad FEED M=%0d C=%0d K=%0d/%0d",tile_label(),m,ct,dut.k_base,k);
                    expected_act = {activation(current_tile,m,ct,k+1),activation(current_tile,m,ct,k)};
                    expected_wgt = {weight_word(current_tile.channel_base,ct,k+1),
                                    weight_word(current_tile.channel_base,ct,k)};
                    if ($isunknown({expected_act,expected_wgt}) ||
                        dut.act_pair_packed !== expected_act || dut.wgt_pair_packed !== expected_wgt)
                        $fatal(1,"%s bad FEED M=%0d C=%0d K=%0d act=%h/%h wgt=%h/%h",
                               tile_label(),m,ct,k,dut.act_pair_packed,expected_act,dut.wgt_pair_packed,expected_wgt);
                    if (!valid_m(current_tile,m)) begin
                        // At an invalid center, the BRAM can still contain real input pixels.
                        y = current_tile.y + m/TILE + k/(3*CHUNK_C) - 1;
                        x = current_tile.x + m%TILE + (k/CHUNK_C)%3 - 1;
                        ci = ct*CHUNK_C + k%CHUNK_C;
                        expected_raw = {input_byte(y,x,ci+1),input_byte(y,x,ci)};
                        if ($isunknown(expected_raw) || dut.act_pair_mem !== expected_raw)
                            $fatal(1,"%s tail BRAM M=%0d C=%0d K=%0d raw=%h expected=%h",
                                   tile_label(),m,ct,k,dut.act_pair_mem,expected_raw);
                        if (dut.act_pair_mem[7:0] != 0) count.masked_nonzero_bytes++;
                        if (dut.act_pair_mem[15:8] != 0) count.masked_nonzero_bytes++;
                    end
                    feeds++;
                    count.core.pair_feeds++;
                end
                if (sum_valid) begin
                    if (sums >= SEGMENTS || load_m_addr !== 4'(m) || load_c_tile !== 3'(ct) ||
                        reqs != PAIRS || feeds != PAIRS)
                        $fatal(1,"%s partial sum destination M=%0d C=%0d req=%0d feed=%0d",
                               tile_label(),m,ct,reqs,feeds);
                    for (int lane = 0; lane < LANES; lane++) begin
                        expected_lane = expected_sum(current_tile,m,ct,lane);
                        if ($isunknown(expected_lane) || dut.next_sum[lane*32+:32] !== expected_lane)
                            $fatal(1,"%s INT32 M=%0d C=%0d lane=%0d got=%0d expected=%0d",
                                   tile_label(),m,ct,lane,$signed(dut.next_sum[lane*32+:32]),$signed(expected_lane));
                    end
                    if (ct == CHUNKS-1) count.core.final_acc_checked += LANES;
                    else count.core.prefixes_checked += LANES;
                    sums++;
                    reqs = 0;
                    feeds = 0;
                end
                if (post_valid !== 8'h00) begin
                    if (post_valid !== 8'hff || posts >= POSITIONS || dut.u_output.wr_addr !== 16'(posts))
                        $fatal(1,"%s invalid post M=%0d expected=%0d valid=%b",
                               tile_label(),dut.u_output.wr_addr,posts,post_valid);
                    for (int lane = 0; lane < LANES; lane++) begin
                        expected_lane = expected_output(posts,lane);
                        if ($isunknown(expected_lane) || dut.post_data[lane*32+:32] !== expected_lane)
                            $fatal(1,"%s post M=%0d lane=%0d got=%0d expected=%0d",
                                   tile_label(),posts,lane,$signed(dut.post_data[lane*32+:32]),$signed(expected_lane));
                    end
                    posts++;
                end
            end
        end
    end

    task automatic load_segment(input int m, ct);
        bit first;
        int y, x, ci;
        first = (m%TILE == 0);
        while (load_req !== 1'b1) begin @(posedge clk); #2; end
        if (load_m_addr !== 4'(m) || load_c_tile !== 3'(ct) ||
            load_act_req !== first || load_weight_req !== first)
            $fatal(1,"%s bad load request expected M=%0d C=%0d got M=%0d C=%0d act=%b wgt=%b",
                   tile_label(),m,ct,load_m_addr,load_c_tile,load_act_req,load_weight_req);
        if (first) begin
            for (int addr = 0; addr < WINDOW_BYTES; addr++) begin
                @(negedge clk);
                y = current_tile.y + m/TILE + addr/(WINDOW_COLS*CHUNK_C) - 1;
                x = current_tile.x + (addr/CHUNK_C)%WINDOW_COLS - 1;
                ci = ct*CHUNK_C + addr%CHUNK_C;
                fmap_wr_en = 1;
                fmap_wr_addr = 16'(addr);
                fmap_wr_data = input_byte(y,x,ci);
            end
        end
        // Keep both phase gaps and the ack even for the three empty slots.
        @(negedge clk); fmap_wr_en = 0;
        if (first) begin
            for (int k = 0; k < K; k++) begin
                @(negedge clk); weight_wr_en = 1; weight_wr_addr = 16'(k);
                weight_wr_data = weight_word(current_tile.channel_base,ct,k);
            end
        end
        @(negedge clk); weight_wr_en = 0; load_done = 1;
        @(negedge clk); load_done = 0;
        if (load_req !== 1'b0)
            $fatal(1,"%s unconsumed ack M=%0d C=%0d",tile_label(),m,ct);
    endtask

    task automatic read_tile;
        logic signed [31:0] expected_lane, previous;
        bit previous_valid;
        int idx;
        previous_valid = 0;
        previous = '0;
        for (int m = 0; m < POSITIONS; m++) begin
            for (int lane = 0; lane < LANES; lane++) begin
                expected_lane = expected_output(m,lane);
                @(negedge clk); out_rd_en = 1; out_rd_addr = 16'(m); out_rd_lane_sel = 3'(lane);
                #1;
                if (out_rd_valid !== previous_valid || out_rd_lane_valid !== previous_valid ||
                    (previous_valid && out_rd_data !== previous))
                    $fatal(1,"%s asynchronous read M=%0d lane=%0d",tile_label(),m,lane);
                @(posedge clk);
                if (m == POSITIONS-1 && lane == LANES-1) last_readback_edge = $time;
                #2;
                if ($isunknown(expected_lane) || out_rd_valid !== 1'b1 ||
                    out_rd_lane_valid !== 1'b1 || out_rd_data !== expected_lane)
                    $fatal(1,"%s INT8 read M=%0d lane=%0d got=%0d expected=%0d",
                           tile_label(),m,lane,out_rd_data,expected_lane);
                if (valid_m(current_tile,m)) begin
                    idx = output_idx(current_tile,m,lane);
                    if (seen[idx]) $fatal(1,"%s duplicate HWC index %0d",tile_label(),idx);
                    seen[idx] = 1;
                    if (CAPTURE_HWC) conv1_hwc[idx] = out_rd_data[7:0];
                    count.core.valid_reads++;
                end else count.core.tail_reads++;
                previous = out_rd_data;
                previous_valid = 1;
            end
        end
        @(negedge clk); out_rd_en = 0;
        @(posedge clk); #2;
        if (out_rd_valid !== 1'b0 || out_rd_lane_valid !== 1'b0)
            $fatal(1,"%s stale read response",tile_label());
    endtask

    task automatic run_tile(input int id, y, x, channel_base);
        int valid_lanes;
        time elapsed;
        @(negedge clk);
        active = 1;
        current_tile.y = y;
        current_tile.x = x;
        current_tile.channel_base = channel_base;
        count = '0;
        sums = 0; posts = 0; act_writes = 0; wgt_writes = 0; reqs = 0; feeds = 0; prev_req = 0;
        for (int lane = 0; lane < LANES; lane++) begin
            channel_bias[lane*32+:32] = biases[current_tile.channel_base+lane];
            channel_multiplier[lane*32+:32] = multipliers[current_tile.channel_base+lane];
        end
        for (int m = 0; m < POSITIONS; m++) begin
            cfg_valid_positions[m] = valid_m(current_tile,m);
            @(negedge clk); skip_wr_en = 1; skip_wr_addr = 4'(m);
        end
        valid_lanes = $countones(cfg_valid_positions)*LANES;
        @(negedge clk); skip_wr_en = 0;
        @(negedge clk); start = 1;
        @(negedge clk); start = 0;
        // The running Tile must keep the bitmap sampled when start was accepted.
        cfg_valid_positions = '1;

        for (int row = 0; row < TILE; row++)
            for (int ct = 0; ct < CHUNKS; ct++)
                for (int slot = 0; slot < TILE; slot++) load_segment(row*TILE+slot,ct);
        @(posedge done); elapsed = $time - accepted;
        if (elapsed == 0 || elapsed % CLOCK_PERIOD != 0)
            $fatal(1,"%s invalid start-to-done interval %0t",tile_label(),elapsed);
        count.core.cycles = int'(elapsed/CLOCK_PERIOD);
        read_tile();
        if (id == 0) first_start_edge = accepted;
        if ((accepted-first_start_edge)%CLOCK_PERIOD != 0 ||
            (last_readback_edge-first_start_edge)%CLOCK_PERIOD != 0)
            $fatal(1,"%s readback timing off clock grid",tile_label());
        count.start_cycle = int'((accepted-first_start_edge)/CLOCK_PERIOD);
        count.last_readback_cycle = int'((last_readback_edge-first_start_edge)/CLOCK_PERIOD);
        if (count.last_readback_cycle <= count.start_cycle + count.core.cycles ||
            (id > 0 && count.start_cycle <= results[id-1].last_readback_cycle))
            $fatal(1,"%s invalid start-to-readback order tile=%0d",tile_label(),id);

        if (count.core.starts != 1 || count.core.dones != 1 || count.acks != SEGMENTS ||
            count.act_loads != LOADS || count.core.weight_loads != LOADS || count.empty_acks != SEGMENTS-LOADS ||
            count.core.activation_writes8 != LOADS*WINDOW_BYTES || count.core.weight_writes64 != LOADS*K ||
            count.reqs != SEGMENTS*PAIRS || count.core.pair_feeds != SEGMENTS*PAIRS ||
            count.core.prefixes_checked != (CHUNKS-1)*POSITIONS*LANES || count.core.final_acc_checked != POSITIONS*LANES ||
            count.core.valid_reads != valid_lanes || count.core.tail_reads != POSITIONS*LANES-valid_lanes ||
            ((count.masked_nonzero_bytes == 0) != (count.core.tail_reads == 0)))
            $fatal(1,"%s incomplete coverage mask_bytes=%0d valid=%0d tail=%0d acks=%0d act=%0d wgt=%0d req=%0d feed=%0d",
                   tile_label(),count.masked_nonzero_bytes,count.core.valid_reads,count.core.tail_reads,count.acks,
                   count.core.activation_writes8,count.core.weight_writes64,count.reqs,count.core.pair_feeds);
        results[id] = count;
        completed_tiles++;
        if (TILE_COUNT == TILES)
            $display("%s tile=%0d start_to_done=%0d valid=%0d tail=%0d masked_nonzero_bytes=%0d",
                     tile_label(),id,count.core.cycles,count.core.valid_reads,count.core.tail_reads,count.masked_nonzero_bytes);
        @(negedge clk); active = 0;
    endtask

    task automatic run_suite;
        tile_t tile_info;
        for (int id = 0; id < TILES; id++) begin
            tile_info = tile_at(id);
            run_tile(id,tile_info.y,tile_info.x,tile_info.channel_base);
        end
    endtask

    task automatic check_seen(input bit all_channels = 0);
        bit selected;
        for (int idx = 0; idx < PLANE; idx++) begin
            selected = all_channels || idx%CHANNELS < LANES || idx%CHANNELS >= CHANNELS-LANES;
            if (seen[idx] != selected) $fatal(1,"P8-E HWC coverage mismatch at index %0d",idx);
        end
    endtask
endmodule


module tb_fpga_system_top_p8e_layer4_1_conv1_8tiles;
    import p8d_layer41_conv1_8tiles_fixture::*;

    logic clk = 0, rst_n = 0;
    always #(CLOCK_PERIOD/2) clk = ~clk;
    p8d_layer41_conv1_8tiles_case #(.REUSE4(1)) reuse4 (.clk(clk), .rst_n(rst_n));
    p8e_layer41_conv1_window_case window_reuse4 (.clk(clk), .rst_n(rst_n));

    initial begin : compare_schedules
        string dir;
        int csv, b_cycles, c_cycles, b_act, c_act, c_wgt, c_feeds, saved;
        int valid_reads, tail_reads, prefixes, final_acc, masked_nonzero, c_acks;
        int unsigned checked_baseline_cycles;
        tile_t tile_info;
        tile_stats_t b, c;
        if (!$value$plusargs("P7H_LAYER41_DATA_DIR=%s", dir)) dir = "reference/p7h_layer4_1";
        load_vectors(dir);

        repeat (4) @(negedge clk);
        rst_n = 1;
        fork
            reuse4.run_suite();
            window_reuse4.run_suite();
        join
        reuse4.check_suite(checked_baseline_cycles);
        window_reuse4.check_seen();

        b_cycles = 0; c_cycles = 0; b_act = 0; c_act = 0; c_wgt = 0; c_feeds = 0;
        valid_reads = 0; tail_reads = 0; prefixes = 0; final_acc = 0; masked_nonzero = 0; c_acks = 0;
        csv = $fopen("p8e_layer41_conv1_8tiles.csv","w");
        if (!csv) $fatal(1,"P8-E cannot create p8e_layer41_conv1_8tiles.csv");
        $fdisplay(csv,"tile,origin_y,origin_x,channel_base,p8d_cycles,p8e_cycles,cycles_saved,p8d_activation_writes8,p8e_activation_writes8,p8e_weight_writes64,p8e_pair_FEED,p8e_load_cycles,p8e_acks,p8e_empty_acks,p8e_masked_nonzero8,valid_reads,tail_reads,prefix_int32,final_int32");
        for (int id = 0; id < TILES; id++) begin
            tile_info = tile_at(id);
            b = reuse4.results[id];
            c = window_reuse4.results[id].core;
            saved = int'(b.cycles)-int'(c.cycles);
            if (b.cycles != 131425 || b.weight_writes64 != c.weight_writes64 || b.pair_feeds != c.pair_feeds ||
                b.valid_reads != c.valid_reads || b.tail_reads != c.tail_reads ||
                saved != int'(b.activation_writes8)-int'(c.activation_writes8))
                $fatal(1,"P8-D/P8-E mismatch tile=%0d baseline=%0d candidate=%0d saved=%0d write_delta=%0d",
                       id,b.cycles,c.cycles,saved,int'(b.activation_writes8)-int'(c.activation_writes8));
            $fdisplay(csv,"%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                      id,tile_info.y,tile_info.x,tile_info.channel_base,b.cycles,c.cycles,saved,b.activation_writes8,
                      c.activation_writes8,c.weight_writes64,c.pair_feeds,window_reuse4.results[id].load_cycles,
                      window_reuse4.results[id].acks,window_reuse4.results[id].empty_acks,
                      window_reuse4.results[id].masked_nonzero_bytes,c.valid_reads,c.tail_reads,
                      c.prefixes_checked,c.final_acc_checked);
            b_cycles += int'(b.cycles); c_cycles += int'(c.cycles);
            b_act += int'(b.activation_writes8); c_act += int'(c.activation_writes8);
            c_wgt += int'(c.weight_writes64); c_feeds += int'(c.pair_feeds);
            valid_reads += int'(c.valid_reads); tail_reads += int'(c.tail_reads);
            prefixes += int'(c.prefixes_checked); final_acc += int'(c.final_acc_checked);
            masked_nonzero += int'(window_reuse4.results[id].masked_nonzero_bytes);
            c_acks += int'(window_reuse4.results[id].acks);
        end
        $fclose(csv);
        if (b_cycles != checked_baseline_cycles || valid_reads != VALID_READS ||
            tail_reads != TILES*POSITIONS*LANES-VALID_READS || c_acks != TILES*SEGMENTS)
            $fatal(1,"P8-E totals mismatch valid=%0d tail=%0d acks=%0d",valid_reads,tail_reads,c_acks);
        $display("TOTAL P8-E tiles=%0d acks=%0d valid_INT8=%0d tail_reads=%0d prefix_INT32=%0d final_INT32=%0d masked_nonzero8=%0d weight_writes64=%0d pair_FEED=%0d",
                 TILES,c_acks,valid_reads,tail_reads,prefixes,final_acc,masked_nonzero,c_wgt,c_feeds);
        $display("PERF P8-D/P8-E 8 tiles p8d_cycles=%0d p8e_cycles=%0d saved=%0d reduction_pct=%0.4f activation_writes8=%0d->%0d",
                 b_cycles,c_cycles,b_cycles-c_cycles,100.0*(b_cycles-c_cycles)/b_cycles,b_act,c_act);
        $display("PASS: P8-D/P8-E layer4.1.conv1 8-tile comparison, report=p8e_layer41_conv1_8tiles.csv");
        $finish;
    end
endmodule
