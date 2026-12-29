`timescale 1ns / 1ps

// One host drives the three RTL variants in turn. Only the clock is exposed
// at the simulation top. All reference memories belong to this test instance.
module tb_p8f_layer31_8tiles;
    logic clk = 0;
    always #5 clk = ~clk;
    p8f_layer31_8tiles_test test (.clk(clk));
endmodule

module p8f_layer31_8tiles_test #(
    parameter bit FULL_LAYER = 0,
    parameter bit RESIDUAL_BLOCK = 0,
    parameter bit CONV2_8TILES = 0,
    parameter bit CONV2_BLOCK = 0,
    parameter int SCHED1 = -1,
    parameter int SCHED2 = -1,
    parameter bit CHAIN_MODE = 0
) (input logic clk);
    localparam int SIDE=14, CHANNELS=256, TILE=4, LANES=8, CHUNK_C=64;
    localparam int POSITIONS=TILE*TILE, CHUNKS=CHANNELS/CHUNK_C, K=9*CHUNK_C;
    localparam int PLANE=SIDE*SIDE*CHANNELS, WEIGHTS=9*CHANNELS*CHANNELS;
    localparam int SEGMENTS=POSITIONS*CHUNKS, PAIRS_PER_SEGMENT=K/2;
    localparam int WINDOW_COLS=TILE+2, WINDOW_BYTES=3*WINDOW_COLS*CHUNK_C;
    localparam int LAST_ORIGIN=((SIDE-1)/TILE)*TILE;
    localparam int GRID=(SIDE+TILE-1)/TILE, OC_GROUPS=CHANNELS/LANES;
    localparam int FULL_TILES=GRID*GRID*OC_GROUPS;
    localparam int TILES=FULL_LAYER ? FULL_TILES : 8;
    localparam bit GROUP_SWEEP=FULL_LAYER || CONV2_8TILES;
    // Explicit schedules select one block. The original comparison tops leave both unset.
    localparam bit SINGLE_BLOCK=(SCHED1 >= 0 || SCHED2 >= 0);
    localparam bit CHECK_SHORTCUT=CONV2_8TILES || CONV2_BLOCK || SINGLE_BLOCK;
    localparam string BLOCK_PREFIX = SINGLE_BLOCK ? (SCHED1 == 0 ? "A/" : SCHED1 == 1 ? "B/" : "C/") :
                                     CONV2_BLOCK ? "C/" : "";
    localparam int VALID_READS=FULL_LAYER ? PLANE : 2*(TILE+SIDE-LAST_ORIGIN)*(TILE+SIDE-LAST_ORIGIN)*LANES;
    localparam time CLOCK_PERIOD=10, TIMEOUT=250_000*CLOCK_PERIOD;
    localparam string REPORT=SINGLE_BLOCK ? "tiles.csv" :
                             CONV2_BLOCK ? "p8f_layer31_conv2_block.csv" :
                             CONV2_8TILES ? "p8f_layer31_conv2_8tiles.csv" :
                             RESIDUAL_BLOCK ? "p8f_layer31_block.csv" :
                             FULL_LAYER ? "p8f_layer31_conv1_full.csv" : "p8f_layer31_conv1_8tiles.csv";
    localparam string CYCLES_REPORT=CONV2_BLOCK ? "p8f_layer31_conv2_block_cycles.csv" :
                                    CONV2_8TILES ? "p8f_layer31_conv2_8tiles_cycles.csv" :
                                    RESIDUAL_BLOCK ? "p8f_layer31_block_cycles.csv" :
                                    "p8f_layer31_conv1_full_cycles.csv";
    localparam logic [2:0] LOAD=1, START_K=2, WAIT_K=3, SEND_POST=4, WAIT_POST=5;

    typedef struct packed {
        int y, x, oc_base;
    } tile_t;
    typedef struct packed {
        int unsigned start_cycle, last_readback_cycle;
        int unsigned start_to_done, load_acks, act_loads, weight_loads, empty_acks;
        int unsigned weight_writes64, activation_writes8, pad_write8;
        int unsigned pair_reqs, pair_feeds, pad_feed8;
        int unsigned prefixes_checked, final_acc_checked, post_values, sync_reads;
        int unsigned valid_reads, tail_reads, masked_nonzero_bytes;
        int unsigned nonzero_skip, shortcut_changes;
        int unsigned load_cycles, start_k_cycles, wait_k_cycles, send_post_cycles, wait_post_cycles;
    } perf_t;

    typedef struct packed {
        int unsigned tiles, starts, dones, sum_cycles, layer_cycles;
        int unsigned first_cycle, last_cycle;
        int unsigned weight_writes64, activation_writes8, feeds, acks, empty_acks;
        int unsigned valid_reads, tail_reads, prefixes, final_acc, masked;
        int unsigned nonzero_skip, shortcut_changes;
    } layer_t;

    typedef enum logic [3:0] {
        HOST_IDLE, HOST_RESET, HOST_SKIP, HOST_GAP, HOST_START, HOST_FIRST_LOAD,
        HOST_WAIT, HOST_ACT, HOST_WEIGHT, HOST_ACK, HOST_READ, HOST_DRAIN, HOST_CHECK
    } host_state_t;
    host_state_t host_state = HOST_IDLE;
    int id=0, group_id=CONV2_8TILES ? 2 : 0, layer=0;
    // Only the eight-Tile comparison shares a single preparation sweep.
    // Each full block owns its conv1 readback, even when all groups use C.
    wire preparing = CONV2_8TILES && layer == 0;
    wire [1:0] source_group = CONV2_8TILES ? 2'd2 : group_id[1:0];

    function automatic logic [1:0] schedule(input int l, v);
        if (SINGLE_BLOCK) return l == 0 ? SCHED1[1:0] : SCHED2[1:0];
        if (CONV2_BLOCK && l == 0) return 2'd2;
        if (RESIDUAL_BLOCK && !CONV2_BLOCK && l == 1) return 2'd0;
        return v[1:0];
    endfunction
    wire [1:0] variant_id = schedule(layer,group_id);
    wire [7:0] group_name = 8'h41 + (SINGLE_BLOCK ? variant_id : group_id);
    wire reuse4 = (variant_id != 0);
    wire joint_window = (variant_id == 2);
    tile_t active_tile;
    perf_t stats, position_results[0:TILES-1], reuse_results[0:TILES-1];
    perf_t fixed_layer_baseline[0:TILES-1];
    layer_t totals[0:1][0:2];
    bit seen[0:2][0:PLANE-1], final_seen[0:2][0:PLANE-1];
    logic signed [7:0] mid_actual[0:2][0:PLANE-1], final_actual[0:2][0:PLANE-1];
    int sums, starts, dones, posts;
    int seg_act_writes, seg_wgt_writes, seg_reqs, seg_feeds;
    bit prev_pair_req;
    time deadline, accepted, elapsed, first_start, last_read_edge;
    int csv;
    int addr, act_bytes, wgt_words, read_count, valid_lanes;
    logic signed [31:0] previous;
    logic rst_n = 0, start = 0;
    bit vectors_ready, chain_done;
    int chain_samples = 0, chain_tiles, chain_sum_cycles;
    wire ready = vectors_ready && !chain_done && (!CHAIN_MODE || chain_samples == PLANE);
    wire load_done = (host_state == HOST_ACK);
    logic [15:0] cfg_valid_positions;
    logic [255:0] channel_bias, channel_multiplier, skip_wr_data;
    logic fmap_wr_en = 0, weight_wr_en = 0, skip_wr_en = 0, out_rd_en = 0;
    logic [15:0] fmap_wr_addr, weight_wr_addr, out_rd_addr;
    logic [3:0] skip_wr_addr;
    logic [2:0] out_rd_lane_sel;
    logic [7:0] fmap_wr_data;
    logic [63:0] weight_wr_data;

    // P7-F stores both convolutions. The files use layer-major order.
    logic signed [7:0] gold_input[0:PLANE-1], weights[0:2*WEIGHTS-1];
    logic signed [7:0] chain_input[0:(CHAIN_MODE ? PLANE : 1)-1];
    bit input_seen[0:(CHAIN_MODE ? PLANE : 1)-1];
    logic signed [31:0] biases[0:2*CHANNELS-1], multipliers[0:2*CHANNELS-1];
    logic signed [31:0] prefixes[0:2*(CHUNKS-1)*PLANE-1];
    logic signed [31:0] accum[0:2*PLANE-1], golden[0:2*PLANE-1], tail_post[0:2*CHANNELS-1];

    task automatic accept_chain_sample(input int index, input logic signed [7:0] sample);
        if (!CHAIN_MODE || !vectors_ready || chain_done || index < 0 || index >= PLANE)
            $fatal(1,"P8-F invalid layer3.0 -> layer3.1 handoff index=%0d",index);
        if (input_seen[index] || index != chain_samples)
            $fatal(1,"P8-F duplicate or out-of-order layer3.0 -> layer3.1 index=%0d expected=%0d",
                   index,chain_samples);
        if ($isunknown(sample) || sample !== gold_input[index])
            $fatal(1,"P8-F layer3.0 -> layer3.1 index=%0d actual=%0d expected=%0d",
                   index,sample,gold_input[index]);
        chain_input[index] = sample;
        input_seen[index] = 1;
        chain_samples++;
    endtask

    function automatic logic signed [7:0] get_chain_sample(input int index);
        if (!CHAIN_MODE || !chain_done || index < 0 || index >= PLANE)
            $fatal(1,"P8-F layer3.1 output unavailable at index=%0d",index);
        if (!final_seen[group_id][index] || $isunknown(final_actual[group_id][index]))
            $fatal(1,"P8-F missing layer3.1 output index=%0d",index);
        return final_actual[group_id][index];
    endfunction

    function automatic logic signed [7:0] block_input(input int index);
        if (!CHAIN_MODE) return gold_input[index];
        if (!input_seen[index]) $fatal(1,"P8-F missing live layer3.1 input index=%0d",index);
        return chain_input[index];
    endfunction

    function automatic int open_vector(input string dir, name);
        int fd;
        fd = $fopen({dir,"/",name,".mem"},"r");
        if (fd == 0) $fatal(1,"P8-F cannot open %s/%s.mem",dir,name);
        return fd;
    endfunction

    function automatic logic [31:0] read_word(input int fd, index);
        logic [31:0] value;
        if ($fscanf(fd,"%h",value) != 1 || $isunknown(value))
            $fatal(1,"P8-F malformed vector at index %0d",index);
        return value;
    endfunction

    initial begin : read_inputs
        string dir;
        int fd;
        if (CHAIN_MODE) begin
            if (!SINGLE_BLOCK) $fatal(1,"P8-F chain requires explicit layer schedules");
            if (!$value$plusargs("P7M_LAYER31_DATA_DIR=%s",dir)) dir = "reference/p7m_layer3/layer3_1";
        end else if (!$value$plusargs("P7F_LAYER31_DATA_DIR=%s",dir)) dir = "reference/p7f_layer3_1";
        if (SINGLE_BLOCK && (!RESIDUAL_BLOCK || CONV2_BLOCK || CONV2_8TILES ||
                             SCHED1 < 0 || SCHED1 > 2 || SCHED2 < 0 || SCHED2 > 2))
            $fatal(1,"P8-F invalid standalone block parameters");
        if (CONV2_BLOCK && !RESIDUAL_BLOCK) $fatal(1,"P8-F conv2 block requires residual block mode");
        if (RESIDUAL_BLOCK && !FULL_LAYER) $fatal(1,"P8-F block requires full HWC coverage");
        if (CONV2_8TILES && FULL_LAYER) $fatal(1,"P8-F conv2 comparison requires the eight-Tile sweep");
        $display("P8-F %0d tiles per group: loading %s vectors from %s",
                 RESIDUAL_BLOCK ? 2*TILES : TILES,CHAIN_MODE ? "P7-M" : "P7-F",dir);
        if (CONV2_8TILES)
            $display("P8-F conv2: preparing one full conv1 C readback (%0d tiles) before timing A/B/C",FULL_TILES);
        if (CONV2_BLOCK)
            $display("P8-F conv2 block: C/A, C/B, C/C with independent conv1 C readback per group");
        fd = open_vector(dir,"input");
        for (int i=0; i<PLANE; i++) gold_input[i] = read_word(fd,i);
        $fclose(fd);
        fd = open_vector(dir,"weights");
        for (int i=0; i<2*WEIGHTS; i++) weights[i] = read_word(fd,i);
        $fclose(fd);
        fd = open_vector(dir,"biases");
        for (int i=0; i<2*CHANNELS; i++) biases[i] = read_word(fd,i);
        $fclose(fd);
        fd = open_vector(dir,"multipliers");
        for (int i=0; i<2*CHANNELS; i++) multipliers[i] = read_word(fd,i);
        $fclose(fd);
        fd = open_vector(dir,"prefix");
        for (int i=0; i<2*(CHUNKS-1)*PLANE; i++) prefixes[i] = read_word(fd,i);
        $fclose(fd);
        fd = open_vector(dir,"acc");
        for (int i=0; i<2*PLANE; i++) accum[i] = read_word(fd,i);
        $fclose(fd);
        fd = open_vector(dir,"output");
        for (int i=0; i<2*PLANE; i++) golden[i] = read_word(fd,i);
        $fclose(fd);
        fd = open_vector(dir,"tail");
        for (int i=0; i<2*CHANNELS; i++) tail_post[i] = read_word(fd,i);
        $fclose(fd);
        $display("P8-F vectors ready");
        csv = $fopen(REPORT,"w");
        if (!csv) $fatal(1,"P8-F cannot create %s",REPORT);
        if (RESIDUAL_BLOCK) begin
            $fwrite(csv,"%s",{"group,layer,tile,origin_y,origin_x,oc_base,start_cycle,start_to_done,last_readback_cycle,",
                             "weight_writes64,activation_writes8,pad_write8,pad_feed8,pair_FEED,empty_acks,",
                             "masked_nonzero8,prefix_int32,final_int32,sync_reads,valid_reads,tail_reads"});
            if (CONV2_BLOCK || SINGLE_BLOCK) $fwrite(csv,",nonzero_skip,shortcut_changes");
            if (SINGLE_BLOCK) $fwrite(csv,",load_acks");
            $fdisplay(csv,"");
        end else begin
            $fwrite(csv,"%s",{"tile,origin_y,origin_x,oc_base,a_cycles,b_cycles,c_cycles,saved_ab,saved_bc,saved_ac,",
                               "a_weight_writes64,b_weight_writes64,c_weight_writes64,",
                               "a_activation_writes8,b_activation_writes8,c_activation_writes8,",
                               "a_pad_write8,b_pad_write8,c_pad_write8,pad_feed8,pair_FEED,c_empty_acks,",
                               "c_masked_nonzero8,valid_reads,tail_reads,prefix_int32,final_int32"});
            if (GROUP_SWEEP)
                $fwrite(csv,",a_start,a_last_readback,b_start,b_last_readback,c_start,c_last_readback");
            if (CONV2_8TILES) $fwrite(csv,",nonzero_skip,shortcut_changes");
            $fdisplay(csv,"");
        end
        $fflush(csv);
        for (int l=0; l<2; l++)
            for (int v=0; v<3; v++) totals[l][v] = '0;
        vectors_ready = 1;
    end

    function automatic tile_t tile_at(input int index);
        tile_t loc;
        if (FULL_LAYER || preparing) begin
            loc.y = (index/(GRID*OC_GROUPS))*TILE;
            loc.x = ((index/OC_GROUPS)%GRID)*TILE;
            loc.oc_base = (index%OC_GROUPS)*LANES;
        end else begin
            loc.y = (index/4)*LAST_ORIGIN;
            loc.x = ((index/2)%2)*LAST_ORIGIN;
            loc.oc_base = (index%2)*(CHANNELS-LANES);
        end
        return loc;
    endfunction

    function automatic bit valid_m(input int m);
        return active_tile.y + m/TILE < SIDE && active_tile.x + m%TILE < SIDE;
    endfunction

    function automatic int output_idx(input int m, lane);
        return ((active_tile.y + m/TILE)*SIDE + active_tile.x + m%TILE)*CHANNELS
               + active_tile.oc_base + lane;
    endfunction

    function automatic logic [255:0] shortcut_word(input int m);
        logic [255:0] word;
        word = '0;
        if (layer == 1 && valid_m(m)) begin
            for (int lane=0; lane<LANES; lane++)
                word[lane*32 +: 32] = int'($signed(block_input(output_idx(m,lane))));
        end
        return word;
    endfunction

    function automatic logic [7:0] feature_byte(input int idx);
        if (layer == 0) return block_input(idx);
        if (!seen[source_group][idx])
            $fatal(1,"P8-F %c conv2 missing conv1 HWC index %0d",group_name,idx);
        return mid_actual[source_group][idx];
    endfunction

    // The raw BRAM window can include in-image pixels beside an invalid center.
    function automatic logic [7:0] raw_activation(input int m, ct, k);
        int y, x, idx;
        y = active_tile.y + m/TILE + k/(3*CHUNK_C) - 1;
        x = active_tile.x + m%TILE + (k/CHUNK_C)%3 - 1;
        if (y < 0 || x < 0 || y >= SIDE || x >= SIDE) return 8'd0;
        idx = (y*SIDE+x)*CHANNELS + ct*CHUNK_C + k%CHUNK_C;
        return feature_byte(idx);
    endfunction

    function automatic logic [7:0] activation(input int m, ct, k);
        if (!valid_m(m)) return 8'd0;
        return raw_activation(m,ct,k);
    endfunction

    function automatic logic [63:0] weight_word(input int oc_base, ct, k);
        int base;
        base = layer*WEIGHTS + ((k/CHUNK_C)*CHANNELS + ct*CHUNK_C + k%CHUNK_C)*CHANNELS + oc_base;
        for (int lane=0; lane<LANES; lane++)
            weight_word[lane*8 +: 8] = weights[base+lane];
    endfunction

    function automatic logic signed [31:0] expected_sum(input int m, ct, lane);
        int idx;
        if (!valid_m(m)) return 32'sd0;
        idx = output_idx(m,lane);
        if (ct == CHUNKS-1) return accum[layer*PLANE+idx];
        return prefixes[(layer*(CHUNKS-1)+ct)*PLANE+idx];
    endfunction

    function automatic logic signed [31:0] expected_output(input int m, lane);
        if (!valid_m(m)) return tail_post[layer*CHANNELS + active_tile.oc_base + lane];
        return golden[layer*PLANE + output_idx(m,lane)];
    endfunction
    // Fixed DUT instances. Probe the same variant that receives the host traffic.
    wire load_req_by_group[0:2];
    wire load_req = load_req_by_group[variant_id];
    wire load_act_req_by_group[0:2];
    wire load_act_req = load_act_req_by_group[variant_id];
    wire load_weight_req_by_group[0:2];
    wire load_weight_req = load_weight_req_by_group[variant_id];
    wire busy_by_group[0:2];
    wire busy = busy_by_group[variant_id];
    wire done_by_group[0:2];
    wire done = done_by_group[variant_id];
    wire any_overflow_by_group[0:2];
    wire any_overflow = any_overflow_by_group[variant_id];
    wire out_rd_valid_by_group[0:2];
    wire out_rd_valid = out_rd_valid_by_group[variant_id];
    wire out_rd_lane_valid_by_group[0:2];
    wire out_rd_lane_valid = out_rd_lane_valid_by_group[variant_id];
    wire signed [31:0] out_rd_data_by_group[0:2];
    wire signed [31:0] out_rd_data = out_rd_data_by_group[variant_id];
    wire [3:0] load_m_addr_by_group[0:2];
    wire [3:0] load_m_addr = load_m_addr_by_group[variant_id];
    wire [1:0] load_c_tile_by_group[0:2];
    wire [1:0] load_c_tile = load_c_tile_by_group[variant_id];
    wire sum_valid_by_group[0:2];
    wire sum_valid = sum_valid_by_group[variant_id];
    wire [255:0] sum_data_by_group[0:2];
    wire [255:0] sum_data = sum_data_by_group[variant_id];
    wire [2:0] tile_state_by_group[0:2];
    wire [2:0] tile_state = tile_state_by_group[variant_id];
    wire [1:0] act_banks_by_group[0:2];
    wire [1:0] act_banks = act_banks_by_group[variant_id];
    wire [1:0] wgt_banks_by_group[0:2];
    wire [1:0] wgt_banks = wgt_banks_by_group[variant_id];
    wire [15:0] act_bank_wr_addr_by_group[0:2];
    wire [15:0] act_bank_wr_addr = act_bank_wr_addr_by_group[variant_id];
    wire [15:0] wgt_bank_wr_addr_by_group[0:2];
    wire [15:0] wgt_bank_wr_addr = wgt_bank_wr_addr_by_group[variant_id];
    wire [15:0] act_pair_addr_by_group[0:2];
    wire [15:0] act_pair_addr = act_pair_addr_by_group[variant_id];
    wire pair_req_by_group[0:2];
    wire pair_req = pair_req_by_group[variant_id];
    wire feed_valid_by_group[0:2];
    wire feed_valid = feed_valid_by_group[variant_id];
    wire [15:0] fetch_k_by_group[0:2];
    wire [15:0] fetch_k = fetch_k_by_group[variant_id];
    wire [15:0] feed_k_by_group[0:2];
    wire [15:0] feed_k = feed_k_by_group[variant_id];
    wire act_rsp_valid_by_group[0:2];
    wire act_rsp_valid = act_rsp_valid_by_group[variant_id];
    wire [1:0] wgt_rsp_valid_by_group[0:2];
    wire [1:0] wgt_rsp_valid = wgt_rsp_valid_by_group[variant_id];
    wire [15:0] raw_pair_by_group[0:2];
    wire [15:0] raw_pair = raw_pair_by_group[variant_id];
    wire [15:0] act_pair_by_group[0:2];
    wire [15:0] act_pair = act_pair_by_group[variant_id];
    wire [127:0] wgt_pair_by_group[0:2];
    wire [127:0] wgt_pair = wgt_pair_by_group[variant_id];
    wire [7:0] post_valid_by_group[0:2];
    wire [7:0] post_valid = post_valid_by_group[variant_id];
    wire [255:0] post_data_by_group[0:2];
    wire [255:0] post_data = post_data_by_group[variant_id];
    wire clear_pipe_by_group[0:2];
    wire clear_pipe = clear_pipe_by_group[variant_id];
    wire clear_acc_by_group[0:2];
    wire clear_acc = clear_acc_by_group[variant_id];
    wire [1:0] wgt_read_en_by_group[0:2];
    wire [1:0] wgt_read_en = wgt_read_en_by_group[variant_id];
    wire [15:0] wgt_read_addr0_by_group[0:2];
    wire [15:0] wgt_read_addr0 = wgt_read_addr0_by_group[variant_id];
    wire [15:0] wgt_read_addr1_by_group[0:2];
    wire [15:0] wgt_read_addr1 = wgt_read_addr1_by_group[variant_id];
    wire [63:0] pe_act_by_group[0:2];
    wire [63:0] pe_act = pe_act_by_group[variant_id];
    wire [127:0] pe_weight_by_group[0:2];
    wire [127:0] pe_weight = pe_weight_by_group[variant_id];
    wire [255:0] skip_value_by_group[0:2];
    wire [255:0] skip_value = skip_value_by_group[variant_id];

    for (genvar v=0; v<3; v++) begin : variant
        wire enabled = rst_n && (variant_id == v);
        wire load_req, load_act_req, load_weight_req, busy, done, any_overflow, out_rd_valid, out_rd_lane_valid, sum_valid;
        wire [3:0] load_m_addr;
        wire [1:0] load_c_tile;
        wire signed [31:0] out_rd_data;
        wire [255:0] sum_data;
        if (v == 0) begin : impl
            fpga_system_top_p8f_layer3_1_position_tile dut (
                .rst_n(enabled), .cfg_mode(2'd2), .skip_wr_data(skip_wr_data),
                .start(enabled && start), .load_done(enabled && load_done),
                .fmap_wr_en(enabled && fmap_wr_en), .weight_wr_en(enabled && weight_wr_en),
                .skip_wr_en(enabled && skip_wr_en), .out_rd_en(enabled && out_rd_en), .*
            );
            assign load_act_req = load_req;
            assign load_weight_req = load_req;
            assign sum_valid = dut.k_done;
            assign sum_data = dut.k_result_packed;
            assign wgt_read_addr0_by_group[v] = dut.u_weight.bank_rd_addr[0];
            assign wgt_read_addr1_by_group[v] = dut.u_weight.bank_rd_addr[1];
            assign skip_value_by_group[v] = dut.skip_mem[load_m_addr];
        end else begin : impl
            fpga_system_top_p8f_layer3_1_reuse4_tile #(
                .ACT_REUSE(v == 2), .MASK_TAIL_CENTERS(v == 2)
            ) dut (
                .rst_n(enabled), .cfg_mode(2'd2), .skip_wr_data(skip_wr_data),
                .start(enabled && start), .load_done(enabled && load_done),
                .fmap_wr_en(enabled && fmap_wr_en), .weight_wr_en(enabled && weight_wr_en),
                .skip_wr_en(enabled && skip_wr_en), .out_rd_en(enabled && out_rd_en), .*
            );
            assign sum_valid = dut.sum_wr_en;
            assign sum_data = dut.next_sum;
            assign wgt_read_addr0_by_group[v] = dut.u_weight.bank_rd_addr[0];
            assign wgt_read_addr1_by_group[v] = dut.u_weight.bank_rd_addr[1];
            assign skip_value_by_group[v] = dut.skip_mem[load_m_addr];
        end

        assign load_req_by_group[v] = load_req;
        assign load_act_req_by_group[v] = load_act_req;
        assign load_weight_req_by_group[v] = load_weight_req;
        assign busy_by_group[v] = busy;
        assign done_by_group[v] = done;
        assign any_overflow_by_group[v] = any_overflow;
        assign out_rd_valid_by_group[v] = out_rd_valid;
        assign out_rd_lane_valid_by_group[v] = out_rd_lane_valid;
        assign out_rd_data_by_group[v] = out_rd_data;
        assign load_m_addr_by_group[v] = load_m_addr;
        assign load_c_tile_by_group[v] = load_c_tile;
        assign sum_valid_by_group[v] = sum_valid;
        assign sum_data_by_group[v] = sum_data;
        assign tile_state_by_group[v] = impl.dut.state;
        assign act_banks_by_group[v] = impl.dut.u_activation.bank_wr_en;
        assign wgt_banks_by_group[v] = impl.dut.u_weight.bank_wr_en;
        assign act_bank_wr_addr_by_group[v] = impl.dut.u_activation.bank_wr_addr;
        assign wgt_bank_wr_addr_by_group[v] = impl.dut.u_weight.bank_wr_addr;
        assign act_pair_addr_by_group[v] = impl.dut.u_activation.rd_addr;
        assign pair_req_by_group[v] = impl.dut.pair_req_en;
        assign feed_valid_by_group[v] = impl.dut.feed_valid;
        assign fetch_k_by_group[v] = impl.dut.fetch_k_base;
        assign feed_k_by_group[v] = impl.dut.k_base;
        assign act_rsp_valid_by_group[v] = impl.dut.act_valid;
        assign wgt_rsp_valid_by_group[v] = impl.dut.wgt_rsp_valid;
        assign raw_pair_by_group[v] = impl.dut.u_activation.rd_data;
        assign act_pair_by_group[v] = impl.dut.act_pair_packed;
        assign wgt_pair_by_group[v] = impl.dut.wgt_pair_packed;
        assign post_valid_by_group[v] = impl.dut.post_valid;
        assign post_data_by_group[v] = impl.dut.post_data;
        assign clear_pipe_by_group[v] = impl.dut.clear_pipe;
        assign clear_acc_by_group[v] = impl.dut.clear_acc;
        assign wgt_read_en_by_group[v] = impl.dut.u_weight.bank_rd_en;
        assign pe_act_by_group[v] = impl.dut.act_in_packed;
        assign pe_weight_by_group[v] = impl.dut.wgt_pair_in_packed;
    end

    function automatic bit is_padding(input int y, x);
        return y < 0 || y >= SIDE || x < 0 || x >= SIDE;
    endfunction

    function automatic bit kernel_padding(input int m, k);
        return !valid_m(m) ||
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
        return feature_byte((y*SIDE+x)*CHANNELS+ci);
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
        // Reset the monitor at the new Tile boundary. The full-layer DUT
        // stays out of reset across its consecutive Tiles.
        if (!rst_n || (host_state == HOST_SKIP && addr == 0)) begin
            if (rst_n && (busy || done || load_req || feed_valid || sum_valid ||
                          post_valid !== 8'h00 || out_rd_valid))
                $fatal(1,"P8-F %c activity before tile=%0d t=%0t",group_name,id,$time);
            stats = '0;
            sums = 0; starts = 0; dones = 0; posts = 0;
            seg_act_writes = 0; seg_wgt_writes = 0; seg_reqs = 0; seg_feeds = 0;
            prev_pair_req = 0;
        end else begin
            // Derive the expected segment from completed sums, independently of DUT requests.
            m = reuse4 ? (sums/(TILE*CHUNKS))*TILE + sums%TILE : sums/CHUNKS;
            ct = reuse4 ? (sums/TILE)%CHUNKS : sums%CHUNKS;
            act_bytes = joint_window ? ((m%TILE == 0) ? WINDOW_BYTES : 0) : K;
            wgt_words = (!reuse4 || m%TILE == 0) ? K : 0;
            if (starts == 0 && $time >= deadline)
                $fatal(1,"P8-F %c start timeout t=%0t rst_n=%b skip_en=%b skip_addr=%0d mask=%h",
                       group_name,$time,rst_n,skip_wr_en,skip_wr_addr,cfg_valid_positions);
            if ($time >= deadline)
                $fatal(1,"P8-F %c timeout row=%0d slot=%0d ct=%0d acks=%0d t=%0t",
                       group_name,load_m_addr/TILE,load_m_addr%TILE,load_c_tile,stats.load_acks,$time);
            if ($isunknown({load_done,load_req,load_act_req,load_weight_req,busy,done,pair_req,
                            feed_valid,sum_valid,tile_state}) || any_overflow !== 1'b0)
                $fatal(1,"P8-F %c invalid control or overflow row=%0d slot=%0d ct=%0d t=%0t",
                       group_name,m/TILE,m%TILE,ct,$time);
            if (load_req && (sums >= SEGMENTS || load_m_addr !== 4'(m) || load_c_tile !== 2'(ct) ||
                             load_act_req !== (act_bytes != 0) || load_weight_req !== (wgt_words != 0)))
                $fatal(1,"P8-F %c bad request expected M=%0d C=%0d got M=%0d C=%0d act=%b wgt=%b t=%0t",
                       group_name,m,ct,load_m_addr,load_c_tile,load_act_req,load_weight_req,$time);
            if (start) begin
                if (busy || done || starts != 0 || $isunknown(cfg_valid_positions))
                    $fatal(1,"P8-F %c illegal start t=%0t",group_name,$time);
                accepted = $time;
                // Only the residual block spans both layers on a single clock origin.
                if (GROUP_SWEEP && id == 0 && (!RESIDUAL_BLOCK || layer == 0)) first_start = accepted;
                starts++;
            end
            if (done) begin
                if (starts != 1 || dones != 0 || sums != SEGMENTS || posts != POSITIONS)
                    $fatal(1,"P8-F %c early or duplicate done sums=%0d posts=%0d t=%0t",group_name,sums,posts,$time);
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
                $fatal(1,"P8-F %c BRAM write-enable mismatch row=%0d slot=%0d ct=%0d act_addr=%0d act_bank=%b wgt_addr=%0d wgt_bank=%b t=%0t",
                       group_name,m/TILE,m%TILE,ct,fmap_wr_addr,act_banks,weight_wr_addr,wgt_banks,$time);
            if (|act_banks) begin
                if (!load_act_req || seg_act_writes >= act_bytes ||
                    fmap_wr_addr !== 16'(seg_act_writes) || act_bank_wr_addr !== 16'(seg_act_writes/2))
                    $fatal(1,"P8-F %c activation write row=%0d slot=%0d ct=%0d addr=%0d bank_addr=%0d expected=%0d t=%0t",
                           group_name,m/TILE,m%TILE,ct,fmap_wr_addr,act_bank_wr_addr,seg_act_writes,$time);
                if (joint_window ? window_padding(m,seg_act_writes) : kernel_padding(m,seg_act_writes)) begin
                    if (fmap_wr_data !== 8'd0)
                        $fatal(1,"P8-F %c nonzero padding write row=%0d slot=%0d ct=%0d addr=%0d got=%h t=%0t",
                               group_name,m/TILE,m%TILE,ct,fmap_wr_addr,fmap_wr_data,$time);
                    stats.pad_write8++;
                end
                seg_act_writes++;
                stats.activation_writes8++;
            end
            if (|wgt_banks) begin
                if (!load_weight_req || seg_wgt_writes >= wgt_words ||
                    weight_wr_addr !== 16'(seg_wgt_writes) || wgt_bank_wr_addr !== 16'(seg_wgt_writes/2))
                    $fatal(1,"P8-F %c weight write row=%0d slot=%0d ct=%0d addr=%0d bank_addr=%0d expected=%0d t=%0t",
                           group_name,m/TILE,m%TILE,ct,weight_wr_addr,wgt_bank_wr_addr,seg_wgt_writes,$time);
                seg_wgt_writes++;
                stats.weight_writes64++;
            end
            if (load_done) begin
                if (starts != 1 || !load_req || fmap_wr_en || weight_wr_en || stats.load_acks != sums ||
                    load_m_addr !== 4'(m) || load_c_tile !== 2'(ct) ||
                    seg_act_writes != act_bytes || seg_wgt_writes != wgt_words)
                    $fatal(1,"P8-F %c ack row=%0d slot=%0d ct=%0d act=%0d/%0d wgt=%0d/%0d req=%b starts=%0d t=%0t",
                           group_name,m/TILE,m%TILE,ct,seg_act_writes,act_bytes,seg_wgt_writes,wgt_words,load_req,starts,$time);
                if (stats.load_acks == 0 && (!GROUP_SWEEP || id == 0))
                    $display("P8-F %c first ack tile=%0d act=%0d wgt=%0d t=%0t",group_name,id,seg_act_writes,seg_wgt_writes,$time);
                stats.load_acks++;
                if (seg_act_writes != 0) stats.act_loads++;
                if (seg_wgt_writes != 0) stats.weight_loads++;
                if (seg_act_writes == 0 && seg_wgt_writes == 0) stats.empty_acks++;
                seg_act_writes = 0;
                seg_wgt_writes = 0;
            end

            // A clears the accumulator on the first chunk. B/C clear it on every segment.
            if (clear_pipe !== (pair_req && seg_reqs == 0) ||
                clear_acc !== (clear_pipe && (reuse4 || ct == 0)))
                $fatal(1,"P8-F %c bad PE clear row=%0d slot=%0d ct=%0d pipe=%b acc=%b t=%0t",
                       group_name,m/TILE,m%TILE,ct,clear_pipe,clear_acc,$time);
            if (feed_valid !== prev_pair_req || act_rsp_valid !== prev_pair_req ||
                wgt_rsp_valid !== {2{prev_pair_req}})
                $fatal(1,"P8-F %c pair latency row=%0d slot=%0d ct=%0d k=%0d expected=%b feed=%b act=%b wgt=%b t=%0t",
                       group_name,m/TILE,m%TILE,ct,feed_k,prev_pair_req,feed_valid,act_rsp_valid,wgt_rsp_valid,$time);
            prev_pair_req = pair_req;
            if (pair_req) begin
                k = 2 * seg_reqs;
                want_addr = k / 2;
                if (joint_window)
                    want_addr = ((k/(3*CHUNK_C))*WINDOW_COLS + m%TILE + (k/CHUNK_C)%3)
                                * (CHUNK_C/2) + (k%CHUNK_C)/2;
                if (sums >= SEGMENTS || stats.load_acks != sums+1 || seg_reqs >= PAIRS_PER_SEGMENT ||
                    load_m_addr !== 4'(m) || load_c_tile !== 2'(ct) ||
                    fetch_k !== 16'(k) || act_pair_addr !== 16'(want_addr) ||
                    wgt_read_en !== 2'b11 ||
                    wgt_read_addr0 !== 16'(k/2) ||
                    wgt_read_addr1 !== 16'(k/2))
                    $fatal(1,"P8-F %c request row=%0d slot=%0d ct=%0d k=%0d expected_k=%0d act_addr=%0d expected_addr=%0d t=%0t",
                           group_name,m/TILE,m%TILE,ct,fetch_k,k,act_pair_addr,want_addr,$time);
                seg_reqs++;
                stats.pair_reqs++;
            end
            if (feed_valid) begin
                k = 2 * seg_feeds;
                if (seg_feeds >= PAIRS_PER_SEGMENT || feed_k !== 16'(k))
                    $fatal(1,"P8-F %c FEED sequence row=%0d slot=%0d ct=%0d k=%0d expected_k=%0d t=%0t",
                           group_name,m/TILE,m%TILE,ct,feed_k,k,$time);
                want_act = {activation(m,ct,k+1),activation(m,ct,k)};
                want_wgt = {weight_word(active_tile.oc_base,ct,k+1),weight_word(active_tile.oc_base,ct,k)};
                if ($isunknown({want_act,want_wgt}) || act_pair !== want_act || wgt_pair !== want_wgt)
                    $fatal(1,"P8-F %c FEED data row=%0d slot=%0d ct=%0d k=%0d act=%h/%h wgt=%h/%h t=%0t",
                           group_name,m/TILE,m%TILE,ct,k,act_pair,want_act,wgt_pair,want_wgt,$time);
                if (joint_window && !valid_m(m)) begin
                    // Check the unmasked BRAM pair separately from the zero pair sent to the PE.
                    want_raw = {raw_activation(m,ct,k+1),raw_activation(m,ct,k)};
                    if ($isunknown(want_raw) || raw_pair !== want_raw)
                        $fatal(1,"P8-F %c tail BRAM row=%0d slot=%0d ct=%0d k=%0d got=%h expected=%h t=%0t",
                               group_name,m/TILE,m%TILE,ct,k,raw_pair,want_raw,$time);
                    if (raw_pair[7:0] != 0) stats.masked_nonzero_bytes++;
                    if (raw_pair[15:8] != 0) stats.masked_nonzero_bytes++;
                end
                want_pe = '0;
                want_pe[(k%LANES)*8 +: 16] = want_act;
                if (pe_act !== want_pe || pe_weight !== want_wgt)
                    $fatal(1,"P8-F %c PE input row=%0d slot=%0d ct=%0d k=%0d act=%h/%h wgt=%h/%h t=%0t",
                           group_name,m/TILE,m%TILE,ct,k,pe_act,want_pe,
                           pe_weight,want_wgt,$time);
                if (kernel_padding(m,k)) stats.pad_feed8++;
                if (kernel_padding(m,k+1)) stats.pad_feed8++;
                seg_feeds++;
                stats.pair_feeds++;
            end

            if (sum_valid) begin
                if (sums >= SEGMENTS || stats.load_acks != sums+1 ||
                    load_m_addr !== 4'(m) || load_c_tile !== 2'(ct) ||
                    seg_reqs != PAIRS_PER_SEGMENT || seg_feeds != PAIRS_PER_SEGMENT)
                    $fatal(1,"P8-F %c sum destination or pair count row=%0d slot=%0d ct=%0d reqs=%0d feeds=%0d t=%0t",
                           group_name,m/TILE,m%TILE,ct,seg_reqs,seg_feeds,$time);
                for (int lane=0; lane<LANES; lane++) begin
                    want = expected_sum(m,ct,lane);
                    if ($isunknown(want) || sum_data[lane*32 +: 32] !== want)
                        $fatal(1,"P8-F %c INT32 row=%0d slot=%0d ct=%0d lane=%0d got=%0d expected=%0d t=%0t",
                               group_name,m/TILE,m%TILE,ct,lane,$signed(sum_data[lane*32 +: 32]),want,$time);
                end
                if (ct == CHUNKS-1) stats.final_acc_checked += LANES;
                else stats.prefixes_checked += LANES;
                seg_reqs = 0;
                seg_feeds = 0;
                sums++;
            end
            if (post_valid !== 8'h00) begin
                // The reuse schedule sends a whole row to post only after its last chunk.
                post_segments = reuse4 ? (posts/TILE+1)*TILE*CHUNKS : (posts+1)*CHUNKS;
                if (post_valid !== 8'hff || posts >= POSITIONS || load_m_addr !== 4'(posts) ||
                    sums != post_segments || skip_value !== shortcut_word(posts))
                    $fatal(1,"P8-F %c invalid post M=%0d expected_M=%0d lane_valid=%h t=%0t",
                           group_name,load_m_addr,posts,post_valid,$time);
                for (int lane=0; lane<LANES; lane++) begin
                    if (CHECK_SHORTCUT && layer == 1 && skip_value[lane*32 +: 32] != 0)
                        stats.nonzero_skip++;
                    want = expected_output(posts,lane);
                    if ($isunknown(want) || post_data[lane*32 +: 32] !== want)
                        $fatal(1,"P8-F %c post row=%0d slot=%0d lane=%0d got=%0d expected=%0d t=%0t",
                               group_name,posts/TILE,posts%TILE,lane,$signed(post_data[lane*32 +: 32]),want,$time);
                end
                posts++;
                stats.post_values += LANES;
            end
        end
    end

    task automatic check_previous(input int m, lane);
        if (out_rd_valid !== (read_count!=0) || out_rd_lane_valid !== (read_count!=0) ||
            (read_count!=0 && out_rd_data !== previous))
            $fatal(1,"P8-F %c asynchronous read row=%0d slot=%0d lane=%0d t=%0t",
                   group_name,m/TILE,m%TILE,lane,$time);
    endtask

    // Count outputs changed by the identity path. Recompute the Q24 branch
    // before residual addition, using the checked accumulator and layer-2 parameters.
    function automatic logic signed [31:0] branch_only(input int idx);
        int channel;
        logic signed [63:0] biased, product, rounded;
        channel = CHANNELS + idx%CHANNELS;
        biased = accum[PLANE+idx];
        biased = biased + biases[channel];
        product = biased * multipliers[channel];
        rounded = (product + 64'sd8388608 - (product < 0 ? 64'sd1 : 64'sd0)) >>> 24;
        if (rounded < 0) return 32'sd0;
        if (rounded > 127) return 32'sd127;
        return rounded[31:0];
    endfunction

    task automatic check_read(input int m, lane);
        int idx;
        logic signed [31:0] want;
        want=expected_output(m,lane);
        if ($isunknown(want) || out_rd_valid !== 1'b1 || out_rd_lane_valid !== 1'b1 || out_rd_data !== want)
            $fatal(1,"P8-F %c read row=%0d slot=%0d lane=%0d got=%0d expected=%0d t=%0t",
                   group_name,m/TILE,m%TILE,lane,out_rd_data,want,$time);
        if (valid_m(m)) begin
            idx = output_idx(m,lane);
            if ((RESIDUAL_BLOCK || CONV2_8TILES) && (out_rd_data < 0 || out_rd_data > 127))
                $fatal(1,"P8-F %c conv%0d invalid ReLU INT8 at %0d",group_name,layer+1,idx);
            if (layer == 0) begin
                if (seen[group_id][idx]) $fatal(1,"P8-F %c duplicate conv1 HWC index %0d",group_name,idx);
                seen[group_id][idx] = 1;
                if (RESIDUAL_BLOCK || CONV2_8TILES) mid_actual[group_id][idx] = out_rd_data[7:0];
            end else begin
                if (final_seen[group_id][idx]) $fatal(1,"P8-F %c duplicate conv2 HWC index %0d",group_name,idx);
                final_seen[group_id][idx] = 1;
                final_actual[group_id][idx] = out_rd_data[7:0];
                if (CHECK_SHORTCUT && out_rd_data !== branch_only(idx)) stats.shortcut_changes++;
            end
            stats.valid_reads++;
        end else stats.tail_reads++;
    endtask

    task automatic check_tile;
        int cycles, expected_act_loads, expected_wgt_loads;
        expected_act_loads = joint_window ? SEGMENTS/TILE : SEGMENTS;
        expected_wgt_loads = reuse4 ? SEGMENTS/TILE : SEGMENTS;
        if (elapsed == 0 || elapsed % CLOCK_PERIOD != 0)
            $fatal(1,"P8-F %c done off clock grid t=%0t",group_name,$time);
        if (starts != 1 || dones != 1 || sums != SEGMENTS || stats.load_acks != SEGMENTS ||
            stats.act_loads != expected_act_loads || stats.weight_loads != expected_wgt_loads ||
            stats.empty_acks != SEGMENTS-expected_act_loads ||
            stats.activation_writes8 != expected_act_loads*(joint_window ? WINDOW_BYTES : K) ||
            stats.weight_writes64 != expected_wgt_loads*K ||
            stats.pad_write8 != padding_bytes(joint_window) || stats.pad_feed8 != padding_bytes(0) ||
            stats.valid_reads != valid_lanes || stats.tail_reads != POSITIONS*LANES-valid_lanes ||
            (joint_window && stats.tail_reads != 0 && stats.masked_nonzero_bytes == 0) ||
            stats.pair_reqs != SEGMENTS*PAIRS_PER_SEGMENT || stats.pair_feeds != SEGMENTS*PAIRS_PER_SEGMENT ||
            stats.prefixes_checked != (CHUNKS-1)*POSITIONS*LANES || stats.final_acc_checked != POSITIONS*LANES ||
            stats.post_values != POSITIONS*LANES || read_count != POSITIONS*LANES)
            $fatal(1,"P8-F %c coverage acks=%0d act_loads=%0d wgt_loads=%0d empty=%0d act=%0d wgt=%0d pad_write=%0d pad_feed=%0d req=%0d feed=%0d sums=%0d post=%0d reads=%0d",
                   group_name,stats.load_acks,stats.act_loads,stats.weight_loads,stats.empty_acks,
                   stats.activation_writes8,stats.weight_writes64,stats.pad_write8,stats.pad_feed8,
                   stats.pair_reqs,stats.pair_feeds,sums,stats.post_values,read_count);
        cycles = int'(elapsed/CLOCK_PERIOD);
        if (cycles != stats.load_cycles+stats.start_k_cycles+stats.wait_k_cycles+
                      stats.send_post_cycles+stats.wait_post_cycles)
            $fatal(1,"P8-F %c state coverage differs from start-to-done=%0d",group_name,cycles);
        stats.start_to_done = cycles;
        stats.sync_reads = read_count;
        if (CHECK_SHORTCUT && layer == 1 &&
            (stats.shortcut_changes == 0 || stats.shortcut_changes > stats.nonzero_skip ||
             stats.nonzero_skip > stats.valid_reads))
            $fatal(1,"P8-F %c conv2 tile=%0d invalid shortcut coverage",group_name,id);
        if (GROUP_SWEEP) begin
            if (accepted < first_start || last_read_edge <= accepted+elapsed ||
                (accepted-first_start)%CLOCK_PERIOD != 0 || (last_read_edge-first_start)%CLOCK_PERIOD != 0)
                $fatal(1,"P8-F %c tile=%0d invalid layer timing",group_name,id);
            stats.start_cycle = int'((accepted-first_start)/CLOCK_PERIOD);
            stats.last_readback_cycle = int'((last_read_edge-first_start)/CLOCK_PERIOD);
        end
    endtask

    task automatic report_tile;
        perf_t a, b, c;
        a = position_results[id];
        b = reuse_results[id];
        c = stats;
        if (a.sync_reads != b.sync_reads || a.sync_reads != c.sync_reads ||
            a.valid_reads != b.valid_reads || a.valid_reads != c.valid_reads ||
            a.tail_reads != b.tail_reads || a.tail_reads != c.tail_reads ||
            a.pair_feeds != b.pair_feeds || a.pair_feeds != c.pair_feeds ||
            a.pad_feed8 != b.pad_feed8 || a.pad_feed8 != c.pad_feed8 ||
            a.activation_writes8 != b.activation_writes8 || b.weight_writes64 != c.weight_writes64 ||
            a.nonzero_skip != b.nonzero_skip || a.nonzero_skip != c.nonzero_skip ||
            a.shortcut_changes != b.shortcut_changes || a.shortcut_changes != c.shortcut_changes)
            $fatal(1,"P8-F tile=%0d incompatible A/B/C coverage or write counts",id);
        if (CONV2_8TILES && a.start_to_done != 93409)
            $fatal(1,"P8-F conv2 tile=%0d position baseline differs from 51015dc",id);
        if (a.start_to_done != 93409 || b.start_to_done != 65761 || c.start_to_done != 47329)
            $warning("P8-F tile=%0d differs from single Tile timing A=%0d B=%0d C=%0d",
                     id,a.start_to_done,b.start_to_done,c.start_to_done);

        $fwrite(csv,"%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                  id,active_tile.y,active_tile.x,active_tile.oc_base,a.start_to_done,b.start_to_done,c.start_to_done,
                  int'(a.start_to_done)-int'(b.start_to_done),int'(b.start_to_done)-int'(c.start_to_done),
                  int'(a.start_to_done)-int'(c.start_to_done),
                  a.weight_writes64,b.weight_writes64,c.weight_writes64,
                  a.activation_writes8,b.activation_writes8,c.activation_writes8,
                  a.pad_write8,b.pad_write8,c.pad_write8,c.pad_feed8,c.pair_feeds,c.empty_acks,
                  c.masked_nonzero_bytes,c.valid_reads,c.tail_reads,c.prefixes_checked,c.final_acc_checked);
        if (GROUP_SWEEP)
            $fwrite(csv,",%0d,%0d,%0d,%0d,%0d,%0d",
                    a.start_cycle,a.last_readback_cycle,b.start_cycle,b.last_readback_cycle,
                    c.start_cycle,c.last_readback_cycle);
        if (CONV2_8TILES) $fwrite(csv,",%0d,%0d",c.nonzero_skip,c.shortcut_changes);
        $fdisplay(csv,"");
        $fflush(csv);
        if (!FULL_LAYER)
            $display("P8-F tile=%0d A=%0d B=%0d C=%0d valid=%0d tail=%0d masked_nonzero8=%0d",
                     id,a.start_to_done,b.start_to_done,c.start_to_done,c.valid_reads,c.tail_reads,c.masked_nonzero_bytes);
    endtask

    task automatic report_block_tile;
        perf_t base;
        // Check the fixed schedule on every Tile. The other layer is the experiment.
        if (!SINGLE_BLOCK && ((CONV2_BLOCK && layer == 0) || (!CONV2_BLOCK && layer == 1))) begin
            if (group_id == 0) begin
                fixed_layer_baseline[id] = stats;
            end else begin
                base = fixed_layer_baseline[id];
                if (stats.start_to_done != base.start_to_done ||
                    stats.last_readback_cycle - stats.start_cycle != base.last_readback_cycle - base.start_cycle ||
                    (CONV2_BLOCK && stats.start_cycle != base.start_cycle))
                    $fatal(1,"P8-F %c conv%0d tile=%0d timing differs from A",group_name,layer+1,id);
            end
        end
        if (CONV2_BLOCK && layer == 1 && group_id == 0 && stats.start_to_done != 93409)
            $fatal(1,"P8-F C/A conv2 tile=%0d timing differs from 51015dc",id);
        if (SINGLE_BLOCK || CONV2_BLOCK) $fwrite(csv,"%s",BLOCK_PREFIX);
        $fwrite(csv,"%c,conv%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                  group_name,layer+1,id,active_tile.y,active_tile.x,active_tile.oc_base,
                  stats.start_cycle,stats.start_to_done,stats.last_readback_cycle,
                  stats.weight_writes64,stats.activation_writes8,stats.pad_write8,stats.pad_feed8,
                  stats.pair_feeds,stats.empty_acks,stats.masked_nonzero_bytes,stats.prefixes_checked,
                  stats.final_acc_checked,stats.sync_reads,stats.valid_reads,stats.tail_reads);
        if (CONV2_BLOCK || SINGLE_BLOCK) $fwrite(csv,",%0d,%0d",stats.nonzero_skip,stats.shortcut_changes);
        if (SINGLE_BLOCK) $fwrite(csv,",%0d",stats.load_acks);
        $fdisplay(csv,"");
        if ((id+1)%16 == 0) begin
            $fflush(csv);
            $display("P8-F block %s%c conv%0d %0d/%0d group_tiles=%0d/%0d y=%0d x=%0d oc=%0d cycles=%0d",
                     BLOCK_PREFIX,group_name,layer+1,id+1,TILES,layer*TILES+id+1,2*TILES,
                     active_tile.y,active_tile.x,active_tile.oc_base,stats.start_to_done);
        end
    endtask

    task automatic record_tile;
        layer_t total;
        total = totals[layer][group_id];
        if (id != total.tiles || (GROUP_SWEEP && id != 0 && stats.start_cycle <= total.last_cycle))
            $fatal(1,"P8-F %c out-of-order tile=%0d previous_read=%0d start=%0d",
                   group_name,id,total.last_cycle,stats.start_cycle);
        if (id == 0) total.first_cycle = stats.start_cycle;
        total.tiles++;
        total.starts += starts;
        total.dones += dones;
        total.sum_cycles += stats.start_to_done;
        total.last_cycle = stats.last_readback_cycle;
        total.layer_cycles = total.last_cycle - total.first_cycle;
        total.weight_writes64 += stats.weight_writes64;
        total.activation_writes8 += stats.activation_writes8;
        total.feeds += stats.pair_feeds;
        total.acks += stats.load_acks;
        total.empty_acks += stats.empty_acks;
        total.valid_reads += stats.valid_reads;
        total.tail_reads += stats.tail_reads;
        total.prefixes += stats.prefixes_checked;
        total.final_acc += stats.final_acc_checked;
        total.masked += stats.masked_nonzero_bytes;
        total.nonzero_skip += stats.nonzero_skip;
        total.shortcut_changes += stats.shortcut_changes;
        totals[layer][group_id] = total;
        if (preparing) begin
            if ((id+1)%16 == 0)
                $display("P8-F conv1 C preparation %0d/%0d",id+1,FULL_TILES);
            return;
        end
        if (RESIDUAL_BLOCK) begin
            report_block_tile();
            return;
        end
        if (CONV2_8TILES)
            $display("P8-F conv2 %c %0d/%0d cycles=%0d valid=%0d tail=%0d nonzero_skip=%0d shortcut_changes=%0d",
                     group_name,id+1,TILES,stats.start_to_done,stats.valid_reads,stats.tail_reads,
                     stats.nonzero_skip,stats.shortcut_changes);
        else if (!FULL_LAYER)
            $display("P8-F %c checked cycles=%0d valid=%0d tail=%0d",
                     group_name,stats.start_to_done,stats.valid_reads,stats.tail_reads);
        else if ((id+1)%16 == 0)
            $display("P8-F full %c %0d/%0d y=%0d x=%0d oc=%0d cycles=%0d",
                     group_name,id+1,TILES,active_tile.y,active_tile.x,active_tile.oc_base,stats.start_to_done);
        case (group_id)
            0: position_results[id] = stats;
            1: reuse_results[id] = stats;
            2: report_tile();
        endcase
    endtask

    task automatic compare(input string label, input int before_cycles, after_cycles);
        int saved;
        saved = before_cycles-after_cycles;
        if (RESIDUAL_BLOCK)
            $display("PERF P8-F block %s saved=%0d reduction_pct=%0.4f speedup=%0.4f",
                     label,saved,100.0*saved/before_cycles,real'(before_cycles)/real'(after_cycles));
        else
            $display("PERF P8-F %0d tiles %s saved=%0d reduction_pct=%0.4f speedup=%0.4f",
                     TILES,label,saved,100.0*saved/before_cycles,real'(before_cycles)/real'(after_cycles));
    endtask

    task automatic report_cycles(input int fd, input string metric, input int a, b, c);
        if (RESIDUAL_BLOCK) begin
            if (CONV2_BLOCK) begin
                $display("PERF P8-F block %s C/A=%0d C/B=%0d C/C=%0d",metric,a,b,c);
                compare("C/A->C/B",a,b);
                compare("C/B->C/C",b,c);
                compare("C/A->C/C",a,c);
            end else begin
                $display("PERF P8-F block %s A=%0d B=%0d C=%0d",metric,a,b,c);
                compare("A->B",a,b);
                compare("B->C",b,c);
                compare("A->C",a,c);
            end
        end else begin
            $display("PERF P8-F %s %s A=%0d B=%0d C=%0d saved_ab=%0d saved_bc=%0d saved_ac=%0d",
                     CONV2_8TILES ? "conv2" : "full",metric,a,b,c,a-b,b-c,a-c);
        end
        $fdisplay(fd,"%s,%0d,%0d,%0d,%0d,%0d,%0d,%0.4f,%0.4f,%0.4f,%0.4f,%0.4f,%0.4f",
                  metric,a,b,c,a-b,b-c,a-c,100.0*(a-b)/a,100.0*(b-c)/b,100.0*(a-c)/a,
                  real'(a)/b,real'(b)/c,real'(a)/c);
    endtask

    task automatic check_layer(input int l, v);
        layer_t total;
        int tiles, valid, reads;
        total = totals[l][v];
        tiles = (CONV2_8TILES && l == 0) ? FULL_TILES : TILES;
        valid = (CONV2_8TILES && l == 0) ? PLANE : VALID_READS;
        reads = tiles*POSITIONS*LANES;
        if (total.tiles != tiles || total.starts != tiles || total.dones != tiles ||
            total.valid_reads != valid || total.tail_reads != reads-valid ||
            total.prefixes != (CHUNKS-1)*reads || total.final_acc != reads ||
            total.feeds != tiles*SEGMENTS*PAIRS_PER_SEGMENT || total.acks != tiles*SEGMENTS ||
            total.empty_acks != (schedule(l,v)==2 ? tiles*(SEGMENTS-SEGMENTS/TILE) : 0) ||
            (GROUP_SWEEP && total.layer_cycles <= total.sum_cycles))
            $fatal(1,"P8-F group=%0d conv%0d incorrect layer coverage or timing",v,l+1);
        if (RESIDUAL_BLOCK)
            $display("P8-F block %s%c conv%0d first_start=%0d last_readback=%0d sum_start_to_done=%0d",
                     BLOCK_PREFIX,group_name,l+1,total.first_cycle,total.last_cycle,total.sum_cycles);
        if (GROUP_SWEEP) begin
            if (CONV2_8TILES) $write("TOTAL P8-F %c conv%0d ",8'h41+v,l+1);
            else if (RESIDUAL_BLOCK) $write("TOTAL P8-F block %s%c conv%0d ",BLOCK_PREFIX,group_name,l+1);
            else $write("TOTAL P8-F full %c ",8'h41+v);
            $display("tiles=%0d starts=%0d dones=%0d prefix_INT32=%0d final_INT32=%0d sync_reads=%0d valid_INT8=%0d tail_reads=%0d weight_writes64=%0d activation_writes8=%0d pair_FEED=%0d acks=%0d empty_acks=%0d masked_nonzero8=%0d",
                     total.tiles,total.starts,total.dones,total.prefixes,total.final_acc,
                     total.valid_reads+total.tail_reads,total.valid_reads,total.tail_reads,
                     total.weight_writes64,total.activation_writes8,total.feeds,total.acks,total.empty_acks,total.masked);
        end
    endtask

    task automatic check_block_layer;
        layer_t total, previous_layer;
        check_layer(layer,group_id);
        total = totals[layer][group_id];
        for (int idx=0; idx<PLANE; idx++) begin
            if (layer == 0) begin
                if (!seen[group_id][idx] || $isunknown(mid_actual[group_id][idx]))
                    $fatal(1,"P8-F %c missing handoff at HWC index %0d",group_name,idx);
                if (CONV2_BLOCK && group_id != 0 && mid_actual[group_id][idx] !== mid_actual[0][idx])
                    $fatal(1,"P8-F C/%c conv1 readback differs from C/A at HWC index %0d",group_name,idx);
            end else begin
                if (!final_seen[group_id][idx] || $isunknown(final_actual[group_id][idx]))
                    $fatal(1,"P8-F %c missing final HWC index %0d",group_name,idx);
                if (!SINGLE_BLOCK && group_id != 0 && final_actual[group_id][idx] !== final_actual[0][idx])
                    $fatal(1,"P8-F %c final output differs from A at %0d",group_name,idx);
                if (!SINGLE_BLOCK && group_id == 2 && final_actual[2][idx] !== final_actual[1][idx])
                    $fatal(1,"P8-F C final output differs from B at %0d",idx);
            end
        end
        if (layer == 0) begin
            if (total.first_cycle != 0) $fatal(1,"P8-F %c invalid block cycle origin",group_name);
            if ((preparing || CONV2_BLOCK) && (total.sum_cycles != 24232448 || total.layer_cycles != 24309227))
                $fatal(1,"P8-F conv1 C timing differs from 51015dc");
            $display("P8-F %c conv1 -> conv2 HWC handoff checked=%0d",group_name,PLANE);
        end else begin
            previous_layer = totals[0][group_id];
            if (total.first_cycle <= previous_layer.last_cycle)
                $fatal(1,"P8-F %c overlap between conv1 and conv2",group_name);
            if (SINGLE_BLOCK && (total.nonzero_skip != (CHAIN_MODE ? 22213 : 22182) ||
                                 total.shortcut_changes != (CHAIN_MODE ? 13737 : 13728)))
                $fatal(1,"P8-F invalid shortcut coverage");
            if (CONV2_BLOCK) begin
                if (total.nonzero_skip != 22182 || total.shortcut_changes != 13728 ||
                    total.masked != (group_id == 2 ? 187040 : 0))
                    $fatal(1,"P8-F C/%c invalid conv2 shortcut or tail coverage",group_name);
                $display("P8-F C/%c conv2 nonzero_skip=%0d shortcut_changes=%0d masked_nonzero8=%0d",
                         group_name,total.nonzero_skip,total.shortcut_changes,total.masked);
            end
            $display("P8-F %s%c block tiles=%0d final_INT8=%0d gap=%0d block_cycles=%0d",
                     BLOCK_PREFIX,group_name,previous_layer.tiles+total.tiles,PLANE,
                     total.first_cycle-previous_layer.last_cycle,total.last_cycle);
        end
    endtask

    // Export only the actual, validated synchronous readbacks in HWC order.
    task automatic finish_single_block;
        int mid_fd, final_fd;
        layer_t first, second;
        first = totals[0][group_id];
        second = totals[1][group_id];
        $fclose(csv);
        if (first.nonzero_skip != 0 || first.shortcut_changes != 0 ||
            first.masked != (SCHED1 == 2 ? (CHAIN_MODE ? 317088 : 315520) : 0) ||
            second.masked != (SCHED2 == 2 ? (CHAIN_MODE ? 186272 : 187040) : 0))
            $fatal(1,"P8-F invalid standalone shortcut or tail coverage");
        mid_fd = $fopen("conv1_hwc.mem","w");
        final_fd = $fopen("conv2_hwc.mem","w");
        if (!mid_fd || !final_fd) $fatal(1,"P8-F cannot create HWC outputs");
        for (int idx=0; idx<PLANE; idx++) begin
            if (CHAIN_MODE && (!input_seen[idx] || chain_input[idx] !== gold_input[idx]))
                $fatal(1,"P8-F live input coverage mismatch at index %0d",idx);
            if (int'($signed(mid_actual[group_id][idx])) !== golden[idx] ||
                int'($signed(final_actual[group_id][idx])) !== golden[PLANE+idx])
                $fatal(1,"P8-F HWC output mismatch at index %0d",idx);
            $fdisplay(mid_fd,"%02h",mid_actual[group_id][idx]);
            $fdisplay(final_fd,"%02h",final_actual[group_id][idx]);
        end
        $fclose(mid_fd);
        $fclose(final_fd);
        $display("P8-F %s%c HWC conv1=%0d conv2=%0d nonzero_skip=%0d shortcut_changes=%0d",
                 BLOCK_PREFIX,group_name,first.valid_reads,second.valid_reads,second.nonzero_skip,second.shortcut_changes);
        if (CHAIN_MODE) begin
            if (chain_samples != PLANE) $fatal(1,"P8-F incomplete layer3.1 handoff");
            chain_tiles = first.tiles + second.tiles;
            chain_sum_cycles = first.sum_cycles + second.sum_cycles;
            $display("P8-F layer3.1 chain checked tiles=%0d inputs=%0d sum_start_to_done=%0d",
                     chain_tiles,chain_samples,chain_sum_cycles);
            chain_done = 1;
        end else begin
            $display("PASS: P8-F F1 layer3.1 %s%c 1024-tile block",BLOCK_PREFIX,group_name);
            $finish;
        end
    endtask

    task automatic finish_block;
        layer_t a1, b1, c1, a2, b2, c2;
        int fd;
        $fclose(csv);
        a1 = totals[0][0];
        b1 = totals[0][1];
        c1 = totals[0][2];
        a2 = totals[1][0];
        b2 = totals[1][1];
        c2 = totals[1][2];
        if (CONV2_BLOCK) begin
            // The C/A row of 51015dc is the measured regression baseline.
            if (a2.sum_cycles != 47825408 || a2.layer_cycles != 47902187 ||
                a2.first_cycle-a1.last_cycle != 25 || a2.last_cycle != 72211439)
                $fatal(1,"P8-F C/A timing differs from 51015dc");
            $display("P8-F C/A regression matched 51015dc, block_cycles=%0d",a2.last_cycle);
            $display("P8-F conv1 C timing identical on all %0d tiles, sum=%0d span=%0d",
                     TILES,a1.sum_cycles,a1.layer_cycles);
            $display("P8-F conv2 weight_writes_saved=%0d activation_writes_saved=%0d",
                     a2.weight_writes64-b2.weight_writes64,b2.activation_writes8-c2.activation_writes8);
        end else begin
            // The previously passed conv1 run is a regression check only.
            if (a1.sum_cycles != 47825408 || b1.sum_cycles != 33669632 || c1.sum_cycles != 24232448 ||
                a1.layer_cycles != 47902187 || b1.layer_cycles != 33746411 || c1.layer_cycles != 24309227 ||
                b1.sum_cycles-c1.sum_cycles != 9437184)
                $fatal(1,"P8-F conv1 timing regression against a36b414");
            if (a2.sum_cycles != b2.sum_cycles || b2.sum_cycles != c2.sum_cycles ||
                a2.layer_cycles != b2.layer_cycles || b2.layer_cycles != c2.layer_cycles)
                $fatal(1,"P8-F conv2 A/B/C timing mismatch");
            $display("P8-F conv1 timing regression matched a36b414, B->C saved=%0d",b1.sum_cycles-c1.sum_cycles);
            $display("P8-F conv2 A/B/C timing identical on all %0d tiles, sum=%0d span=%0d",
                     TILES,a2.sum_cycles,a2.layer_cycles);
        end
        $display("P8-F final A/B/C pairwise HWC matches=%0d",PLANE);

        fd = $fopen(CYCLES_REPORT,"w");
        if (!fd) $fatal(1,"P8-F cannot create %s",CYCLES_REPORT);
        if (CONV2_BLOCK)
            $fdisplay(fd,"%s",{"metric,ca_cycles,cb_cycles,cc_cycles,saved_ca_cb,saved_cb_cc,saved_ca_cc,",
                              "reduction_ca_cb_pct,reduction_cb_cc_pct,reduction_ca_cc_pct,speedup_ca_cb,speedup_cb_cc,speedup_ca_cc"});
        else
            $fdisplay(fd,"%s",{"metric,a_cycles,b_cycles,c_cycles,saved_ab,saved_bc,saved_ac,",
                              "reduction_ab_pct,reduction_bc_pct,reduction_ac_pct,speedup_ab,speedup_bc,speedup_ac"});
        report_cycles(fd,"conv1_sum_start_to_done",a1.sum_cycles,b1.sum_cycles,c1.sum_cycles);
        report_cycles(fd,"conv1_first_start_to_last_readback",a1.layer_cycles,b1.layer_cycles,c1.layer_cycles);
        report_cycles(fd,"conv2_sum_start_to_done",a2.sum_cycles,b2.sum_cycles,c2.sum_cycles);
        report_cycles(fd,"conv2_first_start_to_last_readback",a2.layer_cycles,b2.layer_cycles,c2.layer_cycles);
        report_cycles(fd,"conv1_last_readback_to_conv2_first_start",
                      a2.first_cycle-a1.last_cycle,b2.first_cycle-b1.last_cycle,c2.first_cycle-c1.last_cycle);
        report_cycles(fd,"block_sum_start_to_done",
                      a1.sum_cycles+a2.sum_cycles,b1.sum_cycles+b2.sum_cycles,c1.sum_cycles+c2.sum_cycles);
        report_cycles(fd,"block_first_start_to_last_readback",a2.last_cycle,b2.last_cycle,c2.last_cycle);
        $fclose(fd);
        if (CONV2_BLOCK)
            $display("PASS: P8-F layer3.1 residual block 1024-tile C/A C/B C/C comparison, reports=%s,%s",REPORT,CYCLES_REPORT);
        else
            $display("PASS: P8-F layer3.1 residual block 1024-tile A/B/C comparison, reports=%s,%s",REPORT,CYCLES_REPORT);
        $finish;
    endtask

    task automatic finish_comparison;
        int y, x, oc, fd, write_delta;
        layer_t a, b, c;
        bit selected;
        $fclose(csv);
        for (int idx=0; idx<PLANE; idx++) begin
            y = idx/(SIDE*CHANNELS);
            x = (idx/CHANNELS)%SIDE;
            oc = idx%CHANNELS;
            selected = FULL_LAYER || ((y < TILE || y >= LAST_ORIGIN) && (x < TILE || x >= LAST_ORIGIN) &&
                                      (oc < LANES || oc >= CHANNELS-LANES));
            for (int v=0; v<3; v++)
                if ((CONV2_8TILES ? final_seen[v][idx] : seen[v][idx]) != selected)
                    $fatal(1,"P8-F group=%0d HWC coverage mismatch at index %0d",v,idx);
            if (CONV2_8TILES && selected &&
                (final_actual[0][idx] !== final_actual[1][idx] || final_actual[1][idx] !== final_actual[2][idx]))
                $fatal(1,"P8-F conv2 A/B/C mismatch at HWC index %0d",idx);
        end
        for (int v=0; v<3; v++) check_layer(layer,v);
        a = totals[layer][0];
        b = totals[layer][1];
        c = totals[layer][2];
        if (CONV2_8TILES) begin
            $display("P8-F conv2 final A/B/C HWC matches=%0d nonzero_skip=%0d shortcut_changes=%0d",
                     c.valid_reads,c.nonzero_skip,c.shortcut_changes);
            if (a.weight_writes64-b.weight_writes64 != a.sum_cycles-b.sum_cycles ||
                b.activation_writes8-c.activation_writes8 != b.sum_cycles-c.sum_cycles)
                $warning("P8-F conv2 measured cycle savings differ from BRAM write savings");
        end
        $display("TOTAL P8-F %0d tiles per group A=%0d B=%0d C=%0d valid_INT8=%0d tail_reads=%0d C_masked_nonzero8=%0d",
                 TILES,a.sum_cycles,b.sum_cycles,c.sum_cycles,c.valid_reads,c.tail_reads,c.masked);
        compare("A->B",a.sum_cycles,b.sum_cycles);
        compare("B->C",b.sum_cycles,c.sum_cycles);
        compare("A->C",a.sum_cycles,c.sum_cycles);
        write_delta = int'(b.activation_writes8)-int'(c.activation_writes8);
        $display("P8-F B->C activation_writes_saved=%0d saved_minus_activation_write_delta=%0d",
                 write_delta,int'(b.sum_cycles)-int'(c.sum_cycles)-write_delta);
        if (GROUP_SWEEP) begin
            fd = $fopen(CYCLES_REPORT,"w");
            if (!fd) $fatal(1,"P8-F cannot create %s",CYCLES_REPORT);
            $fdisplay(fd,"%s",{"metric,a_cycles,b_cycles,c_cycles,saved_ab,saved_bc,saved_ac,",
                              "reduction_ab_pct,reduction_bc_pct,reduction_ac_pct,speedup_ab,speedup_bc,speedup_ac"});
            report_cycles(fd,"sum_start_to_done",a.sum_cycles,b.sum_cycles,c.sum_cycles);
            report_cycles(fd,"first_start_to_last_readback",a.layer_cycles,b.layer_cycles,c.layer_cycles);
            $fclose(fd);
            if (CONV2_8TILES)
                $display("PASS: P8-F layer3.1.conv2 8-tile A/B/C comparison, reports=%s,%s",REPORT,CYCLES_REPORT);
            else
                $display("PASS: P8-F layer3.1.conv1 full 512-tile A/B/C comparison, reports=%s,%s",REPORT,CYCLES_REPORT);
        end else begin
            $display("PASS: P8-F layer3.1.conv1 8-tile A/B/C comparison, report=%s",REPORT);
        end
        $finish;
    endtask

    // Measure only the interval from the accepted start to the rising edge of
    // done. The host drives on falling edges, outside the DUT sampling edge.
    always @(posedge done)
        if (rst_n) elapsed = $time-accepted;

    always @(posedge clk) begin
        if (out_rd_en) begin
            if (read_count == POSITIONS*LANES-1) last_read_edge = $time;
            #2;
            check_read(read_count/LANES,read_count%LANES);
            previous = out_rd_data;
            read_count++;
        end
    end

    time last_dispatch = 0;
    always #(10_000*CLOCK_PERIOD)
        if (!chain_done && (!SINGLE_BLOCK || host_state != HOST_IDLE) && $time-last_dispatch >= TIMEOUT)
            $fatal(1,"P8-F stalled tile=%0d group=%c host=%0d dut=%0d rst_n=%b sums=%0d t=%0t",
                   id,group_name,host_state,tile_state,rst_n,sums,$time);

    always @(negedge clk) begin : drive
        start = 0;
        skip_wr_en = 0;
        fmap_wr_en = 0;
        weight_wr_en = 0;
        out_rd_en = 0;
        case (host_state)
            HOST_IDLE: if (ready) begin
                last_dispatch = $time;
                if (CHAIN_MODE && id == 0 && layer == 0 && chain_samples != PLANE)
                    $fatal(1,"P8-F attempted to start before the complete upstream handoff");
                active_tile = tile_at(id);
                for (int lane=0; lane<LANES; lane++) begin
                    channel_bias[lane*32+:32] = biases[layer*CHANNELS+active_tile.oc_base+lane];
                    channel_multiplier[lane*32+:32] = multipliers[layer*CHANNELS+active_tile.oc_base+lane];
                end
                for (int m=0; m<POSITIONS; m++) cfg_valid_positions[m] = valid_m(m);
                valid_lanes = $countones(cfg_valid_positions)*LANES;
                addr = 0;
                elapsed = 0;
                read_count = 0;
                previous = '0;
                if (!GROUP_SWEEP || id == 0)
                    $display("P8-F tile=%0d group=%c y=%0d x=%0d oc_base=%0d mask=%h",
                             id,group_name,active_tile.y,active_tile.x,active_tile.oc_base,cfg_valid_positions);
                if (GROUP_SWEEP && id != 0) begin
                    deadline = $time + (POSITIONS+4)*CLOCK_PERIOD;
                    host_state = HOST_SKIP;
                end else begin
                    rst_n = 0;
                    host_state = HOST_RESET;
                end
            end
            HOST_RESET: begin
                addr++;
                if (addr == 4) begin
                    rst_n = 1;
                    addr = 0;
                    deadline = $time + (POSITIONS+4)*CLOCK_PERIOD;
                    host_state = HOST_SKIP;
                end
            end
            HOST_SKIP: begin
                skip_wr_en = 1;
                skip_wr_addr = 4'(addr);
                skip_wr_data = shortcut_word(addr);
                addr++;
                if (addr == POSITIONS) host_state = HOST_GAP;
            end
            HOST_GAP: host_state = HOST_START;
            HOST_START: begin
                deadline = $time + TIMEOUT;
                start = 1;
                host_state = HOST_FIRST_LOAD;
            end
            HOST_FIRST_LOAD: begin
                if (starts != 1 || busy !== 1'b1 || load_req !== 1'b1)
                    $fatal(1,"P8-F %c bad start starts=%0d busy=%b load_req=%b t=%0t",
                           group_name,starts,busy,load_req,$time);
                if (!GROUP_SWEEP || id == 0)
                    $display("P8-F %c start accepted t=%0t first LOAD mask=%h",group_name,accepted,cfg_valid_positions);
                // Check that C uses the mask captured at start.
                cfg_valid_positions = '1;
                host_state = HOST_WAIT;
            end
            HOST_WAIT, HOST_ACT: begin
                if (done) begin
                    host_state = HOST_READ;
                end else if (load_req) begin
                    // On subsequent LOADs write the first byte on this edge.
                    if (host_state == HOST_WAIT) begin
                        act_bytes = load_act_req ? (joint_window ? WINDOW_BYTES : K) : 0;
                        wgt_words = load_weight_req ? K : 0;
                        addr = 0;
                    end
                    if (addr < act_bytes) begin
                        fmap_wr_en = 1;
                        fmap_wr_addr = 16'(addr);
                        fmap_wr_data = joint_window ? window_byte(load_m_addr,load_c_tile,addr)
                                                    : activation(load_m_addr,load_c_tile,addr);
                        addr++;
                        host_state = HOST_ACT;
                    end else begin
                        // This gap also belongs to the empty confirmations.
                        addr = 0;
                        host_state = HOST_WEIGHT;
                    end
                end
            end
            HOST_WEIGHT: begin
                if (addr < wgt_words) begin
                    weight_wr_en = 1;
                    weight_wr_addr = 16'(addr);
                    weight_wr_data = weight_word(active_tile.oc_base,load_c_tile,addr);
                    addr++;
                end else begin
                    host_state = HOST_ACK;
                end
            end
            HOST_ACK: begin
                if (load_req !== 1'b0)
                    $fatal(1,"P8-F %c unconsumed ack t=%0t",group_name,$time);
                host_state = HOST_WAIT;
            end
            HOST_READ: begin
                out_rd_en = 1;
                out_rd_addr = 16'(read_count/LANES);
                out_rd_lane_sel = 3'(read_count%LANES);
                if (read_count == POSITIONS*LANES-1) host_state = HOST_DRAIN;
                #1;
                check_previous(read_count/LANES,read_count%LANES);
            end
            HOST_DRAIN: host_state = HOST_CHECK;
            HOST_CHECK: begin
                if (out_rd_valid !== 1'b0 || out_rd_lane_valid !== 1'b0)
                    $fatal(1,"P8-F %c stale read response t=%0t",group_name,$time);
                check_tile();
                record_tile();
                if (GROUP_SWEEP) begin
                    // Complete the current sweep before changing the schedule.
                    id++;
                    if (id == (preparing ? FULL_TILES : TILES)) begin
                        rst_n = 0;
                        if (RESIDUAL_BLOCK || preparing) check_block_layer();
                        id = 0;
                        if (preparing) begin
                            layer = 1;
                            group_id = 0;
                        end else if (RESIDUAL_BLOCK && layer == 0) begin
                            layer = 1;
                        end else if (SINGLE_BLOCK) begin
                            finish_single_block();
                        end else begin
                            if (group_id == 2) begin
                                if (RESIDUAL_BLOCK) finish_block();
                                else finish_comparison();
                            end
                            if (RESIDUAL_BLOCK) layer = 0;
                            group_id++;
                        end
                    end
                end else begin
                    rst_n = 0;
                    if (group_id == 2) begin
                        id++;
                        if (id == TILES) finish_comparison();
                    end
                    group_id = (group_id+1)%3;
                end
                host_state = HOST_IDLE;
            end
            default: $fatal(1,"P8-F illegal host state t=%0t",$time);
        endcase
    end
endmodule
