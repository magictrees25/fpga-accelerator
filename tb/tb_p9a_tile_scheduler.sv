`timescale 1ns / 1ps

module tb_p9a_tile_scheduler;
    localparam int SIDE = 7, CHANNELS = 512, PLANE = SIDE*SIDE*CHANNELS;
    localparam int TILE = 4, POSITIONS = TILE*TILE, LANES = 8, RESULTS = POSITIONS*LANES;
    localparam int CHUNK_C = 64, CHUNKS = CHANNELS/CHUNK_C, K = 3*3*CHUNK_C;
    localparam int TIMEOUT_POLLS = 32;

    logic clk = 0, rst_n = 0;
    always #5ns clk = ~clk;

    logic reg_req = 0, reg_write = 0, reg_ready, reg_error;
    logic [9:0] reg_addr = '0;
    logic [31:0] reg_wdata = '0, reg_rdata;
    logic start, busy, done, any_overflow;
    logic [1:0] cfg_mode;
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
        .tile_multiplier(channel_multiplier), .tile_done(done), .tile_overflow(any_overflow),
        .tile_rd_en(out_rd_en), .tile_rd_addr(out_rd_addr), .tile_rd_lane(out_rd_lane_sel),
        .tile_rd_valid(out_rd_valid), .tile_rd_lane_valid(out_rd_lane_valid), .tile_rd_data(out_rd_data)
    );
    fpga_system_top_p8c_layer4_0_block_tile dut (.*);

    logic signed [7:0] weights [0:9*CHANNELS*CHANNELS-1];
    logic signed [31:0] biases [0:3*CHANNELS-1], multipliers [0:3*CHANNELS-1];
    logic signed [31:0] outputs [0:3*PLANE-1];
    int c_output [0:RESULTS-1];
    int captured = 0, status_reads = 0, result_reads = 0;
    int starts = 0, dones = 0, load_acks = 0, weight_loads = 0, rtl_reads = 0;
    bit stall_load;
    string data_dir;

    import "DPI-C" context task p9a_sim_run(input int unsigned poll_limit, output int result);
    export "DPI-C" task p9a_sim_transfer;
    export "DPI-C" function p9a_fixture_bias;
    export "DPI-C" function p9a_fixture_multiplier;
    export "DPI-C" function p9a_capture_result;

    task automatic p9a_sim_transfer(input int unsigned write, offset, value,
                                    output int unsigned read_value, access_error);
        read_value = '0;
        access_error = 1;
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
                    if (offset == 'h004) status_reads++;
                    if (offset >= 'h100) result_reads++;
                end
                return;
            end
        end
        reg_req = 0;
    endtask

    function automatic int p9a_fixture_bias(input int unsigned lane);
        return biases[2*CHANNELS + lane];
    endfunction

    function automatic int p9a_fixture_multiplier(input int unsigned lane);
        return multipliers[2*CHANNELS + lane];
    endfunction

    function automatic void p9a_capture_result(input int unsigned index, input int value);
        if (index != captured || index >= RESULTS)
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

    function automatic int output_index(input int position, lane);
        return ((position/TILE)*SIDE + position%TILE)*CHANNELS + lane;
    endfunction

    function automatic logic [7:0] activation(input int position, chunk, k);
        int y, x, idx;
        y = position/TILE + k/(3*CHUNK_C) - 1;
        x = position%TILE + (k/CHUNK_C)%3 - 1;
        if (y < 0 || x < 0 || y >= SIDE || x >= SIDE) return 8'd0;
        idx = (y*SIDE + x)*CHANNELS + chunk*CHUNK_C + k%CHUNK_C;
        return outputs[PLANE + idx][7:0];  // conv1 ReLU output
    endfunction

    function automatic logic [63:0] weight_word(input int chunk, k);
        int base;
        base = ((k/CHUNK_C)*CHANNELS + chunk*CHUNK_C + k%CHUNK_C)*CHANNELS;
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
        if (!stall_load) repeat (POSITIONS*CHUNKS) load_segment();
    end

    always @(posedge clk) if (rst_n) begin
        if (start) begin
            if (starts != 0 || cfg_mode !== 2'd2 || skip_wr_en || busy ||
                $isunknown({channel_bias, channel_multiplier}))
                $fatal(1, "P9A invalid or repeated Tile start");
            for (int lane = 0; lane < LANES; lane++)
                if (channel_bias[lane*32 +: 32] !== biases[2*CHANNELS + lane] ||
                    channel_multiplier[lane*32 +: 32] !== multipliers[2*CHANNELS + lane])
                    $fatal(1, "P9A configuration mismatch at lane %0d", lane);
            starts++;
        end
        if (load_done) load_acks++;
        if (done) dones++;
        if (out_rd_en) begin
            if (dones != 1 || out_rd_addr !== 16'(rtl_reads/LANES) ||
                out_rd_lane_sel !== 3'(rtl_reads%LANES))
                $fatal(1, "P9A output read before completion or wrong result address");
            rtl_reads++;
        end
    end

    task automatic compare_outputs;
        int fd, position, lane;
        logic signed [31:0] want;
        fd = $fopen("outputs.csv", "w");
        if (!fd) $fatal(1, "Cannot create P9A outputs.csv");
        $fdisplay(fd, "y,x,channel,actual_int8,expected_int8");
        for (int index = 0; index < RESULTS; index++) begin
            position = index/LANES;
            lane = index%LANES;
            want = outputs[2*PLANE + output_index(position, lane)];
            $fdisplay(fd, "%0d,%0d,%0d,%0d,%0d", position/TILE, position%TILE, lane,
                      c_output[index], want);
            if (c_output[index] !== want)
                $fatal(1, "P9A INT8 mismatch position=%0d lane=%0d got=%0d expected=%0d",
                       position, lane, c_output[index], want);
        end
        $fclose(fd);
    endtask

    initial begin : run_c_scheduler
        int result;
        stall_load = $test$plusargs("P9A_STALL_LOAD");
        if (!$value$plusargs("P7G_LAYER40_DATA_DIR=%s", data_dir))
            data_dir = "reference/p7g_layer4_0";
        $readmemh(fixture("weight2.mem"), weights);
        $readmemh(fixture("biases.mem"), biases);
        $readmemh(fixture("multipliers.mem"), multipliers);
        $readmemh(fixture("output.mem"), outputs);

        repeat (4) @(negedge clk);
        rst_n = 1;
        for (int position = 0; position < POSITIONS; position++) begin
            @(negedge clk);
            skip_wr_en = 1;
            skip_wr_addr = 4'(position);
            for (int lane = 0; lane < LANES; lane++)
                skip_wr_data[lane*32 +: 32] = outputs[output_index(position, lane)];
        end
        @(negedge clk); skip_wr_en = 0;
        p9a_sim_run(stall_load ? TIMEOUT_POLLS : 150_000, result);
        if (stall_load) begin
            if (result != 1 || starts != 1 || load_req !== 1'b1 || dones != 0 ||
                load_acks != 0 || status_reads != TIMEOUT_POLLS ||
                result_reads != 0 || rtl_reads != 0 || captured != 0)
                $fatal(1, "P9A timeout case failed rc=%0d starts=%0d status_reads=%0d",
                       result, starts, status_reads);
            $display("PASS: P9A C scheduler timed out after %0d status polls; 0 result reads",
                     status_reads);
        end else begin
            if (result != 0 || starts != 1 || dones != 1 || status_reads == 0 ||
                load_acks != POSITIONS*CHUNKS || weight_loads != POSITIONS*CHUNKS/4 ||
                result_reads != RESULTS || rtl_reads != RESULTS || captured != RESULTS)
                $fatal(1, "P9A coverage rc=%0d start=%0d done=%0d polls=%0d loads=%0d weight_loads=%0d reads=%0d rtl=%0d C=%0d",
                       result, starts, dones, status_reads, load_acks, weight_loads,
                       result_reads, rtl_reads, captured);
            compare_outputs();
            $display("PASS: P9A C scheduler started 1 Tile; 128/128 INT8 outputs match");
            $display("P9A status polls=%0d load acknowledgements=%0d weight loads=%0d",
                     status_reads, load_acks, weight_loads);
        end
        $finish;
    end

    initial begin
        repeat (400_000) @(posedge clk);
        $fatal(1, "P9A simulation watchdog");
    end
endmodule
