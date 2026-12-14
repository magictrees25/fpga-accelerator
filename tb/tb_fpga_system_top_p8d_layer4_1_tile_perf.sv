`timescale 1ns / 1ps

// Independent P7-H fixtures for isolated top-left tiles, OC 0..7.
// Conv2 needs a 512-channel halo. Use the full reference conv1 output plane
// as its input. Its identity shortcut always comes from the block input.
package p8d_layer41_fixture;
    localparam time CLOCK_PERIOD=10; // ns
    localparam int SIDE=7, CHANNELS=512, TILE=4, LANES=8, CHUNK_C=64;
    localparam int POSITIONS=TILE*TILE, CHUNKS=CHANNELS/CHUNK_C, K=9*CHUNK_C;
    localparam int PLANE=SIDE*SIDE*CHANNELS, WEIGHTS=9*CHANNELS*CHANNELS;
    localparam int SEGMENTS=POSITIONS*CHUNKS;

    logic signed [7:0] input_q[0:PLANE-1], weights[0:2*WEIGHTS-1];
    logic signed [31:0] biases[0:2*CHANNELS-1], multipliers[0:2*CHANNELS-1];
    logic signed [31:0] prefixes[0:2*(CHUNKS-1)*PLANE-1];
    logic signed [31:0] accum[0:2*PLANE-1], golden[0:2*PLANE-1];

    typedef struct packed {
        int unsigned weight_loads, weight_writes64, activation_writes8, pair_feeds;
        int unsigned start_to_done, prefixes_checked, final_acc_checked, sync_reads;
    } tile_stats_t;

    function automatic string fixture_file(input string dir, name);
        string path;
        int fd;
        path = {dir, "/", name, ".mem"};
        fd = $fopen(path, "r");
        if (!fd) $fatal(1, "P8-D cannot open %s", path);
        $fclose(fd);
        return path;
    endfunction

    task automatic load_vectors(input string dir);
        $readmemh(fixture_file(dir,"input"),       input_q);
        $readmemh(fixture_file(dir,"weights"),     weights);
        $readmemh(fixture_file(dir,"biases"),      biases);
        $readmemh(fixture_file(dir,"multipliers"), multipliers);
        $readmemh(fixture_file(dir,"prefix"),      prefixes);
        $readmemh(fixture_file(dir,"acc"),         accum);
        $readmemh(fixture_file(dir,"output"),      golden);
    endtask

    function automatic int output_idx(input int m, lane);
        return ((m/TILE)*SIDE + m%TILE)*CHANNELS + lane;
    endfunction

    function automatic logic [7:0] activation(input int layer, m, ct, k);
        int y, x, idx;
        y = m/TILE + k/(3*CHUNK_C) - 1;
        x = m%TILE + (k/CHUNK_C)%3 - 1;
        if (y < 0 || x < 0 || y >= SIDE || x >= SIDE) return 8'd0;
        idx = (y*SIDE+x)*CHANNELS + ct*CHUNK_C + k%CHUNK_C;
        return layer == 0 ? input_q[idx] : golden[idx][7:0];
    endfunction

    function automatic logic [63:0] weight_word(input int layer, ct, k);
        int base;
        base = layer*WEIGHTS + ((k/CHUNK_C)*CHANNELS + ct*CHUNK_C + k%CHUNK_C)*CHANNELS;
        for (int lane=0; lane<LANES; lane++)
            weight_word[lane*8 +: 8] = weights[base+lane];
    endfunction

    function automatic logic signed [31:0] expected_sum(input int layer, m, ct, lane);
        if (ct == CHUNKS-1) return accum[layer*PLANE+output_idx(m,lane)];
        return prefixes[(layer*(CHUNKS-1)+ct)*PLANE+output_idx(m,lane)];
    endfunction
endpackage


module p8d_layer41_tile_case #(
    parameter bit PIPELINED_POST=0, REUSE4=0
) (input logic clk);
    import p8d_layer41_fixture::*;

    logic rst_n=0, start=0, load_done=0;
    logic [1:0] cfg_mode=2'd2;  // P7-H uses 3x3/s1 mode for BOTH convolutions.
    logic [255:0] channel_bias, channel_multiplier, skip_wr_data;
    logic fmap_wr_en=0, weight_wr_en=0, skip_wr_en=0, out_rd_en=0;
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
        assign sum_data = dut.next_sum;  // Data written to the position's partial_sum entry.
    end else begin : g_tile
        fpga_system_top_p7g_layer4_0_tile #(.PIPELINED_POST(PIPELINED_POST)) dut (.*);
        assign load_weight_req = load_req;  // P7-H loads weights on every request.
        assign sum_valid = dut.k_done;
        assign sum_data = dut.k_result_packed;
    end
    wire [1:0] act_banks = g_tile.dut.u_activation.bank_wr_en;
    wire [1:0] wgt_banks = g_tile.dut.u_weight.bank_wr_en;
    wire feed_valid = g_tile.dut.feed_valid;

    tile_stats_t stats;
    int layer, sums, acks, starts, dones;
    time deadline;

    always @(posedge clk) begin : observe
        int m, ct;
        logic signed [31:0] want;
        if (!rst_n) begin
            stats = '0;
            sums = 0; acks = 0; starts = 0; dones = 0;
        end else begin
            if ($time >= deadline)
                $fatal(1,"P8-D timeout conv%0d reuse=%0b M=%0d C=%0d acks=%0d", layer+1,REUSE4,load_m_addr,load_c_tile,acks);
            if ($isunknown({load_req,load_weight_req,busy,done,feed_valid,sum_valid}) || any_overflow !== 1'b0)
                $fatal(1,"P8-D invalid control or overflow");
            if (start) begin
                if (busy || done || starts != 0) $fatal(1,"P8-D illegal start");
                starts++;
            end
            if (done) begin
                if (starts != 1 || dones != 0 || sums != SEGMENTS) $fatal(1,"P8-D early/duplicate done");
                dones++;
            end

            // Count the enables that reach the physical RAM banks (one bank per write).
            if (act_banks !== (fmap_wr_en ? (2'b01 << fmap_wr_addr[0]) : 2'b00) ||
                wgt_banks !== (weight_wr_en ? (2'b01 << weight_wr_addr[0]) : 2'b00))
                $fatal(1,"P8-D BRAM/host write mismatch");
            if (|act_banks) stats.activation_writes8++;
            if (|wgt_banks) stats.weight_writes64++;
            if (feed_valid) stats.pair_feeds++;
            if (load_done) begin
                if (!load_req || fmap_wr_en || weight_wr_en) $fatal(1,"P8-D bad load ack");
                acks++;
                if (load_weight_req) stats.weight_loads++;
            end
            if (sum_valid) begin
                m  = REUSE4 ? (sums/(TILE*CHUNKS))*TILE + sums%TILE : sums/CHUNKS;
                ct = REUSE4 ? (sums/TILE)%CHUNKS : sums%CHUNKS;
                if (sums >= SEGMENTS || load_m_addr !== 4'(m) || load_c_tile !== 3'(ct))
                    $fatal(1,"P8-D wrong partial-sum destination conv%0d M=%0d C=%0d",layer+1,m,ct);
                for (int lane=0; lane<LANES; lane++) begin
                    want = expected_sum(layer,m,ct,lane);
                    if ($isunknown(want) || sum_data[lane*32 +: 32] !== want)
                        $fatal(1,"P8-D INT32 conv%0d M=%0d C=%0d lane=%0d got=%0d expected=%0d",
                               layer+1,m,ct,lane,$signed(sum_data[lane*32 +: 32]),want);
                end
                if (ct == CHUNKS-1) stats.final_acc_checked += LANES;
                else stats.prefixes_checked += LANES;
                sums++;
            end
        end
    end

    task automatic load_segment(input int m, ct);
        // Match the P7-H/P8-C falling-edge host timing, including inter-phase gaps.
        while (load_req !== 1'b1) begin @(posedge clk); #2; end
        if (load_m_addr !== 4'(m) || load_c_tile !== 3'(ct) || load_weight_req !== (!REUSE4 || m%TILE == 0))
            $fatal(1,"P8-D load request conv%0d M=%0d C=%0d",layer+1,m,ct);
        for (int k=0; k<K; k++) begin
            @(negedge clk); fmap_wr_en=1; fmap_wr_addr=16'(k);
            fmap_wr_data=activation(layer,m,ct,k);
        end
        @(negedge clk); fmap_wr_en=0;
        if (load_weight_req) begin
            for (int k=0; k<K; k++) begin
                @(negedge clk); weight_wr_en=1; weight_wr_addr=16'(k);
                weight_wr_data=weight_word(layer,ct,k);
            end
        end
        @(negedge clk); weight_wr_en=0; load_done=1;
        @(negedge clk); load_done=0;
        if (load_req !== 1'b0) $fatal(1,"P8-D unconsumed ack");
    endtask

    task automatic run_tile(input int which_layer, output tile_stats_t result);
        time accepted, elapsed;
        int read_count, weight_loads_expected;
        logic signed [31:0] want, previous;
        layer = which_layer;
        repeat (4) @(negedge clk);
        deadline = $time + 250_000 * CLOCK_PERIOD;
        rst_n=1;
        for (int lane=0; lane<LANES; lane++) begin
            channel_bias[lane*32 +: 32] = biases[layer*CHANNELS+lane];
            channel_multiplier[lane*32 +: 32] = multipliers[layer*CHANNELS+lane];
        end
        for (int m=0; m<POSITIONS; m++) begin
            @(negedge clk); skip_wr_en=1; skip_wr_addr=4'(m);
            for (int lane=0; lane<LANES; lane++)
                skip_wr_data[lane*32 +: 32] = layer == 0 ? 32'sd0 : int'($signed(input_q[output_idx(m,lane)]));
        end
        @(negedge clk); skip_wr_en=0;
        @(negedge clk); start=1;
        @(posedge clk); accepted=$time;
        @(negedge clk); start=0;

        if (REUSE4) begin
            for (int row=0; row<TILE; row++)
                for (int ct=0; ct<CHUNKS; ct++)
                    for (int slot=0; slot<TILE; slot++) load_segment(row*TILE+slot,ct);
        end else begin
            for (int m=0; m<POSITIONS; m++)
                for (int ct=0; ct<CHUNKS; ct++) load_segment(m,ct);
        end
        @(posedge done); elapsed=$time-accepted;  // Includes host traffic, before readback.
        if (elapsed == 0 || elapsed % CLOCK_PERIOD != 0) $fatal(1,"P8-D done off clock grid");

        read_count=0;
        previous='0;
        for (int m=0; m<POSITIONS; m++) begin
            for (int lane=0; lane<LANES; lane++) begin
                @(negedge clk); out_rd_en=1; out_rd_addr=16'(m); out_rd_lane_sel=3'(lane);
                #1;
                if (out_rd_valid !== (read_count!=0) || out_rd_lane_valid !== (read_count!=0) ||
                    (read_count!=0 && out_rd_data !== previous))
                    $fatal(1,"P8-D asynchronous read response M=%0d lane=%0d",m,lane);
                @(posedge clk); #2;
                want=golden[layer*PLANE+output_idx(m,lane)];
                if ($isunknown(want) || out_rd_valid !== 1'b1 || out_rd_lane_valid !== 1'b1 || out_rd_data !== want)
                    $fatal(1,"P8-D readback conv%0d M=%0d lane=%0d got=%0d expected=%0d",layer+1,m,lane,out_rd_data,want);
                previous=out_rd_data;
                read_count++;
            end
        end
        @(negedge clk); out_rd_en=0;
        @(posedge clk); #2;
        if (out_rd_valid !== 1'b0 || out_rd_lane_valid !== 1'b0) $fatal(1,"P8-D stale read response");
        weight_loads_expected = REUSE4 ? SEGMENTS/TILE : SEGMENTS;
        if (starts!=1 || dones!=1 || sums!=SEGMENTS || acks!=SEGMENTS ||
            stats.weight_loads!=weight_loads_expected || stats.weight_writes64!=weight_loads_expected*K ||
            stats.activation_writes8!=SEGMENTS*K || stats.pair_feeds!=SEGMENTS*K/2 ||
            stats.prefixes_checked!=(CHUNKS-1)*POSITIONS*LANES || stats.final_acc_checked!=POSITIONS*LANES ||
            read_count!=POSITIONS*LANES)
            $fatal(1,"P8-D coverage conv%0d reuse=%0b loads=%0d writes=%0d acts=%0d feeds=%0d",
                   layer+1,REUSE4,stats.weight_loads,stats.weight_writes64,stats.activation_writes8,stats.pair_feeds);
        result=stats;
        result.start_to_done=int'(elapsed/CLOCK_PERIOD);
        result.sync_reads=read_count;
        @(negedge clk); rst_n=0;
    endtask
endmodule


module tb_fpga_system_top_p8d_layer4_1_tile_perf;
    import p8d_layer41_fixture::*;
    logic clk=0;
    always #(CLOCK_PERIOD/2) clk=~clk;

    p8d_layer41_tile_case p7h (.clk(clk));
    p8d_layer41_tile_case #(.PIPELINED_POST(1)) matched_baseline (.clk(clk));
    p8d_layer41_tile_case #(.PIPELINED_POST(1),.REUSE4(1)) reuse4 (.clk(clk));

    int csv;
    task automatic report(input string variant, input int layer, post, input tile_stats_t s);
        $display("PERF P8-D %s conv%0d post=%0d start_to_done=%0d weight_loads=%0d weight_writes64=%0d activation_writes8=%0d pair_FEED=%0d",
                 variant,layer+1,post,s.start_to_done,s.weight_loads,s.weight_writes64,s.activation_writes8,s.pair_feeds);
        $fdisplay(csv,"%s,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",variant,layer+1,post,s.start_to_done,
                  s.weight_loads,s.weight_writes64,s.activation_writes8,s.pair_feeds,s.prefixes_checked,s.final_acc_checked,s.sync_reads);
    endtask

    initial begin
        string dir;
        tile_stats_t conv1, conv2, baseline, shared4;
        int chosen, saved;
        if (!$value$plusargs("P7H_LAYER41_DATA_DIR=%s",dir)) dir="reference/p7h_layer4_1";
        load_vectors(dir);
        csv=$fopen("p8d_layer41_tile_perf.csv","w");
        if (!csv) $fatal(1,"P8-D cannot create performance CSV");
        $fdisplay(csv,"variant,conv,pipelined_post,start_to_done,weight_loads,weight_writes64,activation_writes8,pair_FEED,prefix_int32,final_int32,sync_int8_reads");
        p7h.run_tile(0,conv1); report("p7h",0,0,conv1);
        p7h.run_tile(1,conv2); report("p7h",1,0,conv2);
        // Both layers use the same kernel shape. Each of the four positions uses
        // the same weight batch, so compare writes directly; ties go to conv1.
        chosen=(conv2.weight_writes64 > conv1.weight_writes64) ? 1 : 0;
        $display("SELECT P8-D conv%0d by measured weight_writes64 (tie: conv1)",chosen+1);
        matched_baseline.run_tile(chosen,baseline); report("position",chosen,1,baseline);
        reuse4.run_tile(chosen,shared4); report("reuse4",chosen,1,shared4);
        $fclose(csv);
        saved=int'(baseline.start_to_done)-int'(shared4.start_to_done);
        $display("PERF P8-D matched conv%0d post=1 cycles_saved=%0d reduction_pct=%0.4f report=p8d_layer41_tile_perf.csv",
                 chosen+1,saved,100.0*saved/baseline.start_to_done);
        $display("PASS: P8-D layer4.1 tile comparison: 4 runs, 896 prefixes + 128 final INT32 + 128 sync INT8 reads per run");
        $finish;
    end
endmodule
