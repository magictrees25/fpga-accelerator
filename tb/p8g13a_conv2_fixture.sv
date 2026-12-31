`timescale 1ns / 1ps

// The main input is G11 E readback. P7-F input is the original identity shortcut.
package p8g13a_conv2_fixture;
    localparam time CLOCK_PERIOD=10; // ns
    localparam int SIDE=14, CHANNELS=256, TILE=4, LANES=8, CHUNK_C=64;
    localparam int POSITIONS=TILE*TILE, CHUNKS=CHANNELS/CHUNK_C, K=9*CHUNK_C;
    localparam int PLANE=SIDE*SIDE*CHANNELS, WEIGHTS=9*CHANNELS*CHANNELS;
    localparam int SEGMENTS=POSITIONS*CHUNKS;
    localparam int LAST_ORIGIN=((SIDE-1)/TILE)*TILE;

    typedef struct packed {
        int y, x, oc_base;
    } tile_t;

    logic signed [7:0] input_q[0:PLANE-1], shortcut_q[0:PLANE-1];
    logic signed [7:0] weights[0:2*WEIGHTS-1];
    logic signed [31:0] biases[0:2*CHANNELS-1], multipliers[0:2*CHANNELS-1];
    logic signed [31:0] prefixes[0:2*(CHUNKS-1)*PLANE-1];
    logic signed [31:0] accum[0:2*PLANE-1], golden[0:2*PLANE-1], tail_post[0:2*CHANNELS-1];

    function automatic string fixture_file(input string dir, name);
        string path;
        int fd;
        path = {dir, "/", name, ".mem"};
        fd = $fopen(path, "r");
        if (!fd) $fatal(1, "P8-G13a cannot open %s", path);
        $fclose(fd);
        return path;
    endfunction

    task automatic load_vectors(input string dir, mid_path);
        int fd;
        fd = $fopen(mid_path, "r");
        if (!fd) $fatal(1, "P8-G13a cannot open G11 E replay %s", mid_path);
        $fclose(fd);
        $readmemh(mid_path,                        input_q);
        $readmemh(fixture_file(dir,"input"),       shortcut_q);
        $readmemh(fixture_file(dir,"weights"),     weights);
        $readmemh(fixture_file(dir,"biases"),      biases);
        $readmemh(fixture_file(dir,"multipliers"), multipliers);
        $readmemh(fixture_file(dir,"prefix"),      prefixes);
        $readmemh(fixture_file(dir,"acc"),         accum);
        $readmemh(fixture_file(dir,"output"),      golden);
        $readmemh(fixture_file(dir,"tail"),        tail_post);
        for (int i=0; i<PLANE; i++) begin
            if ($isunknown({input_q[i],shortcut_q[i],golden[i]}) || int'($signed(input_q[i])) !== golden[i])
                $fatal(1, "P8-G13a G11 E replay mismatch HWC=%0d got=%0d expected=%0d",
                       i, $signed(input_q[i]), golden[i]);
        end
        $display("P8-G13a G11 E replay verified %0d HWC entries", PLANE);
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
        base = WEIGHTS + ((k/CHUNK_C)*CHANNELS + ct*CHUNK_C + k%CHUNK_C)*CHANNELS + oc_base;
        for (int lane=0; lane<LANES; lane++)
            weight_word[lane*8 +: 8] = weights[base+lane];
    endfunction

    function automatic logic signed [31:0] expected_sum(input tile_t tile_info, input int m, ct, lane);
        int idx;
        if (!valid_m(tile_info,m)) return 32'sd0;
        idx = output_idx(tile_info,m,lane);
        if (ct == CHUNKS-1) return accum[PLANE+idx];
        return prefixes[(CHUNKS-1+ct)*PLANE+idx];
    endfunction

    function automatic logic signed [31:0] expected_output(input tile_t tile_info, input int m, lane);
        if (!valid_m(tile_info,m)) return tail_post[CHANNELS + tile_info.oc_base + lane];
        return golden[PLANE + output_idx(tile_info,m,lane)];
    endfunction
    // Physical preload order is row-major, independent of 2x2 scheduling.
    function automatic logic [255:0] shortcut_word(input tile_t tile_info, input int m);
        logic [255:0] data;
        logic signed [7:0] x;
        data = '0;
        if (valid_m(tile_info,m)) begin
            for (int lane=0; lane<LANES; lane++) begin
                x = shortcut_q[output_idx(tile_info,m,lane)];
                data[lane*32 +: 32] = {{24{x[7]}},x};
            end
        end
        return data;
    endfunction

    // Independent reference for measuring how many DUT outputs changed with X.
    // Use the second convolution's INT32 accumulator and symmetric Q24 rounding.
    function automatic logic signed [31:0] branch_only(input tile_t tile_info, input int m, lane);
        int index, channel;
        logic signed [63:0] biased, factor, product, rounded;
        if (!valid_m(tile_info,m)) return 32'sd0;
        index = output_idx(tile_info,m,lane);
        channel = CHANNELS + tile_info.oc_base + lane;
        biased = accum[PLANE+index];
        biased = biased + biases[channel];
        factor = multipliers[channel];
        product = biased * factor;
        rounded = (product + 64'sd8388608 - (product < 0 ? 64'sd1 : 64'sd0)) >>> 24;
        if (rounded < 0) return 32'sd0;
        if (rounded > 127) return 32'sd127;
        return rounded[31:0];
    endfunction

    typedef struct packed {
        int unsigned start_to_done, load_acks, act_loads, weight_loads, empty_acks;
        int unsigned weight_writes64, activation_writes8, pad_write8;
        int unsigned pair_reqs, pair_feeds, pad_feed8;
        int unsigned prefixes_checked, final_acc_checked, post_values, sync_reads;
        int unsigned valid_reads, tail_reads, masked_nonzero_bytes;
        int unsigned load_cycles, start_k_cycles, wait_k_cycles, send_post_cycles, wait_post_cycles;
    } perf_t;
endpackage
