`timescale 1ns / 1ps

module tb_fpga_system_top_p7j_stem #(
    parameter bit SMOKE_ONLY=0,
    parameter bit CHAIN_MODE=0
);
    localparam int RGB_SIDE=224, CONV_SIDE=112, POOL_SIDE=56, CHANNELS=64;
    localparam int TILE=8, POSITIONS=TILE*TILE, LANES=8, GROUPS=CHANNELS/LANES;
    localparam int STEM_K=147, BRIDGE_K=576, PATCH=21;
    localparam int CONV_SIZE=CONV_SIDE*CONV_SIDE*CHANNELS, POOL_SIZE=POOL_SIDE*POOL_SIDE*CHANNELS;
    localparam int EXPECTED_TILES=SMOKE_ONLY ? 144 : (CONV_SIDE/TILE)**2*GROUPS;
    localparam int EXPECTED_POOL=SMOKE_ONLY ? 2*9*9*CHANNELS : POOL_SIZE;
    localparam int EXPECTED_POOL_PAD=SMOKE_ONLY ? 3392 : 21440;

    logic clk=0;
    always #5 clk=~clk;
    logic rst_n, start, fmap_wr_en, weight_wr_en, out_rd_en;
    logic [255:0] channel_bias, channel_multiplier;
    logic [15:0] fmap_wr_addr, weight_wr_addr, out_rd_addr;
    logic [7:0] fmap_wr_data;
    logic [63:0] weight_wr_data;
    logic [2:0] out_rd_lane_sel;
    logic raw_valid, quant_valid, busy, done, any_overflow;
    logic signed [31:0] raw_data;
    logic signed [7:0] quant_data;
    logic pool_in_valid, pool_valid;
    logic [71:0] pool_window;
    logic signed [7:0] pool_data;
    fpga_system_top_p7j_stem_tile dut (.*);

    logic b_start, b_fmap_wr, b_weight_wr, b_read;
    logic [255:0] b_bias, b_mult;
    logic [15:0] b_fmap_addr, b_weight_addr, b_addr;
    logic [7:0] b_fmap_data;
    logic [63:0] b_weight_data;
    logic [2:0] b_lane;
    logic signed [7:0] b_data;
    logic b_read_valid, b_lane_valid, b_busy, b_done, b_overflow;
    fpga_system_top_p7_residual_tile u_bridge (
        .clk(clk),.rst_n(rst_n),.start(b_start),.residual_en(1'b0),
        .channel_bias(b_bias),.channel_multiplier(b_mult),
        .fmap_wr_en(b_fmap_wr),.fmap_wr_addr(b_fmap_addr),.fmap_wr_data(b_fmap_data),
        .weight_wr_en(b_weight_wr),.weight_wr_addr(b_weight_addr),.weight_wr_data(b_weight_data),
        .skip_wr_en(1'b0),.skip_wr_addr(6'd0),.skip_wr_data(64'd0),
        .out_rd_en(b_read),.out_rd_addr(b_addr),.out_rd_lane_sel(b_lane),.out_rd_data(b_data),
        .out_rd_valid(b_read_valid),.out_rd_lane_valid(b_lane_valid),
        .busy(b_busy),.done(b_done),.any_overflow(b_overflow)
    );

    logic signed [7:0] rgb[0:RGB_SIDE*RGB_SIDE*3-1];
    logic signed [7:0] weights[0:STEM_K*CHANNELS-1], bridge_weights[0:BRIDGE_K*CHANNELS-1];
    logic signed [31:0] biases[0:CHANNELS-1], mults[0:CHANNELS-1];
    logic signed [31:0] bridge_biases[0:CHANNELS-1], bridge_mults[0:CHANNELS-1];
    logic signed [31:0] raw_ref[0:CONV_SIZE-1], bridge_raw[0:2*POSITIONS*LANES-1];
    logic signed [7:0] quant_ref[0:CONV_SIZE-1], pool_ref[0:POOL_SIZE-1], bridge_relu[0:2*POSITIONS*LANES-1];
    logic signed [7:0] quant_actual[0:CONV_SIZE-1], pool_actual[0:POOL_SIZE-1];
    bit conv_seen[0:CONV_SIZE-1], pool_seen[0:POOL_SIZE-1];
    bit chain_done;
    int stem_tiles, stem_feeds, stem_tail, stem_writes, conv_checked, pool_checked, pool_padding;
    int bridge_job, bridge_writes, bridge_pairs, bridge_checked, bridge_live_bytes;
    string data_dir;

    function automatic int hwc(input int y,x,c,side);
        return (y*side+x)*CHANNELS+c;
    endfunction

    function automatic bit conv_selected(input int ty,tx);
        return !SMOKE_ONLY || (ty<3 && tx<3) || (ty>=11 && tx>=11);
    endfunction

    function automatic bit pool_selected(input int y,x);
        return !SMOKE_ONLY || (y<9 && x<9) || (y>=47 && x>=47);
    endfunction

    function automatic logic signed [7:0] get_pooled_sample(input int index);
        if (!CHAIN_MODE || !chain_done || index<0 || index>=POOL_SIZE)
            $fatal(1,"P7-J full pooled output unavailable at HWC index %0d",index);
        if (!pool_seen[index])
            $fatal(1,"P7-J missing pooled DUT readback at HWC index %0d",index);
        return pool_actual[index];
    endfunction

    function automatic bit in_frame(input int y,x,side);
        return y>=0 && x>=0 && y<side && x<side;
    endfunction

    function automatic bit exists(input string name);
        int fd;
        fd=$fopen(name,"r");
        if (fd!=0) $fclose(fd);
        return fd!=0;
    endfunction

    task automatic require_file(input string name);
        if (!exists({data_dir,"/",name})) $fatal(1,"P7-J missing %s in %s",name,data_dir);
    endtask

    task automatic load_vectors;
        if (!$value$plusargs("P7J_STEM_DATA_DIR=%s",data_dir)) begin
            data_dir="../../../../../reference/p7j_stem";
            if (!exists({data_dir,"/rgb.mem"})) data_dir="reference/p7j_stem";
        end
        require_file("rgb.mem"); require_file("weights.mem"); require_file("biases.mem");
        require_file("multipliers.mem"); require_file("raw.mem"); require_file("relu.mem");
        require_file("pool.mem"); require_file("bridge_weights.mem"); require_file("bridge_biases.mem");
        require_file("bridge_multipliers.mem"); require_file("bridge_raw.mem"); require_file("bridge_relu.mem");
        $readmemh({data_dir,"/rgb.mem"},rgb);
        $readmemh({data_dir,"/weights.mem"},weights);
        $readmemh({data_dir,"/biases.mem"},biases);
        $readmemh({data_dir,"/multipliers.mem"},mults);
        $readmemh({data_dir,"/raw.mem"},raw_ref);
        $readmemh({data_dir,"/relu.mem"},quant_ref);
        $readmemh({data_dir,"/pool.mem"},pool_ref);
        $readmemh({data_dir,"/bridge_weights.mem"},bridge_weights);
        $readmemh({data_dir,"/bridge_biases.mem"},bridge_biases);
        $readmemh({data_dir,"/bridge_multipliers.mem"},bridge_mults);
        $readmemh({data_dir,"/bridge_raw.mem"},bridge_raw);
        $readmemh({data_dir,"/bridge_relu.mem"},bridge_relu);
    endtask

    always @(posedge clk) if (rst_n) begin : monitor
        int idx;
        if ($isunknown({busy,done,any_overflow,b_busy,b_done,b_overflow}) || any_overflow || b_overflow)
            $fatal(1,"P7-J invalid status or overflow");
        if (dut.u_conv.u_baseline.u_core.u_compute.feed_valid) begin
            stem_feeds++;
            if (dut.u_conv.u_baseline.u_core.u_compute.k_addr>=144) stem_tail++;
        end
        if (dut.u_conv.u_baseline.u_core.write_valid) begin
            if (dut.u_conv.u_baseline.u_core.write_addr!==16'(stem_writes%POSITIONS) ||
                dut.u_conv.u_baseline.u_core.write_mask!==8'hff)
                $fatal(1,"P7-J invalid stem write addr/mask");
            stem_writes++;
        end
        if (u_bridge.u_compute.feed_valid) bridge_pairs++;
        if (u_bridge.raw_valid) begin
            if (bridge_writes>=2*POSITIONS || u_bridge.raw_addr!==16'(bridge_writes%POSITIONS))
                $fatal(1,"P7-J out-of-order layer1.0.conv1 result");
            for (int lane=0; lane<LANES; lane++) begin
                idx=bridge_writes*LANES+lane;
                if ($isunknown(u_bridge.raw_data[lane*32+:32]) ||
                    u_bridge.raw_data[lane*32+:32]!==bridge_raw[idx])
                    $fatal(1,"P7-J layer1.0.conv1 INT32 mismatch job=%0d index=%0d",bridge_job,idx);
            end
            bridge_writes++;
        end
    end

    task automatic run_conv_tile(input int oy,ox,oc);
        int y,x,global_idx,old_feeds,old_tail,old_writes;
        @(negedge clk);
        if (busy || done) $fatal(1,"P7-J preload before idle");
        old_feeds=stem_feeds; old_tail=stem_tail; old_writes=stem_writes;
        for (int lane=0; lane<LANES; lane++) begin
            channel_bias[lane*32+:32]=biases[oc+lane];
            channel_multiplier[lane*32+:32]=mults[oc+lane];
        end
        for (int a=0; a<PATCH*PATCH*3; a++) begin
            y=2*oy-3+a/(PATCH*3); x=2*ox-3+(a/3)%PATCH;
            @(negedge clk);
            fmap_wr_en=1; fmap_wr_addr=16'(a);
            fmap_wr_data=in_frame(y,x,RGB_SIDE) ? rgb[(y*RGB_SIDE+x)*3+a%3] : 8'd0;
        end
        @(negedge clk); fmap_wr_en=0;
        for (int k=0; k<STEM_K; k++) begin
            @(negedge clk); weight_wr_en=1; weight_wr_addr=16'(k);
            for (int lane=0; lane<LANES; lane++) weight_wr_data[lane*8+:8]=weights[k*CHANNELS+oc+lane];
        end
        @(negedge clk); weight_wr_en=0; start=1;
        @(negedge clk); start=0; channel_bias='x; channel_multiplier='x;
        wait (done===1'b1);
        @(negedge clk);
        if (stem_feeds-old_feeds!=POSITIONS*STEM_K || stem_tail-old_tail!=POSITIONS*3 ||
            stem_writes-old_writes!=POSITIONS) $fatal(1,"P7-J wrong K=147 tile coverage");
        for (int pos=0; pos<POSITIONS; pos++)
            for (int lane=0; lane<LANES; lane++) begin
                global_idx=hwc(oy+pos/TILE,ox+pos%TILE,oc+lane,CONV_SIDE);
                @(negedge clk);
                out_rd_en=1; out_rd_addr=16'(pos); out_rd_lane_sel=3'(lane);
                @(posedge clk); #1;
                if (raw_valid!==1'b1 || $isunknown(raw_data) || raw_data!==raw_ref[global_idx])
                    $fatal(1,"P7-J stem raw mismatch index=%0d got=%0d expected=%0d",
                           global_idx,raw_data,raw_ref[global_idx]);
                @(negedge clk); out_rd_en=0;
                repeat (2) @(posedge clk);
                #1;
                if (quant_valid!==1'b1 || $isunknown(quant_data) || quant_data!==quant_ref[global_idx] ||
                    conv_seen[global_idx])
                    $fatal(1,"P7-J stem requant/stitch mismatch index=%0d",global_idx);
                quant_actual[global_idx]=quant_data; conv_seen[global_idx]=1; conv_checked++;
            end
        stem_tiles++;
    endtask

    task automatic run_pool;
        int iy,ix,src,idx;
        for (int y=0; y<POOL_SIDE; y++)
            for (int x=0; x<POOL_SIDE; x++) begin
                if (!pool_selected(y,x)) continue;
                for (int c=0; c<CHANNELS; c++) begin
                    idx=hwc(y,x,c,POOL_SIDE);
                    @(negedge clk);
                    for (int i=0; i<9; i++) begin
                        iy=2*y+i/3-1; ix=2*x+i%3-1;
                        if (in_frame(iy,ix,CONV_SIDE)) begin
                            src=hwc(iy,ix,c,CONV_SIDE);
                            if (!conv_seen[src]) $fatal(1,"P7-J missing actual conv sample %0d",src);
                            pool_window[i*8+:8]=quant_actual[src];
                        end else begin
                            pool_window[i*8+:8]=8'h80;
                            pool_padding++;
                        end
                    end
                    pool_in_valid=1;
                    @(posedge clk); #1;
                    if (pool_valid!==1'b1 || $isunknown(pool_data) || pool_data!==pool_ref[idx] || pool_seen[idx])
                        $fatal(1,"P7-J pool/stitch mismatch index=%0d got=%0d expected=%0d",idx,pool_data,pool_ref[idx]);
                    pool_actual[idx]=pool_data; pool_seen[idx]=1; pool_checked++;
                end
            end
        @(negedge clk); pool_in_valid=0;
        @(posedge clk); #1;
        if (pool_valid!==1'b0) $fatal(1,"P7-J stale pool valid");
    endtask

    task automatic run_bridge(input int oy,ox,oc);
        int y,x,idx,pairs_before;
        @(negedge clk);
        if (b_busy || b_done) $fatal(1,"P7-J bridge preload before idle");
        pairs_before=bridge_pairs;
        for (int lane=0; lane<LANES; lane++) begin
            b_bias[lane*32+:32]=bridge_biases[oc+lane];
            b_mult[lane*32+:32]=bridge_mults[oc+lane];
        end
        for (int a=0; a<10*10*CHANNELS; a++) begin
            y=oy+a/(10*CHANNELS)-1; x=ox+(a/CHANNELS)%10-1;
            @(negedge clk);
            b_fmap_wr=1; b_fmap_addr=16'(a);
            if (in_frame(y,x,POOL_SIDE)) begin
                idx=hwc(y,x,a%CHANNELS,POOL_SIDE);
                if (!pool_seen[idx]) $fatal(1,"P7-J bridge missing actual pool sample %0d",idx);
                b_fmap_data=pool_actual[idx]; bridge_live_bytes++;
            end else b_fmap_data=0;
        end
        @(negedge clk); b_fmap_wr=0;
        for (int k=0; k<BRIDGE_K; k++) begin
            @(negedge clk); b_weight_wr=1; b_weight_addr=16'(k);
            for (int lane=0; lane<LANES; lane++) b_weight_data[lane*8+:8]=bridge_weights[k*CHANNELS+oc+lane];
        end
        @(negedge clk); b_weight_wr=0; b_start=1;
        @(negedge clk); b_start=0;
        wait (b_done===1'b1);
        if (bridge_pairs-pairs_before!=POSITIONS*BRIDGE_K/2 || bridge_writes!=(bridge_job+1)*POSITIONS)
            $fatal(1,"P7-J incomplete layer1.0.conv1 tile");
        @(negedge clk);
        for (int pos=0; pos<POSITIONS; pos++)
            for (int lane=0; lane<LANES; lane++) begin
                idx=(bridge_job*POSITIONS+pos)*LANES+lane;
                @(negedge clk); b_read=1; b_addr=16'(pos); b_lane=3'(lane);
                @(posedge clk); #1;
                if (b_read_valid!==1'b1 || b_lane_valid!==1'b1 ||
                    $isunknown(b_data) || b_data!==bridge_relu[idx])
                    $fatal(1,"P7-J layer1.0.conv1 INT8 mismatch index=%0d got=%0d expected=%0d",
                           idx,b_data,bridge_relu[idx]);
                bridge_checked++;
            end
        @(negedge clk); b_read=0;
        bridge_job++;
    endtask

    initial begin
        rst_n=0; start=0; fmap_wr_en=0; weight_wr_en=0; out_rd_en=0; pool_in_valid=0;
        channel_bias=0; channel_multiplier=0; fmap_wr_addr=0; fmap_wr_data=0;
        weight_wr_addr=0; weight_wr_data=0; out_rd_addr=0; out_rd_lane_sel=0; pool_window=0;
        b_start=0; b_fmap_wr=0; b_weight_wr=0; b_read=0; b_bias=0; b_mult=0;
        b_fmap_addr=0; b_weight_addr=0; b_fmap_data=0; b_weight_data=0; b_addr=0; b_lane=0;
        stem_tiles=0; stem_feeds=0; stem_tail=0; stem_writes=0; conv_checked=0; pool_checked=0; pool_padding=0;
        bridge_job=0; bridge_writes=0; bridge_pairs=0; bridge_checked=0; bridge_live_bytes=0;
        chain_done=0;
        if (SMOKE_ONLY && CHAIN_MODE) $fatal(1,"P7-J a full Stem is required in chain mode");
        load_vectors();
        $display("INFO: P7-J quantized RGB to Stem, smoke=%0b",SMOKE_ONLY);
        repeat (4) @(negedge clk); rst_n=1;
        for (int ty=0; ty<CONV_SIDE/TILE; ty++)
            for (int tx=0; tx<CONV_SIDE/TILE; tx++) begin
                if (!conv_selected(ty,tx)) continue;
                for (int g=0; g<GROUPS; g++) begin
                    run_conv_tile(ty*TILE,tx*TILE,g*LANES);
                    if (stem_tiles==1 || stem_tiles%64==0 || stem_tiles==EXPECTED_TILES)
                        $display("INFO: P7-J stem checked %0d/%0d tiles",stem_tiles,EXPECTED_TILES);
                end
            end
        for (int i=0; i<CONV_SIZE; i++)
            if (conv_seen[i]!=conv_selected(i/(CHANNELS*CONV_SIDE*TILE),((i/CHANNELS)%CONV_SIDE)/TILE))
                $fatal(1,"P7-J bad conv coverage index=%0d",i);
        run_pool();
        for (int i=0; i<POOL_SIZE; i++)
            if (pool_seen[i]!=pool_selected(i/(CHANNELS*POOL_SIDE),(i/CHANNELS)%POOL_SIDE))
                $fatal(1,"P7-J bad pool coverage index=%0d",i);
        if (stem_tiles!=EXPECTED_TILES || conv_checked!=EXPECTED_TILES*POSITIONS*LANES ||
            pool_checked!=EXPECTED_POOL || pool_padding!=EXPECTED_POOL_PAD)
            $fatal(1,"P7-J final coverage mismatch");
        if (CHAIN_MODE) begin
            $display("INFO: P7-J Stem complete, %0d tiles, %0d actual MaxPool values ready",stem_tiles,pool_checked);
            chain_done=1;
        end else begin
            run_bridge(0,0,0);
            run_bridge(48,48,56);
            if (bridge_live_bytes!=2*9*9*CHANNELS || bridge_job!=2 || bridge_checked!=2*POSITIONS*LANES)
                $fatal(1,"P7-J bridge coverage mismatch");
            $display("INFO: P7-J %0d K FEED, %0d tail K FEED, %0d stem writes, %0d pool padding lanes, %0d live bridge bytes",
                     stem_feeds,stem_tail,stem_writes,pool_padding,bridge_live_bytes);
            $display("PASS: P7-J stem smoke=%0b, %0d tiles, %0d Conv/ReLU, %0d MaxPool, %0d layer1.0.conv1 bridge outputs correct",
                     SMOKE_ONLY,stem_tiles,conv_checked,pool_checked,bridge_checked);
            $finish;
        end
    end

    initial begin
        #900_000_000;
        if (!chain_done)
            $fatal(1,"P7-J timeout, stem tiles=%0d pool=%0d bridge tiles=%0d",stem_tiles,pool_checked,bridge_job);
    end
endmodule
