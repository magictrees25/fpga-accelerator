`timescale 1ns / 1ps

// Top-left layer4.0.conv2 tile, output channels 0..7. Projection, conv1
// and conv2 references occupy consecutive HWC planes in output.mem.
module tb_fpga_system_top_p8c_layer4_0_conv2_reuse4;
    localparam int SIDE = 7, CHANNELS = 512, PLANE = SIDE*SIDE*CHANNELS;
    localparam int TILE = 4, POSITIONS = TILE*TILE, SLOTS = 4, LANES = 8;
    localparam int CHUNKS = 8, CHUNK_C = 64, K = 3*3*CHUNK_C;
    localparam int SEGMENTS = POSITIONS*CHUNKS, P8B_CYCLES = 186_721;
    localparam time CLOCK_PERIOD = 10ns;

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
    logic signed [31:0] biases [0:3*CHANNELS-1], multipliers [0:3*CHANNELS-1];
    logic signed [31:0] prefixes [0:13*PLANE-1], accum [0:3*PLANE-1], outputs [0:3*PLANE-1];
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
    endtask

    function automatic int output_index(input int m, lane);
        return ((m/TILE)*SIDE + m%TILE)*CHANNELS + lane;
    endfunction

    function automatic int source_index(input int m, ct, k);
        int y, x;
        y = m/TILE + k/(3*CHUNK_C) - 1;
        x = m%TILE + (k/CHUNK_C)%3 - 1;
        if (y < 0 || x < 0 || y >= SIDE || x >= SIDE) return -1;
        return (y*SIDE + x)*CHANNELS + ct*CHUNK_C + k%CHUNK_C;
    endfunction

    function automatic logic [7:0] activation(input int idx);
        if (idx < 0) return 8'd0;
        return outputs[PLANE + idx][7:0];  // conv1 ReLU output
    endfunction

    function automatic logic [63:0] weight_word(input int ct, k);
        int base;
        base = ((k/CHUNK_C)*CHANNELS + ct*CHUNK_C + k%CHUNK_C)*CHANNELS;
        for (int lane = 0; lane < LANES; lane++)
            weight_word[lane*8 +: 8] = weights[base + lane];
    endfunction

    function automatic logic signed [31:0] reference_sum(input int m, ct, lane);
        int idx;
        idx = output_index(m, lane);
        if (ct == CHUNKS-1) return accum[2*PLANE + idx];
        // Three projection prefixes and three conv1 prefixes precede conv2.
        return prefixes[(6+ct)*PLANE + idx];
    endfunction

    int segments = 0, acks = 0, clears = 0, weight_loads = 0;
    int seg_acts = 0, seg_weights = 0, seg_feeds = 0;
    int act_writes = 0, weight_writes = 0, pair_feeds = 0, pad_bytes = 0;
    int prefix_checks = 0, acc_checks = 0, raw_positions = 0, post_positions = 0, reads = 0;
    int starts = 0, dones = 0;
    bit check_saved;
    int saved_m, saved_ct;

    always @(posedge clk) if (rst_n) begin : monitor
        int m, ct, k, idx;
        logic signed [31:0] want, previous;
        // Independent schedule: group -> chunk -> position within the group.
        m = (segments/(SLOTS*CHUNKS))*SLOTS + segments%SLOTS;
        ct = (segments/SLOTS)%CHUNKS;
        if ($isunknown({busy, done, load_req, load_weight_req, dut.feed_valid, dut.sum_wr_en}) ||
            any_overflow !== 1'b0)
            $fatal(1, "reuse4 invalid status at segment %0d", segments);
        if (start) begin
            if (busy || done || starts != 0) $fatal(1, "reuse4 unexpected start");
            starts++;
        end
        if (done) begin
            if (busy || dones != 0 || segments != SEGMENTS || post_positions != POSITIONS)
                $fatal(1, "reuse4 early or duplicate done");
            dones++;
        end
        if (load_req || dut.clear_pipe || dut.feed_valid || dut.sum_wr_en)
            if (m >= POSITIONS || load_m_addr !== 4'(m) || load_c_tile !== 3'(ct))
                $fatal(1, "reuse4 schedule mismatch at segment %0d, want M=%0d C=%0d", segments, m, ct);
        if (load_weight_req !== (load_req && m%SLOTS == 0))
            $fatal(1, "reuse4 wrong weight request M=%0d C=%0d", m, ct);

        // Count the enables that clock the physical banks, including one write
        // for each 64-bit weight word. Check the host-to-bank mapping as well.
        if (dut.u_activation.bank_wr_en !== (fmap_wr_en ? (2'b01 << fmap_wr_addr[0]) : 2'b00) ||
            dut.u_weight.bank_wr_en !== (weight_wr_en ? (2'b01 << weight_wr_addr[0]) : 2'b00))
            $fatal(1, "reuse4 host/bank write mismatch M=%0d C=%0d", m, ct);
        if (|dut.u_activation.bank_wr_en) begin
            if (!load_req || seg_acts >= K || fmap_wr_addr !== 16'(seg_acts))
                $fatal(1, "reuse4 bad activation write M=%0d C=%0d K=%0d", m, ct, seg_acts);
            seg_acts++;
            act_writes++;
        end
        if (|dut.u_weight.bank_wr_en) begin
            if (!load_weight_req || seg_acts != K || seg_weights >= K || weight_wr_addr !== 16'(seg_weights))
                $fatal(1, "reuse4 bad weight write M=%0d C=%0d K=%0d", m, ct, seg_weights);
            seg_weights++;
            weight_writes++;
        end
        if (load_done) begin
            if (!load_req || acks != segments || seg_acts != K || seg_weights != (m%SLOTS == 0 ? K : 0))
                $fatal(1, "reuse4 incomplete or duplicate load M=%0d C=%0d", m, ct);
            if (load_weight_req) weight_loads++;
            seg_acts = 0;
            seg_weights = 0;
            acks++;
        end
        if (dut.clear_pipe) begin
            if (dut.clear_acc !== 1'b1 || acks != segments+1 || clears != segments)
                $fatal(1, "reuse4 PE clear missing or out of order M=%0d C=%0d", m, ct);
            clears++;
        end
        if (dut.feed_valid) begin
            k = 2*seg_feeds;
            if (seg_feeds >= K/2 || dut.k_base !== 16'(k) || dut.act_valid !== 1'b1 ||
                dut.wgt_rsp_valid !== 2'b11 || $isunknown({dut.act_pair_packed, dut.wgt_pair_packed}))
                $fatal(1, "reuse4 invalid pair M=%0d C=%0d K=%0d", m, ct, k);
            for (int p = 0; p < 2; p++) begin
                idx = source_index(m, ct, k+p);
                if (dut.act_pair_packed[p*8 +: 8] !== activation(idx) ||
                    dut.wgt_pair_packed[p*64 +: 64] !== weight_word(ct, k+p))
                    $fatal(1, "reuse4 FEED data mismatch M=%0d C=%0d K=%0d", m, ct, k+p);
                if (idx < 0) pad_bytes++;
            end
            seg_feeds++;
            pair_feeds++;
        end

        // Check the actual slot contents one edge AFTER its write (NBA).
        if (check_saved) begin
            for (int lane = 0; lane < LANES; lane++) begin
                want = reference_sum(saved_m, saved_ct, lane);
                if ($isunknown(want) || $signed(dut.partial_sum[saved_m%SLOTS][lane*32 +: 32]) !== want)
                    $fatal(1, "reuse4 saved sum M=%0d C=%0d lane=%0d got=%0d want=%0d",
                           saved_m, saved_ct, lane, $signed(dut.partial_sum[saved_m%SLOTS][lane*32 +: 32]), want);
            end
            if (saved_ct == CHUNKS-1) acc_checks += LANES;
            else prefix_checks += LANES;
        end
        check_saved = dut.sum_wr_en;
        if (dut.sum_wr_en) begin
            if (seg_feeds != K/2 || clears != segments+1 || acks != segments+1)
                $fatal(1, "reuse4 incomplete dot product M=%0d C=%0d", m, ct);
            for (int lane = 0; lane < LANES; lane++) begin
                previous = (ct == 0) ? 32'sd0 : reference_sum(m, ct-1, lane);
                if (ct != 0 && $signed(dut.selected_sum[lane*32 +: 32]) !== previous)
                    $fatal(1, "reuse4 wrong position history M=%0d C=%0d lane=%0d", m, ct, lane);
                if ($signed(dut.chunk_result[lane*32 +: 32]) !== reference_sum(m, ct, lane) - previous)
                    $fatal(1, "reuse4 PE chunk contains another sum M=%0d C=%0d lane=%0d", m, ct, lane);
            end
            saved_m = m;
            saved_ct = ct;
            seg_feeds = 0;
            segments++;
        end
        if (dut.raw_valid) begin
            if (raw_positions >= POSITIONS || dut.m_idx !== 4'(raw_positions) || raw_positions != post_positions ||
                segments != (raw_positions/SLOTS + 1)*SLOTS*CHUNKS)
                $fatal(1, "reuse4 premature or duplicate post input M=%0d", raw_positions);
            for (int lane = 0; lane < LANES; lane++) begin
                idx = output_index(raw_positions, lane);
                if ($signed(dut.selected_sum[lane*32 +: 32]) !== reference_sum(raw_positions, CHUNKS-1, lane) ||
                    $isunknown(outputs[idx]) || $signed(dut.skip_mem[raw_positions][lane*32 +: 32]) !== outputs[idx])
                    $fatal(1, "reuse4 post input or signed skip mismatch M=%0d lane=%0d", raw_positions, lane);
            end
            raw_positions++;
        end
        if (dut.u_output.wr_en) begin
            if (post_positions >= POSITIONS || raw_positions != post_positions+1 || dut.post_valid !== 8'hff ||
                dut.u_output.wr_addr !== 16'(post_positions) || dut.u_output.wr_mask !== 8'hff)
                $fatal(1, "reuse4 bad output write M=%0d", post_positions);
            for (int lane = 0; lane < LANES; lane++) begin
                want = outputs[2*PLANE + output_index(post_positions, lane)];
                if ($isunknown(want) || want < 0 || want > 127 || $signed(dut.u_output.wr_data[lane*32 +: 32]) !== want)
                    $fatal(1, "reuse4 INT8 mismatch M=%0d lane=%0d got=%0d want=%0d", post_positions, lane,
                           $signed(dut.u_output.wr_data[lane*32 +: 32]), want);
            end
            post_positions++;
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
        logic signed [31:0] last_data, want;
        for (int m = 0; m < POSITIONS; m++) begin
            for (int lane = 0; lane < LANES; lane++) begin
                @(negedge clk);
                out_rd_en = 1;
                out_rd_addr = 16'(m);
                out_rd_lane_sel = 3'(lane);
                #1;
                if (out_rd_valid !== (reads != 0) || out_rd_lane_valid !== (reads != 0) ||
                    (reads != 0 && out_rd_data !== last_data))
                    $fatal(1, "reuse4 read response changed before rising edge M=%0d lane=%0d", m, lane);
                @(posedge clk); #2;
                want = outputs[2*PLANE + output_index(m, lane)];
                if (out_rd_valid !== 1'b1 || out_rd_lane_valid !== 1'b1 || out_rd_data !== want)
                    $fatal(1, "reuse4 sync read M=%0d lane=%0d got=%0d want=%0d", m, lane, out_rd_data, want);
                last_data = out_rd_data;
                reads++;
            end
        end
        @(negedge clk); out_rd_en = 0;
        @(posedge clk); #2;
        if (out_rd_valid !== 1'b0 || out_rd_lane_valid !== 1'b0) $fatal(1, "reuse4 stale read valid");
    endtask

    initial begin : stimulus
        time accepted_start;
        int tile_cycles;
        rst_n = 0; start = 0; load_done = 0;
        fmap_wr_en = 0; weight_wr_en = 0; skip_wr_en = 0; out_rd_en = 0;
        fmap_wr_addr = 0; weight_wr_addr = 0; skip_wr_addr = 0; out_rd_addr = 0; out_rd_lane_sel = 0;
        fmap_wr_data = 0; weight_wr_data = 0; skip_wr_data = 0;
        load_vectors();
        for (int lane = 0; lane < LANES; lane++) begin
            channel_bias[lane*32 +: 32] = biases[2*CHANNELS + lane];
            channel_multiplier[lane*32 +: 32] = multipliers[2*CHANNELS + lane];
        end
        if ($isunknown({channel_bias, channel_multiplier})) $fatal(1, "reuse4 missing conv2 parameters");
        repeat (4) @(negedge clk);
        rst_n = 1;
        for (int m = 0; m < POSITIONS; m++) begin
            @(negedge clk); skip_wr_en = 1; skip_wr_addr = 4'(m);
            for (int lane = 0; lane < LANES; lane++)
                skip_wr_data[lane*32 +: 32] = outputs[output_index(m, lane)];  // signed projection
        end
        @(negedge clk); skip_wr_en = 0;
        @(negedge clk); start = 1;
        @(posedge clk); accepted_start = $time;
        @(negedge clk); start = 0; channel_bias = 'x; channel_multiplier = 'x;

        for (int group_i = 0; group_i < POSITIONS/SLOTS; group_i++)
            for (int ct = 0; ct < CHUNKS; ct++)
                for (int slot = 0; slot < SLOTS; slot++)
                    load_segment(group_i*SLOTS + slot, ct);

        // Match the P8 PERF CSV: accepted start clock edge to the rising edge
        // of done, including host loads and excluding skip preload and readback.
        @(posedge done);
        if (($time - accepted_start) % CLOCK_PERIOD != 0) $fatal(1, "reuse4 done off clock grid");
        tile_cycles = int'(($time - accepted_start)/CLOCK_PERIOD);
        read_tile();
        if (starts != 1 || dones != 1 || segments != SEGMENTS || acks != SEGMENTS || clears != SEGMENTS ||
            weight_loads != SEGMENTS/SLOTS || act_writes != SEGMENTS*K || weight_writes != SEGMENTS*K/SLOTS ||
            pair_feeds != SEGMENTS*K/2 || pad_bytes != 23*CHANNELS ||
            prefix_checks != POSITIONS*(CHUNKS-1)*LANES || acc_checks != POSITIONS*LANES ||
            raw_positions != POSITIONS || post_positions != POSITIONS || reads != POSITIONS*LANES)
            $fatal(1, "reuse4 coverage: seg=%0d ack=%0d clear=%0d wload=%0d act=%0d wgt=%0d FEED=%0d pad=%0d prefix=%0d acc=%0d raw=%0d post=%0d read=%0d",
                   segments, acks, clears, weight_loads, act_writes, weight_writes, pair_feeds, pad_bytes,
                   prefix_checks, acc_checks, raw_positions, post_positions, reads);
        $display("PERF reuse4: weight_loads=%0d weight_writes64=%0d activation_writes8=%0d pair_FEED=%0d pad_bytes=%0d",
                 weight_loads, weight_writes, act_writes, pair_feeds, pad_bytes);
        $display("PERF reuse4: start_to_done=%0d baseline_P8B=%0d cycles_saved=%0d", tile_cycles, P8B_CYCLES, P8B_CYCLES-tile_cycles);
        $display("PASS: reuse4 layer4.0.conv2 single tile: prefixes=%0d final_INT32=%0d final_INT8=%0d sync_reads=%0d",
                 prefix_checks, acc_checks, post_positions*LANES, reads);
        $finish;
    end

    initial begin
        repeat (250_000) @(posedge clk);
        $fatal(1, "reuse4 timeout M=%0d C=%0d segments=%0d acks=%0d FEED=%0d post=%0d reads=%0d",
               load_m_addr, load_c_tile, segments, acks, pair_feeds, post_positions, reads);
    end
endmodule
