`timescale 1ns / 1ps

module tb_fpga_system_top_p8f_layer3_1_conv1_8tiles;
    import p8f_layer31_fixture::*;
    import p8f_layer31_tile_perf::*;

    localparam int TILES = 8;
    localparam int VALID_READS = 2*(TILE+SIDE-LAST_ORIGIN)*(TILE+SIDE-LAST_ORIGIN)*LANES;
    localparam string REPORT = "p8f_layer31_conv1_8tiles.csv";

    logic clk = 0, rst_n = 0;
    always #(CLOCK_PERIOD/2) clk = ~clk;

    tile_t tile_info;
    logic [2:0] launch = '0;
    wire [2:0] completed;
    perf_t a, b, c;
    p8f_layer31_tile_case #(.MULTI_TILE(1)) position_tile (
        .clk(clk), .shared_rst_n(rst_n), .launch(launch[0]), .requested_tile(tile_info),
        .completed(completed[0]), .last_result(a)
    );
    p8f_layer31_tile_case #(.MULTI_TILE(1), .REUSE4(1)) weight_reuse_tile (
        .clk(clk), .shared_rst_n(rst_n), .launch(launch[1]), .requested_tile(tile_info),
        .completed(completed[1]), .last_result(b)
    );
    p8f_layer31_tile_case #(.MULTI_TILE(1), .REUSE4(1), .ACT_REUSE(1)) window_reuse_tile (
        .clk(clk), .shared_rst_n(rst_n), .launch(launch[2]), .requested_tile(tile_info),
        .completed(completed[2]), .last_result(c)
    );

    // An independent timer catches missing clocks or a stalled dispatch.
    time last_progress = 0;
    int active_id = 0;
    logic [7:0] active_group = "A";
    always #(10_000*CLOCK_PERIOD) begin : watchdog
        if ($time-last_progress >= 250_000*CLOCK_PERIOD)
            $fatal(1,"P8-F timeout tile=%0d group=%c t=%0t rst_n=%b/%b/%b active=%b/%b/%b sums=%0d/%0d/%0d",
                   active_id,active_group,$time,position_tile.rst_n,weight_reuse_tile.rst_n,window_reuse_tile.rst_n,
                   position_tile.tile_active,weight_reuse_tile.tile_active,window_reuse_tile.tile_active,
                   position_tile.sums,weight_reuse_tile.sums,window_reuse_tile.sums);
    end

    function automatic tile_t tile_at(input int id);
        tile_t tile_info;
        tile_info.y = (id/4)*LAST_ORIGIN;
        tile_info.x = ((id/2)%2)*LAST_ORIGIN;
        tile_info.oc_base = (id%2)*(CHANNELS-LANES);
        return tile_info;
    endfunction

    task automatic compare(input string label, input int before_cycles, after_cycles);
        int saved;
        saved = before_cycles-after_cycles;
        $display("PERF P8-F 8 tiles %s saved=%0d reduction_pct=%0.4f speedup=%0.4f",
                 label,saved,100.0*saved/before_cycles,real'(before_cycles)/real'(after_cycles));
    endtask

    initial begin : compare_corners
        string dir;
        int csv, total_a, total_b, total_c, valid_reads, tail_reads, masked_bytes, saved_bc, write_delta;
        if (!$value$plusargs("P7F_LAYER31_DATA_DIR=%s",dir)) dir = "reference/p7f_layer3_1";
        load_vectors(dir);
        $readmemh(fixture_file(dir,"tail"),tail_post);

        csv = $fopen(REPORT,"w");
        if (!csv) $fatal(1,"P8-F cannot create %s",REPORT);
        $fdisplay(csv,"%s",{"tile,origin_y,origin_x,oc_base,a_cycles,b_cycles,c_cycles,saved_ab,saved_bc,saved_ac,",
                           "a_weight_writes64,b_weight_writes64,c_weight_writes64,",
                           "a_activation_writes8,b_activation_writes8,c_activation_writes8,",
                           "a_pad_write8,b_pad_write8,c_pad_write8,pad_feed8,pair_FEED,c_empty_acks,",
                           "c_masked_nonzero8,valid_reads,tail_reads,prefix_int32,final_int32"});
        $fflush(csv);
        total_a = 0; total_b = 0; total_c = 0;
        valid_reads = 0; tail_reads = 0; masked_bytes = 0; write_delta = 0;
        repeat (4) @(negedge clk);
        rst_n = 1;
        @(negedge clk);
        if ({position_tile.rst_n,weight_reuse_tile.rst_n,window_reuse_tile.rst_n} !== 3'b111)
            $fatal(1,"P8-F shared reset failed t=%0t", $time);
        $display("P8-F shared reset released t=%0t", $time);
        @(posedge clk);
        for (int id=0; id<TILES; id++) begin
            active_id = id;
            tile_info = tile_at(id);
            $display("P8-F tile=%0d y=%0d x=%0d oc_base=%0d",id,tile_info.y,tile_info.x,tile_info.oc_base);
            // Drive each request on a rising edge. Drivers sample it on the
            // following falling edge and publish results after readback checks.
            for (int group_id=0; group_id<3; group_id++) begin
                active_group = "A" + group_id;
                last_progress = $time;
                launch[group_id] = 1;
                @(posedge clk);
                launch[group_id] = 0;
                @(posedge completed[group_id]);
                @(posedge clk);
            end

            if (a.valid_reads != b.valid_reads || a.valid_reads != c.valid_reads ||
                a.tail_reads != b.tail_reads || a.tail_reads != c.tail_reads ||
                a.pair_feeds != b.pair_feeds || a.pair_feeds != c.pair_feeds ||
                a.pad_feed8 != b.pad_feed8 || a.pad_feed8 != c.pad_feed8 ||
                a.activation_writes8 != b.activation_writes8 || b.weight_writes64 != c.weight_writes64)
                $fatal(1,"P8-F tile=%0d incompatible A/B/C coverage or write counts",id);
            if (a.start_to_done != 93409 || b.start_to_done != 65761 || c.start_to_done != 47329)
                $warning("P8-F tile=%0d differs from single Tile timing A=%0d B=%0d C=%0d",
                         id,a.start_to_done,b.start_to_done,c.start_to_done);

            $fdisplay(csv,"%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                      id,tile_info.y,tile_info.x,tile_info.oc_base,a.start_to_done,b.start_to_done,c.start_to_done,
                      int'(a.start_to_done)-int'(b.start_to_done),int'(b.start_to_done)-int'(c.start_to_done),
                      int'(a.start_to_done)-int'(c.start_to_done),
                      a.weight_writes64,b.weight_writes64,c.weight_writes64,
                      a.activation_writes8,b.activation_writes8,c.activation_writes8,
                      a.pad_write8,b.pad_write8,c.pad_write8,c.pad_feed8,c.pair_feeds,c.empty_acks,
                      c.masked_nonzero_bytes,c.valid_reads,c.tail_reads,c.prefixes_checked,c.final_acc_checked);
            $fflush(csv);
            $display("P8-F tile=%0d A=%0d B=%0d C=%0d valid=%0d tail=%0d masked_nonzero8=%0d",
                     id,a.start_to_done,b.start_to_done,c.start_to_done,c.valid_reads,c.tail_reads,c.masked_nonzero_bytes);
            total_a += int'(a.start_to_done);
            total_b += int'(b.start_to_done);
            total_c += int'(c.start_to_done);
            valid_reads += int'(c.valid_reads);
            tail_reads += int'(c.tail_reads);
            masked_bytes += int'(c.masked_nonzero_bytes);
            write_delta += int'(b.activation_writes8) - int'(c.activation_writes8);
        end
        $fclose(csv);
        position_tile.check_corner_coverage();
        weight_reuse_tile.check_corner_coverage();
        window_reuse_tile.check_corner_coverage();
        if (valid_reads != VALID_READS || tail_reads != TILES*POSITIONS*LANES-VALID_READS)
            $fatal(1,"P8-F incorrect totals valid=%0d tail=%0d",valid_reads,tail_reads);
        $display("TOTAL P8-F 8 tiles per group A=%0d B=%0d C=%0d valid_INT8=%0d tail_reads=%0d C_masked_nonzero8=%0d",
                 total_a,total_b,total_c,valid_reads,tail_reads,masked_bytes);
        compare("A->B",total_a,total_b);
        compare("B->C",total_b,total_c);
        compare("A->C",total_a,total_c);
        saved_bc = total_b-total_c;
        $display("P8-F B->C activation_writes_saved=%0d saved_minus_activation_write_delta=%0d",
                 write_delta,saved_bc-write_delta);
        $display("PASS: P8-F layer3.1.conv1 8-tile A/B/C comparison, report=%s",REPORT);
        $finish;
    end
endmodule
