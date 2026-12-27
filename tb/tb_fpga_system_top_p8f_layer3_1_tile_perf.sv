`timescale 1ns / 1ps

// P7-F files contain both convolutions. All indices below select conv1.
package p8f_layer31_fixture;
    localparam time CLOCK_PERIOD=10; // ns
    localparam int SIDE=14, CHANNELS=256, TILE=4, LANES=8, CHUNK_C=64;
    localparam int POSITIONS=TILE*TILE, CHUNKS=CHANNELS/CHUNK_C, K=9*CHUNK_C;
    localparam int PLANE=SIDE*SIDE*CHANNELS, WEIGHTS=9*CHANNELS*CHANNELS;
    localparam int SEGMENTS=POSITIONS*CHUNKS;
    localparam int LAST_ORIGIN=((SIDE-1)/TILE)*TILE;

    typedef struct packed {
        int y, x, oc_base;
    } tile_t;

    logic signed [7:0] input_q[0:PLANE-1], weights[0:2*WEIGHTS-1];
    logic signed [31:0] biases[0:2*CHANNELS-1], multipliers[0:2*CHANNELS-1];
    logic signed [31:0] prefixes[0:2*(CHUNKS-1)*PLANE-1];
    logic signed [31:0] accum[0:2*PLANE-1], golden[0:2*PLANE-1], tail_post[0:2*CHANNELS-1];

    function automatic string fixture_file(input string dir, name);
        string path;
        int fd;
        path = {dir, "/", name, ".mem"};
        fd = $fopen(path, "r");
        if (!fd) $fatal(1, "P8-F cannot open %s", path);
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

    function automatic bit valid_m(input tile_t tile_info, input int m);
        return tile_info.y + m/TILE < SIDE && tile_info.x + m%TILE < SIDE;
    endfunction

    function automatic int output_idx(input tile_t tile_info, input int m, lane);
        return ((tile_info.y + m/TILE)*SIDE + tile_info.x + m%TILE)*CHANNELS
               + tile_info.oc_base + lane;
    endfunction

    // The raw BRAM window can include in-image pixels beside an invalid center.
    function automatic logic [7:0] raw_activation(input tile_t tile_info, input int m, ct, k);
        int y, x;
        y = tile_info.y + m/TILE + k/(3*CHUNK_C) - 1;
        x = tile_info.x + m%TILE + (k/CHUNK_C)%3 - 1;
        if (y < 0 || x < 0 || y >= SIDE || x >= SIDE) return 8'd0;
        return input_q[(y*SIDE+x)*CHANNELS + ct*CHUNK_C + k%CHUNK_C];
    endfunction

    function automatic logic [7:0] activation(input tile_t tile_info, input int m, ct, k);
        if (!valid_m(tile_info,m)) return 8'd0;
        return raw_activation(tile_info,m,ct,k);
    endfunction

    function automatic logic [63:0] weight_word(input int oc_base, ct, k);
        int base;
        base = ((k/CHUNK_C)*CHANNELS + ct*CHUNK_C + k%CHUNK_C)*CHANNELS + oc_base;
        for (int lane=0; lane<LANES; lane++)
            weight_word[lane*8 +: 8] = weights[base+lane];
    endfunction

    function automatic logic signed [31:0] expected_sum(input tile_t tile_info, input int m, ct, lane);
        int idx;
        if (!valid_m(tile_info,m)) return 32'sd0;
        idx = output_idx(tile_info,m,lane);
        if (ct == CHUNKS-1) return accum[idx];
        return prefixes[ct*PLANE+idx];
    endfunction

    function automatic logic signed [31:0] expected_output(input tile_t tile_info, input int m, lane);
        if (!valid_m(tile_info,m)) return tail_post[tile_info.oc_base + lane];
        return golden[output_idx(tile_info,m,lane)];
    endfunction
endpackage

package p8f_layer31_tile_perf;
    typedef struct packed {
        int unsigned start_to_done, load_acks, act_loads, weight_loads, empty_acks;
        int unsigned weight_writes64, activation_writes8, pad_write8;
        int unsigned pair_reqs, pair_feeds, pad_feed8;
        int unsigned prefixes_checked, final_acc_checked, post_values, sync_reads;
        int unsigned valid_reads, tail_reads, masked_nonzero_bytes;
        int unsigned load_cycles, start_k_cycles, wait_k_cycles, send_post_cycles, wait_post_cycles;
    } perf_t;
endpackage

module p8f_layer31_tile_case #(
    parameter bit REUSE4 = 0,
    parameter bit ACT_REUSE = 0,
    parameter bit MULTI_TILE = 0
) (
    input logic clk, shared_rst_n, launch,
    input p8f_layer31_fixture::tile_t requested_tile,
    output logic completed,
    output p8f_layer31_tile_perf::perf_t last_result
);
    localparam string VARIANT = ACT_REUSE ? "window_reuse4" : REUSE4 ? "reuse4" : "position";
    import p8f_layer31_fixture::*;
    import p8f_layer31_tile_perf::*;

    localparam int PAIRS_PER_SEGMENT = K / 2;
    localparam int WINDOW_COLS = TILE + 2;
    localparam int WINDOW_BYTES = 3 * WINDOW_COLS * CHUNK_C;
    localparam int ACT_LOADS = ACT_REUSE ? SEGMENTS/TILE : SEGMENTS;
    localparam int WGT_LOADS = REUSE4 ? SEGMENTS/TILE : SEGMENTS;
    // The position and reuse Tiles share the five active state encodings.
    localparam logic [2:0] LOAD = 3'd1, START_K = 3'd2, WAIT_K = 3'd3,
                           SEND_POST = 3'd4, WAIT_POST = 3'd5;

    // The eight-Tile top releases all three DUTs together. The single-Tile
    // comparison keeps its original per-case reset sequence.
    logic single_rst_n = 0;
    wire rst_n = MULTI_TILE ? shared_rst_n : single_rst_n;
    typedef enum logic [3:0] {
        DR_IDLE, DR_SKIP, DR_GAP, DR_START, DR_FIRST_LOAD, DR_WAIT,
        DR_ACT, DR_WEIGHT, DR_ACK, DR_READ, DR_DRAIN, DR_CHECK
    } driver_state_t;
    driver_state_t driver_state = DR_IDLE;
    logic start = 0, single_load_done = 0;
    wire load_done = MULTI_TILE ? (driver_state == DR_ACK) : single_load_done;
    logic [1:0] cfg_mode = 2'd2;  // P7-F's 3x3/s1 mode for layer3.1.conv1.
    logic [15:0] cfg_valid_positions = '1;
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
    wire [1:0] load_c_tile;
    wire signed [31:0] out_rd_data;
    wire [255:0] sum_data;

    if (REUSE4) begin : g_tile
        fpga_system_top_p8f_layer3_1_reuse4_tile #(
            .ACT_REUSE(ACT_REUSE), .MASK_TAIL_CENTERS(ACT_REUSE && MULTI_TILE)
        ) dut (.*);
        assign sum_valid = dut.sum_wr_en;
        assign sum_data = dut.next_sum;
    end else begin : g_tile
        if (ACT_REUSE) initial $fatal(1,"P8-F requires REUSE4 for a shared activation window");
        fpga_system_top_p8f_layer3_1_position_tile dut (.*);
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
    wire [15:0] raw_pair = g_tile.dut.u_activation.rd_data;
    wire [15:0] act_pair = g_tile.dut.act_pair_packed;
    wire [127:0] wgt_pair = g_tile.dut.wgt_pair_packed;
    wire [7:0] post_valid = g_tile.dut.post_valid;
    wire [255:0] post_data = g_tile.dut.post_data;

    tile_t active_tile;
    bit tile_active = 0;
    bit seen[0:PLANE-1];
    perf_t stats;
    int sums, starts, dones, posts;
    int seg_act_writes, seg_wgt_writes, seg_reqs, seg_feeds;
    bit prev_pair_req;
    time deadline;

    function automatic bit is_padding(input int y, x);
        return y < 0 || y >= SIDE || x < 0 || x >= SIDE;
    endfunction

    function automatic bit kernel_padding(input int m, k);
        return !valid_m(active_tile,m) ||
            is_padding(active_tile.y + m/TILE + k/(3*CHUNK_C) - 1,
                       active_tile.x + m%TILE + (k/CHUNK_C)%3 - 1);
    endfunction

    function automatic bit window_padding(input int m, addr);
        return is_padding(active_tile.y + m/TILE + addr/(WINDOW_COLS*CHUNK_C) - 1,
                          active_tile.x + (addr/CHUNK_C)%WINDOW_COLS - 1);
    endfunction

    function automatic logic [7:0] window_byte(input int m, ct, addr);
        int y, x, ci;
        y = active_tile.y + m/TILE + addr/(WINDOW_COLS*CHUNK_C) - 1;
        x = active_tile.x + (addr/CHUNK_C)%WINDOW_COLS - 1;
        ci = ct*CHUNK_C + addr%CHUNK_C;
        if (is_padding(y,x)) return 8'd0;
        return input_q[(y*SIDE+x)*CHANNELS+ci];
    endfunction

    // Count geometric padding independently of the byte-address generation.
    function automatic int padding_bytes(input bit joint);
        int rows, cols, taps_y, taps_x;
        rows = (SIDE-active_tile.y < TILE) ? SIDE-active_tile.y : TILE;
        cols = (SIDE-active_tile.x < TILE) ? SIDE-active_tile.x : TILE;
        taps_y = 3*rows - (active_tile.y == 0) - (active_tile.y+rows == SIDE);
        taps_x = 3*cols - (active_tile.x == 0) - (active_tile.x+cols == SIDE);
        if (!joint) return (POSITIONS*9 - taps_y*taps_x)*CHANNELS;
        // An invalid row just below the image can still overlap the last input row.
        if (rows < TILE) taps_y++;
        taps_x = (active_tile.x+TILE < SIDE ? TILE+1 : cols) + (active_tile.x > 0);
        return (TILE*3*WINDOW_COLS - taps_y*taps_x)*CHANNELS;
    endfunction

    always @(posedge clk) begin : observe
        int m, ct, k, want_addr, act_bytes, wgt_words, post_segments;
        logic signed [31:0] want;
        logic [15:0] want_act, want_raw;
        logic [63:0] want_pe;
        logic [127:0] want_wgt;
        if (!rst_n || !tile_active) begin
            if (rst_n && (busy || done || load_req || feed_valid || sum_valid ||
                          post_valid !== 8'h00 || out_rd_valid))
                $fatal(1,"P8-F %s unexpected activity between Tiles t=%0t",VARIANT,$time);
            stats = '0;
            sums = 0; starts = 0; dones = 0; posts = 0;
            seg_act_writes = 0; seg_wgt_writes = 0; seg_reqs = 0; seg_feeds = 0;
            prev_pair_req = 0;
        end else begin
            // Derive the expected segment from completed sums, independently of DUT requests.
            m = REUSE4 ? (sums/(TILE*CHUNKS))*TILE + sums%TILE : sums/CHUNKS;
            ct = REUSE4 ? (sums/TILE)%CHUNKS : sums%CHUNKS;
            act_bytes = ACT_REUSE ? ((m%TILE == 0) ? WINDOW_BYTES : 0) : K;
            wgt_words = (!REUSE4 || m%TILE == 0) ? K : 0;
            if (MULTI_TILE && starts == 0 && $time >= deadline)
                $fatal(1,"P8-F %s start timeout t=%0t rst_n=%b skip_en=%b skip_addr=%0d mask=%h",
                       VARIANT,$time,rst_n,skip_wr_en,skip_wr_addr,cfg_valid_positions);
            if ($time >= deadline)
                $fatal(1,"P8-F %s timeout row=%0d slot=%0d ct=%0d acks=%0d t=%0t",
                       VARIANT,load_m_addr/TILE,load_m_addr%TILE,load_c_tile,stats.load_acks,$time);
            if ($isunknown({load_done,load_req,load_act_req,load_weight_req,busy,done,pair_req,
                            feed_valid,sum_valid,tile_state}) || any_overflow !== 1'b0)
                $fatal(1,"P8-F %s invalid control or overflow row=%0d slot=%0d ct=%0d t=%0t",
                       VARIANT,m/TILE,m%TILE,ct,$time);
            if (load_req && (sums >= SEGMENTS || load_m_addr !== 4'(m) || load_c_tile !== 2'(ct) ||
                             load_act_req !== (act_bytes != 0) || load_weight_req !== (wgt_words != 0)))
                $fatal(1,"P8-F %s bad request expected M=%0d C=%0d got M=%0d C=%0d act=%b wgt=%b t=%0t",
                       VARIANT,m,ct,load_m_addr,load_c_tile,load_act_req,load_weight_req,$time);
            if (start) begin
                if (busy || done || starts != 0 || $isunknown(cfg_valid_positions))
                    $fatal(1,"P8-F %s illegal start t=%0t",VARIANT,$time);
                starts++;
            end
            if (done) begin
                if (starts != 1 || dones != 0 || sums != SEGMENTS || posts != POSITIONS)
                    $fatal(1,"P8-F %s early or duplicate done sums=%0d posts=%0d t=%0t",VARIANT,sums,posts,$time);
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
                $fatal(1,"P8-F %s BRAM write-enable mismatch row=%0d slot=%0d ct=%0d act_addr=%0d act_bank=%b wgt_addr=%0d wgt_bank=%b t=%0t",
                       VARIANT,m/TILE,m%TILE,ct,fmap_wr_addr,act_banks,weight_wr_addr,wgt_banks,$time);
            if (|act_banks) begin
                if (!load_act_req || seg_act_writes >= act_bytes ||
                    fmap_wr_addr !== 16'(seg_act_writes) || act_bank_wr_addr !== 16'(seg_act_writes/2))
                    $fatal(1,"P8-F %s activation write row=%0d slot=%0d ct=%0d addr=%0d bank_addr=%0d expected=%0d t=%0t",
                           VARIANT,m/TILE,m%TILE,ct,fmap_wr_addr,act_bank_wr_addr,seg_act_writes,$time);
                if (ACT_REUSE ? window_padding(m,seg_act_writes) : kernel_padding(m,seg_act_writes)) begin
                    if (fmap_wr_data !== 8'd0)
                        $fatal(1,"P8-F %s nonzero padding write row=%0d slot=%0d ct=%0d addr=%0d got=%h t=%0t",
                               VARIANT,m/TILE,m%TILE,ct,fmap_wr_addr,fmap_wr_data,$time);
                    stats.pad_write8++;
                end
                seg_act_writes++;
                stats.activation_writes8++;
            end
            if (|wgt_banks) begin
                if (!load_weight_req || seg_wgt_writes >= wgt_words ||
                    weight_wr_addr !== 16'(seg_wgt_writes) || wgt_bank_wr_addr !== 16'(seg_wgt_writes/2))
                    $fatal(1,"P8-F %s weight write row=%0d slot=%0d ct=%0d addr=%0d bank_addr=%0d expected=%0d t=%0t",
                           VARIANT,m/TILE,m%TILE,ct,weight_wr_addr,wgt_bank_wr_addr,seg_wgt_writes,$time);
                seg_wgt_writes++;
                stats.weight_writes64++;
            end
            if (load_done) begin
                if (starts != 1 || !load_req || fmap_wr_en || weight_wr_en || stats.load_acks != sums ||
                    load_m_addr !== 4'(m) || load_c_tile !== 2'(ct) ||
                    seg_act_writes != act_bytes || seg_wgt_writes != wgt_words)
                    $fatal(1,"P8-F %s ack row=%0d slot=%0d ct=%0d act=%0d/%0d wgt=%0d/%0d req=%b starts=%0d t=%0t",
                           VARIANT,m/TILE,m%TILE,ct,seg_act_writes,act_bytes,seg_wgt_writes,wgt_words,load_req,starts,$time);
                stats.load_acks++;
                if (seg_act_writes != 0) stats.act_loads++;
                if (seg_wgt_writes != 0) stats.weight_loads++;
                if (seg_act_writes == 0 && seg_wgt_writes == 0) stats.empty_acks++;
                seg_act_writes = 0;
                seg_wgt_writes = 0;
            end

            // A clears the accumulator on the first chunk. B/C clear it on every segment.
            if (g_tile.dut.clear_pipe !== (pair_req && seg_reqs == 0) ||
                g_tile.dut.clear_acc !== (g_tile.dut.clear_pipe && (REUSE4 || ct == 0)))
                $fatal(1,"P8-F %s bad PE clear row=%0d slot=%0d ct=%0d pipe=%b acc=%b t=%0t",
                       VARIANT,m/TILE,m%TILE,ct,g_tile.dut.clear_pipe,g_tile.dut.clear_acc,$time);
            if (feed_valid !== prev_pair_req || act_rsp_valid !== prev_pair_req ||
                wgt_rsp_valid !== {2{prev_pair_req}})
                $fatal(1,"P8-F %s pair latency row=%0d slot=%0d ct=%0d k=%0d expected=%b feed=%b act=%b wgt=%b t=%0t",
                       VARIANT,m/TILE,m%TILE,ct,feed_k,prev_pair_req,feed_valid,act_rsp_valid,wgt_rsp_valid,$time);
            prev_pair_req = pair_req;
            if (pair_req) begin
                k = 2 * seg_reqs;
                want_addr = k / 2;
                if (ACT_REUSE)
                    want_addr = ((k/(3*CHUNK_C))*WINDOW_COLS + m%TILE + (k/CHUNK_C)%3)
                                * (CHUNK_C/2) + (k%CHUNK_C)/2;
                if (sums >= SEGMENTS || stats.load_acks != sums+1 || seg_reqs >= PAIRS_PER_SEGMENT ||
                    load_m_addr !== 4'(m) || load_c_tile !== 2'(ct) ||
                    fetch_k !== 16'(k) || act_pair_addr !== 16'(want_addr) ||
                    g_tile.dut.u_weight.bank_rd_en !== 2'b11 ||
                    g_tile.dut.u_weight.bank_rd_addr[0] !== 16'(k/2) ||
                    g_tile.dut.u_weight.bank_rd_addr[1] !== 16'(k/2))
                    $fatal(1,"P8-F %s request row=%0d slot=%0d ct=%0d k=%0d expected_k=%0d act_addr=%0d expected_addr=%0d t=%0t",
                           VARIANT,m/TILE,m%TILE,ct,fetch_k,k,act_pair_addr,want_addr,$time);
                seg_reqs++;
                stats.pair_reqs++;
            end
            if (feed_valid) begin
                k = 2 * seg_feeds;
                if (seg_feeds >= PAIRS_PER_SEGMENT || feed_k !== 16'(k))
                    $fatal(1,"P8-F %s FEED sequence row=%0d slot=%0d ct=%0d k=%0d expected_k=%0d t=%0t",
                           VARIANT,m/TILE,m%TILE,ct,feed_k,k,$time);
                want_act = {activation(active_tile,m,ct,k+1),activation(active_tile,m,ct,k)};
                want_wgt = {weight_word(active_tile.oc_base,ct,k+1),weight_word(active_tile.oc_base,ct,k)};
                if ($isunknown({want_act,want_wgt}) || act_pair !== want_act || wgt_pair !== want_wgt)
                    $fatal(1,"P8-F %s FEED data row=%0d slot=%0d ct=%0d k=%0d act=%h/%h wgt=%h/%h t=%0t",
                           VARIANT,m/TILE,m%TILE,ct,k,act_pair,want_act,wgt_pair,want_wgt,$time);
                if (ACT_REUSE && !valid_m(active_tile,m)) begin
                    // Check the unmasked BRAM pair separately from the zero pair sent to the PE.
                    want_raw = {raw_activation(active_tile,m,ct,k+1),raw_activation(active_tile,m,ct,k)};
                    if ($isunknown(want_raw) || raw_pair !== want_raw)
                        $fatal(1,"P8-F %s tail BRAM row=%0d slot=%0d ct=%0d k=%0d got=%h expected=%h t=%0t",
                               VARIANT,m/TILE,m%TILE,ct,k,raw_pair,want_raw,$time);
                    if (raw_pair[7:0] != 0) stats.masked_nonzero_bytes++;
                    if (raw_pair[15:8] != 0) stats.masked_nonzero_bytes++;
                end
                want_pe = '0;
                want_pe[(k%LANES)*8 +: 16] = want_act;
                if (g_tile.dut.act_in_packed !== want_pe || g_tile.dut.wgt_pair_in_packed !== want_wgt)
                    $fatal(1,"P8-F %s PE input row=%0d slot=%0d ct=%0d k=%0d act=%h/%h wgt=%h/%h t=%0t",
                           VARIANT,m/TILE,m%TILE,ct,k,g_tile.dut.act_in_packed,want_pe,
                           g_tile.dut.wgt_pair_in_packed,want_wgt,$time);
                if (kernel_padding(m,k)) stats.pad_feed8++;
                if (kernel_padding(m,k+1)) stats.pad_feed8++;
                seg_feeds++;
                stats.pair_feeds++;
            end

            if (sum_valid) begin
                if (sums >= SEGMENTS || stats.load_acks != sums+1 ||
                    load_m_addr !== 4'(m) || load_c_tile !== 2'(ct) ||
                    seg_reqs != PAIRS_PER_SEGMENT || seg_feeds != PAIRS_PER_SEGMENT)
                    $fatal(1,"P8-F %s sum destination or pair count row=%0d slot=%0d ct=%0d reqs=%0d feeds=%0d t=%0t",
                           VARIANT,m/TILE,m%TILE,ct,seg_reqs,seg_feeds,$time);
                for (int lane=0; lane<LANES; lane++) begin
                    want = expected_sum(active_tile,m,ct,lane);
                    if ($isunknown(want) || sum_data[lane*32 +: 32] !== want)
                        $fatal(1,"P8-F %s INT32 row=%0d slot=%0d ct=%0d lane=%0d got=%0d expected=%0d t=%0t",
                               VARIANT,m/TILE,m%TILE,ct,lane,$signed(sum_data[lane*32 +: 32]),want,$time);
                end
                if (ct == CHUNKS-1) stats.final_acc_checked += LANES;
                else stats.prefixes_checked += LANES;
                seg_reqs = 0;
                seg_feeds = 0;
                sums++;
            end
            if (post_valid !== 8'h00) begin
                // The reuse schedule sends a whole row to post only after its last chunk.
                post_segments = REUSE4 ? (posts/TILE+1)*TILE*CHUNKS : (posts+1)*CHUNKS;
                if (post_valid !== 8'hff || posts >= POSITIONS || load_m_addr !== 4'(posts) ||
                    sums != post_segments || g_tile.dut.skip_mem[posts] !== 256'd0)
                    $fatal(1,"P8-F %s invalid post M=%0d expected_M=%0d lane_valid=%h t=%0t",
                           VARIANT,load_m_addr,posts,post_valid,$time);
                for (int lane=0; lane<LANES; lane++) begin
                    want = expected_output(active_tile,posts,lane);
                    if ($isunknown(want) || post_data[lane*32 +: 32] !== want)
                        $fatal(1,"P8-F %s post row=%0d slot=%0d lane=%0d got=%0d expected=%0d t=%0t",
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

        // Preserve both inter-phase waits, including on a completely empty ack.
        while (load_req !== 1'b1) begin @(posedge clk); #2; end
        for (int addr=0; addr<act_bytes; addr++) begin
            @(negedge clk); fmap_wr_en=1; fmap_wr_addr=16'(addr);
            fmap_wr_data = ACT_REUSE ? window_byte(m,ct,addr) : activation(active_tile,m,ct,addr);
        end
        @(negedge clk); fmap_wr_en=0;
        if (expect_weights) begin
            for (int k=0; k<K; k++) begin
                @(negedge clk); weight_wr_en=1; weight_wr_addr=16'(k);
                weight_wr_data=weight_word(active_tile.oc_base,ct,k);
            end
        end
        @(negedge clk); weight_wr_en=0; single_load_done=1;
        @(negedge clk); single_load_done=0;
        if (load_req !== 1'b0)
            $fatal(1,"P8-F %s unconsumed ack row=%0d slot=%0d ct=%0d t=%0t",VARIANT,m/TILE,m%TILE,ct,$time);
    endtask

    task automatic prepare_tile(input tile_t tile_info);
        if (tile_info.y < 0 || tile_info.y >= SIDE || tile_info.x < 0 || tile_info.x >= SIDE ||
            tile_info.oc_base < 0 || tile_info.oc_base+LANES > CHANNELS)
            $fatal(1,"P8-F %s invalid Tile origin or channel group",VARIANT);
        active_tile = tile_info;
        if (MULTI_TILE && rst_n !== 1'b1)
            $fatal(1,"P8-F %s driver entered during reset t=%0t",VARIANT,$time);
        deadline = $time + (MULTI_TILE ? POSITIONS+4 : 250_000)*CLOCK_PERIOD;
        tile_active = 1;
        if (MULTI_TILE)
            $display("P8-F %s driver active y=%0d x=%0d oc=%0d t=%0t",
                     VARIANT,active_tile.y,active_tile.x,active_tile.oc_base,$time);
        for (int lane=0; lane<LANES; lane++) begin
            channel_bias[lane*32 +: 32] = biases[active_tile.oc_base+lane];
            channel_multiplier[lane*32 +: 32] = multipliers[active_tile.oc_base+lane];
        end
        skip_wr_data = '0;
        for (int m=0; m<POSITIONS; m++) cfg_valid_positions[m] = valid_m(active_tile,m);
    endtask

    task automatic check_previous(input int m, lane, read_count, input logic signed [31:0] previous);
        if (out_rd_valid !== (read_count!=0) || out_rd_lane_valid !== (read_count!=0) ||
            (read_count!=0 && out_rd_data !== previous))
            $fatal(1,"P8-F %s asynchronous read row=%0d slot=%0d lane=%0d t=%0t",
                   VARIANT,m/TILE,m%TILE,lane,$time);
    endtask

    task automatic check_read(input int m, lane);
        int idx;
        logic signed [31:0] want;
        want=expected_output(active_tile,m,lane);
        if ($isunknown(want) || out_rd_valid !== 1'b1 || out_rd_lane_valid !== 1'b1 || out_rd_data !== want)
            $fatal(1,"P8-F %s read row=%0d slot=%0d lane=%0d got=%0d expected=%0d t=%0t",
                   VARIANT,m/TILE,m%TILE,lane,out_rd_data,want,$time);
        if (valid_m(active_tile,m)) begin
            idx = output_idx(active_tile,m,lane);
            if (seen[idx]) $fatal(1,"P8-F %s duplicate HWC output index %0d",VARIANT,idx);
            seen[idx] = 1;
            stats.valid_reads++;
        end else stats.tail_reads++;
    endtask

    task automatic check_tile(input time elapsed, input int read_count, valid_lanes, output perf_t result);
        int cycles;
        if (elapsed == 0 || elapsed % CLOCK_PERIOD != 0)
            $fatal(1,"P8-F %s done off clock grid t=%0t",VARIANT,$time);
        if (starts != 1 || dones != 1 || sums != SEGMENTS || stats.load_acks != SEGMENTS ||
            stats.act_loads != ACT_LOADS || stats.weight_loads != WGT_LOADS ||
            stats.empty_acks != SEGMENTS-ACT_LOADS ||
            stats.activation_writes8 != ACT_LOADS*(ACT_REUSE ? WINDOW_BYTES : K) ||
            stats.weight_writes64 != WGT_LOADS*K ||
            stats.pad_write8 != padding_bytes(ACT_REUSE) || stats.pad_feed8 != padding_bytes(0) ||
            stats.valid_reads != valid_lanes || stats.tail_reads != POSITIONS*LANES-valid_lanes ||
            (ACT_REUSE && stats.tail_reads != 0 && stats.masked_nonzero_bytes == 0) ||
            stats.pair_reqs != SEGMENTS*PAIRS_PER_SEGMENT || stats.pair_feeds != SEGMENTS*PAIRS_PER_SEGMENT ||
            stats.prefixes_checked != (CHUNKS-1)*POSITIONS*LANES || stats.final_acc_checked != POSITIONS*LANES ||
            stats.post_values != POSITIONS*LANES || read_count != POSITIONS*LANES)
            $fatal(1,"P8-F %s coverage acks=%0d act_loads=%0d wgt_loads=%0d empty=%0d act=%0d wgt=%0d pad_write=%0d pad_feed=%0d req=%0d feed=%0d sums=%0d post=%0d reads=%0d",
                   VARIANT,stats.load_acks,stats.act_loads,stats.weight_loads,stats.empty_acks,
                   stats.activation_writes8,stats.weight_writes64,stats.pad_write8,stats.pad_feed8,
                   stats.pair_reqs,stats.pair_feeds,sums,stats.post_values,read_count);
        cycles = int'(elapsed/CLOCK_PERIOD);
        if (cycles != stats.load_cycles+stats.start_k_cycles+stats.wait_k_cycles+
                      stats.send_post_cycles+stats.wait_post_cycles)
            $fatal(1,"P8-F %s state coverage differs from start-to-done=%0d",VARIANT,cycles);
        result=stats;
        result.start_to_done=cycles;
        result.sync_reads=read_count;
    endtask

    // Keep the original single-Tile timing and local reset.
    task automatic run_tile(output perf_t result, input tile_t tile_info);
        time accepted, elapsed;
        int read_count, valid_lanes;
        logic signed [31:0] previous;

        repeat (4) @(negedge clk);
        @(negedge clk);
        single_rst_n = 1;
        prepare_tile(tile_info);
        valid_lanes = $countones(cfg_valid_positions)*LANES;
        for (int m=0; m<POSITIONS; m++) begin
            @(negedge clk); skip_wr_en=1; skip_wr_addr=4'(m);
        end
        @(negedge clk); skip_wr_en=0;
        @(negedge clk); start=1;
        @(posedge clk); accepted=$time;
        @(negedge clk); start=0;
        // A running Tile must retain the valid-center mask sampled at start.
        cfg_valid_positions = '1;

        if (REUSE4) begin
            for (int row=0; row<TILE; row++)
                for (int ct=0; ct<CHUNKS; ct++)
                    for (int slot=0; slot<TILE; slot++) load_segment(row*TILE+slot,ct);
        end else begin
            for (int m=0; m<POSITIONS; m++)
                for (int ct=0; ct<CHUNKS; ct++) load_segment(m,ct);
        end
        @(posedge done); elapsed=$time-accepted;

        read_count=0;
        previous='0;
        for (int m=0; m<POSITIONS; m++) begin
            for (int lane=0; lane<LANES; lane++) begin
                @(negedge clk); out_rd_en=1; out_rd_addr=16'(m); out_rd_lane_sel=3'(lane);
                #1;
                check_previous(m,lane,read_count,previous);
                @(posedge clk); #2;
                check_read(m,lane);
                previous=out_rd_data;
                read_count++;
            end
        end
        @(negedge clk); out_rd_en=0;
        @(posedge clk); #2;
        if (out_rd_valid !== 1'b0 || out_rd_lane_valid !== 1'b0)
            $fatal(1,"P8-F %s stale read response t=%0t",VARIANT,$time);

        check_tile(elapsed,read_count,valid_lanes,result);
        @(negedge clk);
        tile_active=0;
        single_rst_n=0;
    endtask

    // The eight-Tile driver advances on falling edges. Only DR_ACK can
    // assert load_done, after the activation gap and all weight writes.
    if (MULTI_TILE) begin : g_driver
        time accepted, elapsed;
        int addr, act_bytes, wgt_words, read_count, valid_lanes;
        logic signed [31:0] previous;

        always @(posedge clk) begin
            if (start) accepted = $time;
            if (out_rd_en) begin
                #2;
                check_read(read_count/LANES,read_count%LANES);
                previous = out_rd_data;
                read_count++;
            end
        end
        always @(posedge done) elapsed = $time-accepted;

        always @(negedge clk) begin
            completed = 0;
            start = 0;
            skip_wr_en = 0;
            fmap_wr_en = 0;
            weight_wr_en = 0;
            out_rd_en = 0;
            case (driver_state)
                DR_IDLE: if (launch) begin
                    prepare_tile(requested_tile);
                    valid_lanes = $countones(cfg_valid_positions)*LANES;
                    read_count = 0;
                    previous = '0;
                    elapsed = 0;
                    addr = 0;
                    driver_state = DR_SKIP;
                end
                DR_SKIP: begin
                    skip_wr_en = 1;
                    skip_wr_addr = 4'(addr);
                    addr++;
                    if (addr == POSITIONS) driver_state = DR_GAP;
                end
                DR_GAP: driver_state = DR_START;
                DR_START: begin
                    deadline = $time + 250_000*CLOCK_PERIOD;
                    start = 1;
                    driver_state = DR_FIRST_LOAD;
                end
                DR_FIRST_LOAD: begin
                    if (starts != 1 || busy !== 1'b1 || load_req !== 1'b1)
                        $fatal(1,"P8-F %s start handshake t=%0t starts=%0d rst_n=%b state=%0d busy=%b load_req=%b",
                               VARIANT,$time,starts,rst_n,tile_state,busy,load_req);
                    $display("P8-F %s start accepted t=%0t first LOAD mask=%h",VARIANT,accepted,cfg_valid_positions);
                    cfg_valid_positions = '1;
                    driver_state = DR_WAIT;
                end
                DR_WAIT, DR_ACT: begin
                    // Start the first byte on the first falling edge of each
                    // subsequent LOAD. DR_FIRST_LOAD accounts for the initial gap.
                    if (done) begin
                        driver_state = DR_READ;
                    end else if (load_req) begin
                        if (driver_state == DR_WAIT) begin
                            act_bytes = load_act_req ? (ACT_REUSE ? WINDOW_BYTES : K) : 0;
                            wgt_words = load_weight_req ? K : 0;
                            addr = 0;
                        end
                        if (addr < act_bytes) begin
                            fmap_wr_en = 1;
                            fmap_wr_addr = 16'(addr);
                            fmap_wr_data = ACT_REUSE ? window_byte(load_m_addr,load_c_tile,addr)
                                                     : activation(active_tile,load_m_addr,load_c_tile,addr);
                            addr++;
                            driver_state = DR_ACT;
                        end else begin
                            // This gap is required even for a completely empty load.
                            addr = 0;
                            driver_state = DR_WEIGHT;
                        end
                    end
                end
                DR_WEIGHT: begin
                    if (addr < wgt_words) begin
                        weight_wr_en = 1;
                        weight_wr_addr = 16'(addr);
                        weight_wr_data = weight_word(active_tile.oc_base,load_c_tile,addr);
                        addr++;
                    end else begin
                        driver_state = DR_ACK;
                    end
                end
                DR_ACK: begin
                    if (load_req !== 1'b0)
                        $fatal(1,"P8-F %s unconsumed ack t=%0t",VARIANT,$time);
                    driver_state = DR_WAIT;
                end
                DR_READ: begin
                    out_rd_en = 1;
                    out_rd_addr = 16'(read_count/LANES);
                    out_rd_lane_sel = 3'(read_count%LANES);
                    if (read_count == POSITIONS*LANES-1) driver_state = DR_DRAIN;
                    #1;
                    check_previous(read_count/LANES,read_count%LANES,read_count,previous);
                end
                DR_DRAIN: driver_state = DR_CHECK;
                DR_CHECK: begin
                    if (out_rd_valid !== 1'b0 || out_rd_lane_valid !== 1'b0)
                        $fatal(1,"P8-F %s stale read response t=%0t",VARIANT,$time);
                    check_tile(elapsed,read_count,valid_lanes,last_result);
                    $display("P8-F %s checked cycles=%0d valid=%0d tail=%0d",
                             VARIANT,last_result.start_to_done,last_result.valid_reads,last_result.tail_reads);
                    tile_active = 0;
                    driver_state = DR_IDLE;
                    completed = 1;
                end
                default: $fatal(1,"P8-F %s invalid driver state t=%0t",VARIANT,$time);
            endcase
        end
    end

    task automatic check_corner_coverage;
        int y, x, oc;
        bit selected;
        for (int idx=0; idx<PLANE; idx++) begin
            y = idx/(SIDE*CHANNELS);
            x = (idx/CHANNELS)%SIDE;
            oc = idx%CHANNELS;
            selected = (y < TILE || y >= LAST_ORIGIN) && (x < TILE || x >= LAST_ORIGIN) &&
                       (oc < LANES || oc >= CHANNELS-LANES);
            if (seen[idx] != selected) $fatal(1,"P8-F %s HWC coverage mismatch at %0d",VARIANT,idx);
        end
    endtask
endmodule


module tb_fpga_system_top_p8f_layer3_1_tile_perf;
    import p8f_layer31_fixture::*;
    import p8f_layer31_tile_perf::*;
    logic clk=0;
    always #(CLOCK_PERIOD/2) clk=~clk;

    p8f_layer31_tile_case position_tile (
        .clk(clk), .shared_rst_n(1'b0), .launch(1'b0), .requested_tile('0), .completed(), .last_result()
    );
    p8f_layer31_tile_case #(.REUSE4(1)) weight_reuse_tile (
        .clk(clk), .shared_rst_n(1'b0), .launch(1'b0), .requested_tile('0), .completed(), .last_result()
    );
    p8f_layer31_tile_case #(.REUSE4(1), .ACT_REUSE(1)) window_reuse_tile (
        .clk(clk), .shared_rst_n(1'b0), .launch(1'b0), .requested_tile('0), .completed(), .last_result()
    );

    int csv;
    task automatic report(input string variant, input perf_t s);
        int predicted, load_delta, start_delta, wait_delta, send_delta, post_delta;
        $display("PERF P8-F %s start_to_done=%0d acks=%0d act_loads=%0d weight_loads=%0d weight_writes64=%0d activation_writes8=%0d pair_FEED=%0d empty_acks=%0d",
                 variant,s.start_to_done,s.load_acks,s.act_loads,s.weight_loads,s.weight_writes64,s.activation_writes8,s.pair_feeds,s.empty_acks);
        $display("P8-F %s LOAD=%0d START_K=%0d WAIT_K=%0d SEND_POST=%0d WAIT_POST=%0d",
                 variant,s.load_cycles,s.start_k_cycles,s.wait_k_cycles,s.send_post_cycles,s.wait_post_cycles);
        $fdisplay(csv,"%s,1,0,0,0,1,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,0,%0d,%0d,%0d,%0d,%0d,%0d",
                  variant,s.start_to_done,s.load_acks,s.act_loads,s.weight_loads,s.weight_writes64,
                  s.activation_writes8,s.pad_write8,s.pair_reqs,s.pair_feeds,s.pad_feed8,s.prefixes_checked,
                  s.final_acc_checked,s.post_values,s.sync_reads,s.empty_acks,s.load_cycles,s.start_k_cycles,
                  s.wait_k_cycles,s.send_post_cycles,s.wait_post_cycles);
        $fflush(csv);

        // Timing is measured above. Compare the model separately, even if a phase differs.
        predicted = int'(s.activation_writes8) + int'(s.weight_writes64) + 306*SEGMENTS + 97;
        load_delta = int'(s.load_cycles) - (int'(s.activation_writes8) + int'(s.weight_writes64) + 2*SEGMENTS + 1);
        start_delta = int'(s.start_k_cycles) - SEGMENTS;
        wait_delta = int'(s.wait_k_cycles) - 303*SEGMENTS;
        send_delta = int'(s.send_post_cycles) - POSITIONS;
        post_delta = int'(s.wait_post_cycles) - 5*POSITIONS;
        $display("P8-F %s model=%0d measured=%0d residual=%0d",variant,predicted,s.start_to_done,
                 int'(s.start_to_done)-predicted);
        if (load_delta != 0 || start_delta != 0 || wait_delta != 0 || send_delta != 0 || post_delta != 0)
            $warning("P8-F %s phase residuals LOAD=%0d START_K=%0d WAIT_K=%0d SEND_POST=%0d WAIT_POST=%0d",
                     variant,load_delta,start_delta,wait_delta,send_delta,post_delta);
    endtask

    task automatic compare(input string label, input perf_t before_run, after_run);
        int saved;
        saved = int'(before_run.start_to_done) - int'(after_run.start_to_done);
        $display("PERF P8-F %s saved=%0d reduction_pct=%0.4f speedup=%0.4f",
                 label,saved,100.0*saved/before_run.start_to_done,
                 real'(before_run.start_to_done)/real'(after_run.start_to_done));
    endtask

    initial begin
        string dir;
        perf_t a, b, c;
        int extra_cycles;
        if (!$value$plusargs("P7F_LAYER31_DATA_DIR=%s",dir)) dir="reference/p7f_layer3_1";
        load_vectors(dir);
        csv=$fopen("p8f_layer31_tile_perf.csv","w");
        if (!csv) $fatal(1,"P8-F cannot create performance CSV");
        $fdisplay(csv,"variant,conv,origin_y,origin_x,oc_base,pipelined_post,start_to_done,load_acks,act_loads,weight_loads,weight_writes64,activation_writes8,pad_write8,pair_req,pair_FEED,pad_feed8,prefix_int32,final_int32,post_values,sync_int8_reads,errors,empty_acks,load_cycles,start_k_cycles,wait_k_cycles,send_post_cycles,wait_post_cycles");

        position_tile.run_tile(a,'0);     report("position",a);
        weight_reuse_tile.run_tile(b,'0); report("reuse4",b);
        window_reuse_tile.run_tile(c,'0); report("window_reuse4",c);
        $fclose(csv);

        compare("A->B",a,b);
        compare("B->C",b,c);
        compare("A->C",a,c);
        extra_cycles = (int'(b.start_to_done)-int'(c.start_to_done))
                     - (int'(b.activation_writes8)-int'(c.activation_writes8));
        $display("P8-F B->C saved_minus_activation_write_delta=%0d",extra_cycles);
        $display("PASS: P8-F layer3.1.conv1 top-left Tile A/B/C, report=p8f_layer31_tile_perf.csv");
        $finish;
    end
endmodule
