`timescale 1ns / 1ps

package p8e_layer41_tile_perf;
    typedef struct packed {
        int unsigned start_to_done, load_acks, act_loads, weight_loads, empty_acks;
        int unsigned weight_writes64, activation_writes8, pad_write8;
        int unsigned pair_reqs, pair_feeds, pad_feed8;
        int unsigned prefixes_checked, final_acc_checked, post_values, sync_reads;
        int unsigned load_cycles, start_k_cycles, wait_k_cycles, send_post_cycles, wait_post_cycles;
    } perf_t;
endpackage

module p8e_layer41_tile_case #(
    parameter bit REUSE4 = 0,
    parameter bit ACT_REUSE = 0,
    parameter string VARIANT = "position"
) (input logic clk);
    import p8d_layer41_fixture::*;
    import p8e_layer41_tile_perf::*;

    // One row of four adjacent 3x3 windows spans six input columns.
    localparam int WINDOW_COLS = TILE + 2;
    localparam int WINDOW_BYTES = 3 * WINDOW_COLS * CHUNK_C;
    localparam int PAIRS_PER_SEGMENT = K / 2;
    // A, B and C use this same order for their top-level state encodings.
    localparam logic [2:0] LOAD = 3'd1, START_K = 3'd2, WAIT_K = 3'd3,
                           SEND_POST = 3'd4, WAIT_POST = 3'd5;

    logic rst_n = 0, start = 0, load_done = 0;
    logic [1:0] cfg_mode = 2'd2;  // P7-H's 3x3/s1 mode for layer4.1.conv1.
    logic [255:0] channel_bias, channel_multiplier, skip_wr_data;
    logic fmap_wr_en = 0, weight_wr_en = 0, skip_wr_en = 0, out_rd_en = 0;
    logic [15:0] fmap_wr_addr, weight_wr_addr, out_rd_addr;
    logic [3:0] skip_wr_addr;
    logic [2:0] out_rd_lane_sel;
    logic [7:0] fmap_wr_data;
    logic [63:0] weight_wr_data;
    wire load_req, load_act_req, load_weight_req, busy, done, any_overflow;
    wire out_rd_valid, out_rd_lane_valid, sum_valid;
    wire [3:0] load_m_addr;
    wire [2:0] load_c_tile;
    wire signed [31:0] out_rd_data;
    wire [255:0] sum_data;

    if (ACT_REUSE) begin : g_tile
        fpga_system_top_p8e_layer4_1_conv1_tile dut (.cfg_valid_positions(16'hffff), .*);
        assign sum_valid = dut.sum_wr_en;
        assign sum_data = dut.next_sum;
    end else if (REUSE4) begin : g_tile
        fpga_system_top_p8c_layer4_0_block_tile dut (.*);
        assign load_act_req = load_req;
        assign sum_valid = dut.sum_wr_en;
        assign sum_data = dut.next_sum;
    end else begin : g_tile
        fpga_system_top_p7g_layer4_0_tile #(.PIPELINED_POST(1)) dut (.*);
        assign load_act_req = load_req;
        assign load_weight_req = load_req;
        assign sum_valid = dut.k_done;
        assign sum_data = dut.k_result_packed;
    end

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
    wire [15:0] act_pair = g_tile.dut.act_pair_packed;
    wire [127:0] wgt_pair = g_tile.dut.wgt_pair_packed;
    wire [7:0] post_valid = g_tile.dut.post_valid;
    wire [255:0] post_data = g_tile.dut.post_data;

    perf_t stats;
    int sums, starts, dones, posts;
    int seg_act_writes, seg_wgt_writes, seg_reqs, seg_feeds;
    bit prev_pair_req;
    time deadline;

    function automatic bit is_padding(input int y, x);
        return y < 0 || y >= SIDE || x < 0 || x >= SIDE;
    endfunction

    function automatic bit kernel_padding(input int m, k);
        return is_padding(m/TILE + k/(3*CHUNK_C) - 1, m%TILE + (k/CHUNK_C)%3 - 1);
    endfunction

    function automatic bit window_padding(input int m, addr);
        return is_padding(m/TILE + addr/(WINDOW_COLS*CHUNK_C) - 1, (addr/CHUNK_C)%WINDOW_COLS - 1);
    endfunction

    function automatic logic [7:0] window_byte(input int m, ct, addr);
        int y, x, ci;
        y = m/TILE + addr/(WINDOW_COLS*CHUNK_C) - 1;
        x = (addr/CHUNK_C)%WINDOW_COLS - 1;
        ci = ct*CHUNK_C + addr%CHUNK_C;
        if (is_padding(y,x)) return 8'd0;
        return input_q[(y*SIDE+x)*CHANNELS+ci];
    endfunction

    always @(posedge clk) begin : observe
        int m, ct, k, want_addr, act_bytes, wgt_words;
        logic signed [31:0] want;
        logic [15:0] want_act;
        logic [127:0] want_wgt;
        if (!rst_n) begin
            stats = '0;
            sums = 0; starts = 0; dones = 0; posts = 0;
            seg_act_writes = 0; seg_wgt_writes = 0; seg_reqs = 0; seg_feeds = 0;
            prev_pair_req = 0;
        end else begin
            m = REUSE4 ? (sums/(TILE*CHUNKS))*TILE + sums%TILE : sums/CHUNKS;
            ct = REUSE4 ? (sums/TILE)%CHUNKS : sums%CHUNKS;
            act_bytes = ACT_REUSE ? ((m%TILE == 0) ? WINDOW_BYTES : 0) : K;
            wgt_words = (!REUSE4 || m%TILE == 0) ? K : 0;
            if ($time >= deadline)
                $fatal(1,"P8-E %s timeout row=%0d slot=%0d ct=%0d acks=%0d t=%0t",
                       VARIANT,load_m_addr/TILE,load_m_addr%TILE,load_c_tile,stats.load_acks,$time);
            if ($isunknown({load_req,load_act_req,load_weight_req,busy,done,pair_req,
                            feed_valid,sum_valid,tile_state}) || any_overflow !== 1'b0)
                $fatal(1,"P8-E %s invalid control or overflow row=%0d slot=%0d ct=%0d t=%0t",
                       VARIANT,m/TILE,m%TILE,ct,$time);
            if (start) begin
                if (busy || done || starts != 0) $fatal(1,"P8-E %s illegal start t=%0t",VARIANT,$time);
                starts++;
            end
            if (done) begin
                if (starts != 1 || dones != 0 || sums != SEGMENTS || posts != POSITIONS)
                    $fatal(1,"P8-E %s early or duplicate done sums=%0d posts=%0d t=%0t",VARIANT,sums,posts,$time);
                dones++;
            end

            case (tile_state)
                LOAD:      stats.load_cycles++;
                START_K:   stats.start_k_cycles++;
                WAIT_K:    stats.wait_k_cycles++;
                SEND_POST: stats.send_post_cycles++;
                WAIT_POST: stats.wait_post_cycles++;
                default: ;
            endcase

            if (act_banks !== (fmap_wr_en ? (2'b01 << fmap_wr_addr[0]) : 2'b00) ||
                wgt_banks !== (weight_wr_en ? (2'b01 << weight_wr_addr[0]) : 2'b00))
                $fatal(1,"P8-E %s BRAM write-enable mismatch row=%0d slot=%0d ct=%0d act_addr=%0d act_bank=%b wgt_addr=%0d wgt_bank=%b t=%0t",
                       VARIANT,m/TILE,m%TILE,ct,fmap_wr_addr,act_banks,weight_wr_addr,wgt_banks,$time);
            if (|act_banks) begin
                if (!load_act_req || seg_act_writes >= act_bytes ||
                    fmap_wr_addr !== 16'(seg_act_writes) || act_bank_wr_addr !== 16'(seg_act_writes/2))
                    $fatal(1,"P8-E %s activation write row=%0d slot=%0d ct=%0d addr=%0d bank_addr=%0d expected=%0d t=%0t",
                           VARIANT,m/TILE,m%TILE,ct,fmap_wr_addr,act_bank_wr_addr,seg_act_writes,$time);
                if (ACT_REUSE ? window_padding(m,seg_act_writes) : kernel_padding(m,seg_act_writes)) begin
                    if (fmap_wr_data !== 8'd0)
                        $fatal(1,"P8-E %s nonzero padding write row=%0d slot=%0d ct=%0d addr=%0d got=%h t=%0t",
                               VARIANT,m/TILE,m%TILE,ct,fmap_wr_addr,fmap_wr_data,$time);
                    stats.pad_write8++;
                end
                seg_act_writes++;
                stats.activation_writes8++;
            end
            if (|wgt_banks) begin
                if (!load_weight_req || seg_wgt_writes >= wgt_words ||
                    weight_wr_addr !== 16'(seg_wgt_writes) || wgt_bank_wr_addr !== 16'(seg_wgt_writes/2))
                    $fatal(1,"P8-E %s weight write row=%0d slot=%0d ct=%0d addr=%0d bank_addr=%0d expected=%0d t=%0t",
                           VARIANT,m/TILE,m%TILE,ct,weight_wr_addr,wgt_bank_wr_addr,seg_wgt_writes,$time);
                seg_wgt_writes++;
                stats.weight_writes64++;
            end
            if (load_done) begin
                if (!load_req || fmap_wr_en || weight_wr_en || stats.load_acks != sums ||
                    load_m_addr !== 4'(m) || load_c_tile !== 3'(ct) ||
                    seg_act_writes != act_bytes || seg_wgt_writes != wgt_words)
                    $fatal(1,"P8-E %s ack row=%0d slot=%0d ct=%0d act=%0d/%0d wgt=%0d/%0d t=%0t",
                           VARIANT,m/TILE,m%TILE,ct,seg_act_writes,act_bytes,seg_wgt_writes,wgt_words,$time);
                stats.load_acks++;
                if (seg_act_writes != 0) stats.act_loads++;
                if (seg_wgt_writes != 0) stats.weight_loads++;
                if (seg_act_writes == 0 && seg_wgt_writes == 0) stats.empty_acks++;
                seg_act_writes = 0;
                seg_wgt_writes = 0;
            end

            if (feed_valid !== prev_pair_req || act_rsp_valid !== prev_pair_req ||
                wgt_rsp_valid !== {2{prev_pair_req}})
                $fatal(1,"P8-E %s pair latency row=%0d slot=%0d ct=%0d k=%0d expected=%b feed=%b act=%b wgt=%b t=%0t",
                       VARIANT,m/TILE,m%TILE,ct,feed_k,prev_pair_req,feed_valid,act_rsp_valid,wgt_rsp_valid,$time);
            prev_pair_req = pair_req;
            if (pair_req) begin
                k = 2 * seg_reqs;
                want_addr = k / 2;
                if (ACT_REUSE)
                    want_addr = ((k/(3*CHUNK_C))*WINDOW_COLS + m%TILE + (k/CHUNK_C)%3)
                                * (CHUNK_C/2) + (k%CHUNK_C)/2;
                if (sums >= SEGMENTS || stats.load_acks != sums+1 || seg_reqs >= PAIRS_PER_SEGMENT ||
                    load_m_addr !== 4'(m) || load_c_tile !== 3'(ct) ||
                    fetch_k !== 16'(k) || act_pair_addr !== 16'(want_addr))
                    $fatal(1,"P8-E %s request row=%0d slot=%0d ct=%0d k=%0d expected_k=%0d act_addr=%0d expected_addr=%0d t=%0t",
                           VARIANT,m/TILE,m%TILE,ct,fetch_k,k,act_pair_addr,want_addr,$time);
                seg_reqs++;
                stats.pair_reqs++;
            end
            if (feed_valid) begin
                k = 2 * seg_feeds;
                if (seg_feeds >= PAIRS_PER_SEGMENT || feed_k !== 16'(k))
                    $fatal(1,"P8-E %s FEED sequence row=%0d slot=%0d ct=%0d k=%0d expected_k=%0d t=%0t",
                           VARIANT,m/TILE,m%TILE,ct,feed_k,k,$time);
                want_act = {activation(0,m,ct,k+1),activation(0,m,ct,k)};
                want_wgt = {weight_word(0,ct,k+1),weight_word(0,ct,k)};
                if ($isunknown({want_act,want_wgt}) || act_pair !== want_act || wgt_pair !== want_wgt)
                    $fatal(1,"P8-E %s FEED data row=%0d slot=%0d ct=%0d k=%0d act=%h/%h wgt=%h/%h t=%0t",
                           VARIANT,m/TILE,m%TILE,ct,k,act_pair,want_act,wgt_pair,want_wgt,$time);
                if (kernel_padding(m,k)) stats.pad_feed8++;
                if (kernel_padding(m,k+1)) stats.pad_feed8++;
                seg_feeds++;
                stats.pair_feeds++;
            end

            if (sum_valid) begin
                if (sums >= SEGMENTS || stats.load_acks != sums+1 ||
                    load_m_addr !== 4'(m) || load_c_tile !== 3'(ct) ||
                    seg_reqs != PAIRS_PER_SEGMENT || seg_feeds != PAIRS_PER_SEGMENT)
                    $fatal(1,"P8-E %s sum destination or pair count row=%0d slot=%0d ct=%0d reqs=%0d feeds=%0d t=%0t",
                           VARIANT,m/TILE,m%TILE,ct,seg_reqs,seg_feeds,$time);
                for (int lane=0; lane<LANES; lane++) begin
                    want = expected_sum(0,m,ct,lane);
                    if ($isunknown(want) || sum_data[lane*32 +: 32] !== want)
                        $fatal(1,"P8-E %s INT32 row=%0d slot=%0d ct=%0d lane=%0d got=%0d expected=%0d t=%0t",
                               VARIANT,m/TILE,m%TILE,ct,lane,$signed(sum_data[lane*32 +: 32]),want,$time);
                end
                if (ct == CHUNKS-1) stats.final_acc_checked += LANES;
                else stats.prefixes_checked += LANES;
                seg_reqs = 0;
                seg_feeds = 0;
                sums++;
            end
            if (post_valid !== 8'h00) begin
                if (post_valid !== 8'hff || posts >= POSITIONS || load_m_addr !== 4'(posts))
                    $fatal(1,"P8-E %s invalid post M=%0d expected_M=%0d lane_valid=%h t=%0t",
                           VARIANT,load_m_addr,posts,post_valid,$time);
                for (int lane=0; lane<LANES; lane++) begin
                    want = golden[output_idx(posts,lane)];
                    if ($isunknown(want) || post_data[lane*32 +: 32] !== want)
                        $fatal(1,"P8-E %s post row=%0d slot=%0d lane=%0d got=%0d expected=%0d t=%0t",
                               VARIANT,posts/TILE,posts%TILE,lane,$signed(post_data[lane*32 +: 32]),want,$time);
                end
                posts++;
                stats.post_values += LANES;
            end
        end
    end

    task automatic load_segment(input int m, ct);
        int act_bytes;
        bit expect_weights;
        act_bytes = ACT_REUSE ? ((m%TILE == 0) ? WINDOW_BYTES : 0) : K;
        expect_weights = !REUSE4 || m%TILE == 0;

        // Preserve the measured P8-D host cadence even on empty load acks.
        while (load_req !== 1'b1) begin @(posedge clk); #2; end
        if (load_m_addr !== 4'(m) || load_c_tile !== 3'(ct) ||
            load_act_req !== (act_bytes != 0) || load_weight_req !== expect_weights)
            $fatal(1,"P8-E %s load request row=%0d slot=%0d ct=%0d got_M=%0d got_C=%0d act=%b wgt=%b t=%0t",
                   VARIANT,m/TILE,m%TILE,ct,load_m_addr,load_c_tile,load_act_req,load_weight_req,$time);
        for (int addr=0; addr<act_bytes; addr++) begin
            @(negedge clk); fmap_wr_en=1; fmap_wr_addr=16'(addr);
            fmap_wr_data = ACT_REUSE ? window_byte(m,ct,addr) : activation(0,m,ct,addr);
        end
        @(negedge clk); fmap_wr_en=0;
        if (expect_weights) begin
            for (int k=0; k<K; k++) begin
                @(negedge clk); weight_wr_en=1; weight_wr_addr=16'(k);
                weight_wr_data=weight_word(0,ct,k);
            end
        end
        @(negedge clk); weight_wr_en=0; load_done=1;
        @(negedge clk); load_done=0;
        if (load_req !== 1'b0)
            $fatal(1,"P8-E %s unconsumed ack row=%0d slot=%0d ct=%0d t=%0t",VARIANT,m/TILE,m%TILE,ct,$time);
    endtask

    task automatic run_tile(output perf_t result);
        time accepted, elapsed;
        int read_count, act_loads_expected, wgt_loads_expected, cycles;
        logic signed [31:0] want, previous;

        repeat (4) @(negedge clk);
        deadline = $time + 250_000 * CLOCK_PERIOD;
        rst_n=1;
        for (int lane=0; lane<LANES; lane++) begin
            channel_bias[lane*32 +: 32] = biases[lane];
            channel_multiplier[lane*32 +: 32] = multipliers[lane];
        end
        skip_wr_data = '0;
        for (int m=0; m<POSITIONS; m++) begin
            @(negedge clk); skip_wr_en=1; skip_wr_addr=4'(m);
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
        @(posedge done); elapsed=$time-accepted;
        if (elapsed == 0 || elapsed % CLOCK_PERIOD != 0)
            $fatal(1,"P8-E %s done off clock grid t=%0t",VARIANT,$time);

        read_count=0;
        previous='0;
        for (int m=0; m<POSITIONS; m++) begin
            for (int lane=0; lane<LANES; lane++) begin
                @(negedge clk); out_rd_en=1; out_rd_addr=16'(m); out_rd_lane_sel=3'(lane);
                #1;
                if (out_rd_valid !== (read_count!=0) || out_rd_lane_valid !== (read_count!=0) ||
                    (read_count!=0 && out_rd_data !== previous))
                    $fatal(1,"P8-E %s asynchronous read row=%0d slot=%0d lane=%0d t=%0t",
                           VARIANT,m/TILE,m%TILE,lane,$time);
                @(posedge clk); #2;
                want=golden[output_idx(m,lane)];
                if ($isunknown(want) || out_rd_valid !== 1'b1 || out_rd_lane_valid !== 1'b1 || out_rd_data !== want)
                    $fatal(1,"P8-E %s read row=%0d slot=%0d lane=%0d got=%0d expected=%0d t=%0t",
                           VARIANT,m/TILE,m%TILE,lane,out_rd_data,want,$time);
                previous=out_rd_data;
                read_count++;
            end
        end
        @(negedge clk); out_rd_en=0;
        @(posedge clk); #2;
        if (out_rd_valid !== 1'b0 || out_rd_lane_valid !== 1'b0)
            $fatal(1,"P8-E %s stale read response t=%0t",VARIANT,$time);

        act_loads_expected = ACT_REUSE ? SEGMENTS/TILE : SEGMENTS;
        wgt_loads_expected = REUSE4 ? SEGMENTS/TILE : SEGMENTS;
        if (starts != 1 || dones != 1 || sums != SEGMENTS || stats.load_acks != SEGMENTS ||
            stats.act_loads != act_loads_expected || stats.weight_loads != wgt_loads_expected ||
            stats.empty_acks != SEGMENTS-act_loads_expected ||
            stats.activation_writes8 != act_loads_expected*(ACT_REUSE ? WINDOW_BYTES : K) ||
            stats.weight_writes64 != wgt_loads_expected*K ||
            stats.pad_write8 != (ACT_REUSE ? 8704 : 11776) || stats.pad_feed8 != 11776 ||
            stats.pair_reqs != SEGMENTS*PAIRS_PER_SEGMENT || stats.pair_feeds != SEGMENTS*PAIRS_PER_SEGMENT ||
            stats.prefixes_checked != (CHUNKS-1)*POSITIONS*LANES || stats.final_acc_checked != POSITIONS*LANES ||
            stats.post_values != POSITIONS*LANES || read_count != POSITIONS*LANES)
            $fatal(1,"P8-E %s coverage acks=%0d act_loads=%0d wgt_loads=%0d empty=%0d act=%0d wgt=%0d pad_write=%0d pad_feed=%0d req=%0d feed=%0d sums=%0d post=%0d reads=%0d",
                   VARIANT,stats.load_acks,stats.act_loads,stats.weight_loads,stats.empty_acks,
                   stats.activation_writes8,stats.weight_writes64,stats.pad_write8,stats.pad_feed8,
                   stats.pair_reqs,stats.pair_feeds,sums,stats.post_values,read_count);
        cycles = int'(elapsed/CLOCK_PERIOD);
        if (cycles != stats.load_cycles+stats.start_k_cycles+stats.wait_k_cycles+
                      stats.send_post_cycles+stats.wait_post_cycles)
            $fatal(1,"P8-E %s state coverage differs from start-to-done=%0d",VARIANT,cycles);
        result=stats;
        result.start_to_done=cycles;
        result.sync_reads=read_count;
        @(negedge clk); rst_n=0;
    endtask
endmodule


module tb_fpga_system_top_p8e_layer4_1_tile_perf;
    import p8d_layer41_fixture::*;
    import p8e_layer41_tile_perf::*;
    logic clk=0;
    always #(CLOCK_PERIOD/2) clk=~clk;

    p8e_layer41_tile_case #(.VARIANT("position")) position_tile (.clk(clk));
    p8e_layer41_tile_case #(.VARIANT("reuse4"), .REUSE4(1)) weight_reuse_tile (.clk(clk));
    p8e_layer41_tile_case #(.VARIANT("window_reuse4"), .REUSE4(1), .ACT_REUSE(1)) window_reuse_tile (.clk(clk));

    int csv;
    task automatic report(input string variant, input perf_t s);
        $display("PERF P8-E %s start_to_done=%0d acks=%0d act_loads=%0d weight_loads=%0d weight_writes64=%0d activation_writes8=%0d pair_FEED=%0d empty_acks=%0d",
                 variant,s.start_to_done,s.load_acks,s.act_loads,s.weight_loads,s.weight_writes64,s.activation_writes8,s.pair_feeds,s.empty_acks);
        $display("P8-E %s LOAD=%0d START_K=%0d WAIT_K=%0d SEND_POST=%0d WAIT_POST=%0d",
                 variant,s.load_cycles,s.start_k_cycles,s.wait_k_cycles,s.send_post_cycles,s.wait_post_cycles);
        $fdisplay(csv,"%s,1,0,0,0,1,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,0,%0d,%0d,%0d,%0d,%0d,%0d",
                  variant,s.start_to_done,s.load_acks,s.act_loads,s.weight_loads,s.weight_writes64,
                  s.activation_writes8,s.pad_write8,s.pair_reqs,s.pair_feeds,s.pad_feed8,s.prefixes_checked,
                  s.final_acc_checked,s.post_values,s.sync_reads,s.empty_acks,s.load_cycles,s.start_k_cycles,
                  s.wait_k_cycles,s.send_post_cycles,s.wait_post_cycles);
        $fflush(csv);
    endtask

    initial begin
        string dir;
        perf_t a, b, c;
        int saved_ab, saved_bc, saved_ac, predicted, excess;
        if (!$value$plusargs("P7H_LAYER41_DATA_DIR=%s",dir)) dir="reference/p7h_layer4_1";
        load_vectors(dir);
        csv=$fopen("p8e_layer41_tile_perf.csv","w");
        if (!csv) $fatal(1,"P8-E cannot create performance CSV");
        $fdisplay(csv,"variant,conv,origin_y,origin_x,oc_base,pipelined_post,start_to_done,load_acks,act_loads,weight_loads,weight_writes64,activation_writes8,pad_write8,pair_req,pair_FEED,pad_feed8,prefix_int32,final_int32,post_values,sync_int8_reads,errors,empty_acks,load_cycles,start_k_cycles,wait_k_cycles,send_post_cycles,wait_post_cycles");

        position_tile.run_tile(a); report("position",a);
        weight_reuse_tile.run_tile(b); report("reuse4",b);
        if (a.start_to_done != 186721 || b.start_to_done != 131425)
            $fatal(1,"P8-E baseline timing mismatch position=%0d/186721 reuse4=%0d/131425",a.start_to_done,b.start_to_done);
        window_reuse_tile.run_tile(c); report("window_reuse4",c);
        $fclose(csv);

        saved_ab = int'(a.start_to_done)-int'(b.start_to_done);
        saved_bc = int'(b.start_to_done)-int'(c.start_to_done);
        saved_ac = int'(a.start_to_done)-int'(c.start_to_done);
        predicted = int'(b.start_to_done)-(int'(b.activation_writes8)-int'(c.activation_writes8));
        excess = int'(c.start_to_done)-predicted;
        $display("PERF P8-E A->B saved=%0d reduction_pct=%0.4f",saved_ab,100.0*saved_ab/a.start_to_done);
        $display("PERF P8-E B->C saved=%0d reduction_pct=%0.4f C_predicted=%0d extra_cycles=%0d",
                 saved_bc,100.0*saved_bc/b.start_to_done,predicted,excess);
        $display("PERF P8-E A->C saved=%0d reduction_pct=%0.4f",saved_ac,100.0*saved_ac/a.start_to_done);
        $display("PASS: P8-E layer4.1.conv1 top-left Tile A/B/C, report=p8e_layer41_tile_perf.csv");
        $finish;
    end
endmodule
