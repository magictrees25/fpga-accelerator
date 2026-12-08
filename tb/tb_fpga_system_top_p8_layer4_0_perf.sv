`timescale 1ns / 1ps

module tb_fpga_system_top_p8_layer4_0_perf_a;
    p8_layer4_0_perf_case #(.PIPELINED_POST(1'b0)) run_perf();
endmodule

module tb_fpga_system_top_p8_layer4_0_perf_b;
    p8_layer4_0_perf_case #(.PIPELINED_POST(1'b1)) run_perf();
endmodule

module p8_layer4_0_perf_case #(parameter bit PIPELINED_POST=0);
    localparam int TILES=768, READS_PER_TILE=16*8;
    localparam time CLOCK_PERIOD=10ns;

    tb_fpga_system_top_p7g_layer4_0_block #(
        .SMOKE_ONLY(1'b0), .CHAIN_MODE(1'b0), .PIPELINED_POST(PIPELINED_POST)
    ) regression();

    function automatic int unsigned cycle_offset(input time first_edge, edge_time);
        if (edge_time<first_edge || (edge_time-first_edge)%CLOCK_PERIOD!=0)
            $fatal(1,"P8 PERF timestamp is not on the 10 ns clock grid");
        return int'((edge_time-first_edge)/CLOCK_PERIOD);
    endfunction

    initial begin : record_performance
        string variant,out_path;
        int fd;
        int unsigned sum_tile_cycles,start_cycle,done_cycle,readback_cycle;
        int mode,origin_y,origin_x,channel_base;
        time first_start,clock_edge,start_time;

        variant=PIPELINED_POST ? "B" : "A";
        out_path=PIPELINED_POST ? "tiles_b.csv" : "tiles_a.csv";
        fd=$fopen(out_path,"w");
        if (fd==0) $fatal(1,"P8 PERF could not open %s",out_path);
        $fdisplay(fd,"tile,mode,origin_y,origin_x,channel_base,start_cycle,done_cycle,last_readback_cycle,tile_cycles");
        $display("INFO: P8-%s PERF PIPELINED_POST=%0d",variant,PIPELINED_POST);

        @(posedge regression.rst_n);
        @(posedge regression.clk);
        clock_edge=$time;
        @(posedge regression.clk);
        if ($time-clock_edge!=CLOCK_PERIOD) $fatal(1,"P8 PERF unexpected testbench clock period");
        sum_tile_cycles=0;
        for (int tile=0;tile<TILES;tile++) begin
            // The original TB asserts start on a falling edge.
            @(posedge regression.start);
            @(posedge regression.clk);
            if (regression.start!==1'b1 || regression.busy!==1'b0 || regression.job!=tile)
                $fatal(1,"P8 PERF invalid start for Tile %0d",tile);
            start_time=$time;
            if (tile==0) first_start=start_time;
            start_cycle=cycle_offset(first_start,start_time);
            mode=regression.mode;
            origin_y=regression.origin_y;
            origin_x=regression.origin_x;
            channel_base=regression.channel_base;

            // Use the edge that raises done, then track the response to the final lane request.
            @(posedge regression.done);
            done_cycle=cycle_offset(first_start,$time);
            @(posedge regression.out_rd_en);
            repeat (READS_PER_TILE) @(posedge regression.clk);
            readback_cycle=cycle_offset(first_start,$time);
            if (regression.out_rd_en!==1'b1 || regression.out_rd_addr!==16'd15 ||
                regression.out_rd_lane_sel!==3'd7 || start_cycle>=done_cycle || done_cycle>=readback_cycle)
                $fatal(1,"P8 PERF invalid final readback for Tile %0d",tile);

            sum_tile_cycles+=done_cycle-start_cycle;
            $fdisplay(fd,"%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",tile,mode,origin_y,origin_x,channel_base,
                      start_cycle,done_cycle,readback_cycle,done_cycle-start_cycle);
        end

        $fclose(fd);
        $display("P8-%s PERF captured %0d Tiles, sum=%0d cycles, block=%0d cycles",
                 variant,TILES,sum_tile_cycles,readback_cycle);
    end
endmodule
