`timescale 1ns / 1ps

module tb_p9a_tile_scheduler;
    localparam int SIDE = 7, CHANNELS = 512, PLANE = SIDE*SIDE*CHANNELS;
    localparam int TILE = 4, POSITIONS = TILE*TILE, LANES = 8, RESULTS = POSITIONS*LANES;
    localparam int CHUNK_C = 64, CHUNKS = CHANNELS/CHUNK_C, K = 3*3*CHUNK_C;
    localparam int TIMEOUT_POLLS = 32, MAX_TILES = 8;

    logic clk = 0, rst_n = 0;
    always #5ns clk = ~clk;

    logic reg_req = 0, reg_write = 0, reg_ready, reg_error;
    logic [9:0] reg_addr = '0;
    logic [31:0] reg_wdata = '0, reg_rdata;
    logic start, busy, done, any_overflow;
    logic [1:0] cfg_mode;
    logic [2:0] tile_origin_y, tile_origin_x;
    logic [8:0] tile_channel_base;
    logic [255:0] channel_bias, channel_multiplier, skip_wr_data = '0;
    logic load_req, load_weight_req, load_done = 0;
    logic [3:0] load_m_addr, skip_wr_addr = '0;
    logic [2:0] load_c_tile, out_rd_lane_sel;
    logic fmap_wr_en = 0, weight_wr_en = 0, skip_wr_en = 0, out_rd_en;
    logic [15:0] fmap_wr_addr = '0, weight_wr_addr = '0, out_rd_addr;
    logic [7:0] fmap_wr_data = '0;
    logic [63:0] weight_wr_data = '0;
    logic signed [31:0] out_rd_data;
    logic out_rd_valid, out_rd_lane_valid;

    p9a_tile_regs regs (
        .clk(clk), .rst_n(rst_n), .reg_req(reg_req), .reg_write(reg_write),
        .reg_addr(reg_addr), .reg_wdata(reg_wdata), .reg_ready(reg_ready),
        .reg_error(reg_error), .reg_rdata(reg_rdata),
        .tile_start(start), .tile_mode(cfg_mode), .tile_bias(channel_bias),
        .tile_origin_y(tile_origin_y), .tile_origin_x(tile_origin_x), .tile_channel_base(tile_channel_base),
        .tile_multiplier(channel_multiplier), .tile_done(done), .tile_overflow(any_overflow),
        .tile_rd_en(out_rd_en), .tile_rd_addr(out_rd_addr), .tile_rd_lane(out_rd_lane_sel),
        .tile_rd_valid(out_rd_valid), .tile_rd_lane_valid(out_rd_lane_valid), .tile_rd_data(out_rd_data)
    );
    fpga_system_top_p8c_layer4_0_block_tile dut (.*);

    logic signed [7:0] weights [0:9*CHANNELS*CHANNELS-1];
    logic signed [31:0] biases [0:3*CHANNELS-1], multipliers [0:3*CHANNELS-1];
    logic signed [31:0] outputs [0:3*PLANE-1], tail_post [0:3*CHANNELS-1];
    int c_output [0:MAX_TILES*RESULTS-1];
    int origin_y [0:MAX_TILES-1], origin_x [0:MAX_TILES-1], channel_base [0:MAX_TILES-1];
    bit seen [0:PLANE-1];
    int tile_count, stall_tile;
    int captured = 0, status_reads = 0, tile_polls = 0, result_reads = 0;
    int starts = 0, dones = 0, load_acks = 0, weight_loads = 0, rtl_reads = 0;
    int valid_reads = 0, tail_reads = 0;
    string data_dir;

    import "DPI-C" context task p9a_sim_run(
        input int unsigned count, poll_limit, stall_at, timeout_polls,
        output int result, output int unsigned completed);
    export "DPI-C" task p9a_sim_transfer;
    export "DPI-C" function p9a_fixture_bias;
    export "DPI-C" function p9a_fixture_multiplier;
    export "DPI-C" function p9a_capture_result;

    task automatic p9a_sim_transfer(input int unsigned write, offset, value,
                                    output int unsigned read_value, access_error);
        read_value = '0;
        access_error = 1;
        if (write && offset == 0 && value == 1) preload_skip();
        @(negedge clk);
        reg_req = 1;
        reg_write = (write != 0);
        reg_addr = 10'(offset);
        reg_wdata = value;
        repeat (16) begin
            @(negedge clk);
            if (reg_ready === 1'b1) begin
                reg_req = 0;
                access_error = int'(reg_error !== 1'b0 || $isunknown(reg_rdata));
                read_value = reg_rdata;
                if (!reg_write && !access_error) begin
                    if (offset == 'h004) begin
                        if (tile_polls == 0 && reg_rdata[1:0] !== 2'b01)
                            $fatal(1, "Tile %0d first poll did not show busy with done cleared", starts);
                        tile_polls++;
                        status_reads++;
                    end
                    if (offset >= 'h100) result_reads++;
                end
                return;
            end
        end
        reg_req = 0;
    endtask

    function automatic int p9a_fixture_bias(input int unsigned channel);
        return biases[2*CHANNELS + channel];
    endfunction

    function automatic int p9a_fixture_multiplier(input int unsigned channel);
        return multipliers[2*CHANNELS + channel];
    endfunction

    function automatic void p9a_capture_result(input int unsigned index, input int value);
        if (index != captured || index >= tile_count*RESULTS)
            $fatal(1, "P9A unexpected C result index %0d", index);
        c_output[index] = value;
        captured++;
    endfunction

    function automatic string fixture(input string name);
        string path;
        int fd;
        path = {data_dir, "/", name};
        fd = $fopen(path, "r");
        if (!fd) $fatal(1, "Missing P7-G fixture %s", path);
        $fclose(fd);
        return path;
    endfunction

    function automatic bit valid_position(input int position);
        return tile_origin_y + position/TILE < SIDE && tile_origin_x + position%TILE < SIDE;
    endfunction

    // The fixture prepares the signed residual while the core is idle, before
    // the C control write reaches the register block.
    task automatic preload_skip;
        int index;
        for (int position = 0; position < POSITIONS; position++) begin
            @(negedge clk);
            skip_wr_en = 1;
            skip_wr_addr = 4'(position);
            index = ((tile_origin_y + position/TILE)*SIDE + tile_origin_x + position%TILE)
                    *CHANNELS + tile_channel_base;
            for (int lane = 0; lane < LANES; lane++)
                skip_wr_data[lane*32 +: 32] = valid_position(position) ? outputs[index + lane] : 32'sd0;
        end
        @(negedge clk); skip_wr_en = 0;
    endtask

    function automatic logic [7:0] activation(input int position, chunk, k);
        int y, x, idx;
        // An invalid output position has a fully zero window, including its halo.
        if (!valid_position(position)) return 8'd0;
        y = tile_origin_y + position/TILE + k/(3*CHUNK_C) - 1;
        x = tile_origin_x + position%TILE + (k/CHUNK_C)%3 - 1;
        if (y < 0 || x < 0 || y >= SIDE || x >= SIDE) return 8'd0;
        idx = (y*SIDE + x)*CHANNELS + chunk*CHUNK_C + k%CHUNK_C;
        return outputs[PLANE + idx][7:0];  // conv1 ReLU output
    endfunction

    function automatic logic [63:0] weight_word(input int chunk, k);
        int base;
        base = ((k/CHUNK_C)*CHANNELS + chunk*CHUNK_C + k%CHUNK_C)*CHANNELS + tile_channel_base;
        for (int lane = 0; lane < LANES; lane++)
            weight_word[lane*8 +: 8] = weights[base + lane];
    endfunction

    task automatic load_segment;
        int position, chunk;
        bit needs_weights;
        wait (load_req === 1'b1);
        if ($isunknown({load_m_addr, load_c_tile, load_weight_req}))
            $fatal(1, "P9A unknown Tile load request");
        position = int'(load_m_addr);
        chunk = int'(load_c_tile);
        needs_weights = load_weight_req;
        for (int k = 0; k < K; k++) begin
            @(negedge clk);
            fmap_wr_en = 1;
            fmap_wr_addr = 16'(k);
            fmap_wr_data = activation(position, chunk, k);
        end
        @(negedge clk); fmap_wr_en = 0;
        if (needs_weights) begin
            weight_loads++;
            for (int k = 0; k < K; k++) begin
                @(negedge clk);
                weight_wr_en = 1;
                weight_wr_addr = 16'(k);
                weight_wr_data = weight_word(chunk, k);
            end
        end
        @(negedge clk); weight_wr_en = 0; load_done = 1;
        @(negedge clk); load_done = 0;
        if (load_req !== 1'b0)
            $fatal(1, "P9A load acknowledgement not consumed");
    endtask

    initial begin : fixture_loader
        wait (rst_n === 1'b1);
        // Stop servicing requests at the specified Tile, leaving load_req asserted.
        repeat ((stall_tile ? stall_tile-1 : tile_count)*POSITIONS*CHUNKS) load_segment();
    end

    always @(posedge clk) if (rst_n) begin
        if (start) begin
            if (starts >= tile_count || starts != dones || rtl_reads != starts*RESULTS ||
                cfg_mode !== 2'd2 || skip_wr_en || busy || regs.done_sticky !== 1'b0 ||
                $isunknown({tile_origin_y, tile_origin_x, tile_channel_base, channel_bias, channel_multiplier}))
                $fatal(1, "Invalid start or stale completion for Tile %0d", starts+1);
            // Independently check the P8-C order at the RTL boundary.
            if (tile_origin_y != TILE*((starts/4) ^ (starts%2)) ||
                tile_origin_x != TILE*((starts/2)%2) ||
                tile_channel_base != (starts%2)*(CHANNELS-LANES))
                $fatal(1, "Unexpected origin or channel group for Tile %0d", starts+1);
            for (int lane = 0; lane < LANES; lane++)
                if (channel_bias[lane*32 +: 32] !== biases[2*CHANNELS + tile_channel_base + lane] ||
                    channel_multiplier[lane*32 +: 32] !== multipliers[2*CHANNELS + tile_channel_base + lane])
                    $fatal(1, "Tile %0d configuration mismatch at lane %0d", starts+1, lane);
            origin_y[starts] = int'(tile_origin_y);
            origin_x[starts] = int'(tile_origin_x);
            channel_base[starts] = int'(tile_channel_base);
            tile_polls = 0;
            starts++;
            $display("START Tile %0d y=%0d x=%0d channel_base=%0d", starts,
                     tile_origin_y, tile_origin_x, tile_channel_base);
        end
        if (load_done) load_acks++;
        if (done) begin
            if (dones+1 != starts || load_acks != starts*POSITIONS*CHUNKS ||
                weight_loads != starts*POSITIONS*CHUNKS/4)
                $fatal(1, "Tile %0d premature or duplicate completion", starts);
            dones++;
            $display("DONE Tile %0d", dones);
        end
        if (out_rd_en) begin
            if (dones != starts || rtl_reads >= dones*RESULTS ||
                out_rd_addr !== 16'((rtl_reads%RESULTS)/LANES) || out_rd_lane_sel !== 3'(rtl_reads%LANES))
                $fatal(1, "Tile %0d output read before completion or wrong address", starts);
            rtl_reads++;
        end
    end

    task automatic compare_outputs(input string filename, input int completed);
        int fd, tile, position, y, x, channel, hwc;
        logic signed [31:0] want;
        bit valid;
        fd = $fopen(filename, "w");
        if (!fd) $fatal(1, "Cannot create %s", filename);
        if (tile_count == 1) $fdisplay(fd, "y,x,channel,actual_int8,expected_int8");
        else $fdisplay(fd, "tile,y,x,channel,valid,actual_int8,expected_int8");
        for (int index = 0; index < completed*RESULTS; index++) begin
            tile = index/RESULTS;
            position = (index%RESULTS)/LANES;
            y = origin_y[tile] + position/TILE;
            x = origin_x[tile] + position%TILE;
            channel = channel_base[tile] + index%LANES;
            valid = y < SIDE && x < SIDE;
            if (valid) begin
                hwc = (y*SIDE + x)*CHANNELS + channel;
                if (seen[hwc]) $fatal(1, "Duplicate HWC output %0d", hwc);
                seen[hwc] = 1;
                want = outputs[2*PLANE + hwc];
                valid_reads++;
            end else begin
                want = tail_post[2*CHANNELS + channel];
                tail_reads++;
            end
            if (tile_count == 1)
                $fdisplay(fd, "%0d,%0d,%0d,%0d,%0d", y, x, channel, c_output[index], want);
            else
                $fdisplay(fd, "%0d,%0d,%0d,%0d,%0d,%0d,%0d", tile+1, y, x, channel, valid,
                          c_output[index], want);
            if ($isunknown(want) || c_output[index] !== want)
                $fatal(1, "INT8 mismatch Tile %0d y=%0d x=%0d channel=%0d got=%0d expected=%0d",
                       tile+1, y, x, channel, c_output[index], want);
        end
        $fclose(fd);
    endtask

    initial begin : run_c_scheduler
        int result;
        int unsigned completed;
        tile_count = $test$plusargs("P9B_8_TILES") ? MAX_TILES : 1;
        stall_tile = $test$plusargs("P9A_STALL_LOAD") ? 1 : 0;
        if ($test$plusargs("P9B_STALL_SECOND")) stall_tile = 2;
        if (stall_tile > tile_count) $fatal(1, "Stall target outside schedule");
        if (!$value$plusargs("P7G_LAYER40_DATA_DIR=%s", data_dir))
            data_dir = "reference/p7g_layer4_0";
        $readmemh(fixture("weight2.mem"), weights);
        $readmemh(fixture("biases.mem"), biases);
        $readmemh(fixture("multipliers.mem"), multipliers);
        $readmemh(fixture("output.mem"), outputs);
        if (tile_count > 1) $readmemh(fixture("tail.mem"), tail_post);

        repeat (4) @(negedge clk);
        rst_n = 1;
        p9a_sim_run(tile_count, 150_000, stall_tile, TIMEOUT_POLLS, result, completed);
        if (completed != dones || result_reads != completed*RESULTS ||
            rtl_reads != result_reads || captured != result_reads || status_reads == 0 ||
            load_acks != completed*POSITIONS*CHUNKS || weight_loads != completed*POSITIONS*CHUNKS/4)
            $fatal(1, "Coverage rc=%0d start=%0d done=%0d completed=%0d polls=%0d loads=%0d weight_loads=%0d reads=%0d rtl=%0d C=%0d",
                   result, starts, dones, completed, status_reads, load_acks, weight_loads,
                   result_reads, rtl_reads, captured);
        if (stall_tile != 0) begin
            if (result != 1 || starts != stall_tile || completed != stall_tile-1 ||
                load_req !== 1'b1 || tile_polls != TIMEOUT_POLLS)
                $fatal(1, "Timeout case failed rc=%0d starts=%0d polls=%0d", result, starts, tile_polls);
            if (completed != 0) compare_outputs("timeout_outputs.csv", completed);
            if (tile_count == 1)
                $display("PASS: P9A C scheduler timed out after %0d status polls; 0 result reads", tile_polls);
            else
                $display("PASS: P9B Tile 2 timed out after %0d status polls; %0d result reads from Tile 1 only",
                         tile_polls, result_reads);
        end else begin
            if (result != 0 || starts != tile_count || completed != tile_count)
                $fatal(1, "Scheduler failed rc=%0d starts=%0d completed=%0d", result, starts, completed);
            compare_outputs("outputs.csv", completed);
            if (tile_count == 1) begin
                $display("PASS: P9A C scheduler started 1 Tile; 128/128 INT8 outputs match");
                $display("P9A status polls=%0d load acknowledgements=%0d weight loads=%0d",
                         status_reads, load_acks, weight_loads);
            end else begin
                for (int index = 0; index < PLANE; index++)
                    if (seen[index] != (index%CHANNELS < LANES || index%CHANNELS >= CHANNELS-LANES))
                        $fatal(1, "Missing or unexpected HWC output %0d", index);
                if (valid_reads != SIDE*SIDE*2*LANES || tail_reads != MAX_TILES*RESULTS-valid_reads)
                    $fatal(1, "Incorrect valid or tail coverage");
                $display("PASS: P9B starts=%0d dones=%0d reads=%0d valid_INT8=%0d tail_INT8=%0d",
                         starts, dones, result_reads, valid_reads, tail_reads);
                $display("P9B status polls=%0d load acknowledgements=%0d weight loads=%0d",
                         status_reads, load_acks, weight_loads);
            end
        end
        $finish;
    end

    initial begin
        @(posedge rst_n);
        repeat (400_000*tile_count) @(posedge clk);
        $fatal(1, "Tile scheduler simulation watchdog");
    end
endmodule
