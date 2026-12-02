`timescale 1ns / 1ps

// layer2.1 has two 128-input-channel 3x3/S1 convolutions. Mode 2 of
// the existing DUT supports both. Conv1 loads a zero shortcut. Conv2
// consumes actual conv1 readbacks and adds the original block input.
module tb_fpga_system_top_p7d_layer2_1_block #(
    parameter bit SMOKE_ONLY=0,
    parameter bit CHAIN_MODE=0
);
    localparam int SIDE=28, CHANNELS=128, TILE=4, LANES=8;
    localparam int ELEMENTS=SIDE*SIDE*CHANNELS, WEIGHTS=9*CHANNELS*CHANNELS;
    localparam int K=576, PAIRS=K/2, SEGMENTS=32, POSITIONS=16;
    localparam int FIRST_JOBS=SMOKE_ONLY ? 144 : 784;
    localparam int LAST_JOBS=SMOKE_ONLY ? 2 : 784;
    localparam int ALL_JOBS=FIRST_JOBS+LAST_JOBS;
    localparam int PAD_ELEMENTS=SMOKE_ONLY ? 148352 : 1359872;

    logic clk=0;
    always #5 clk=~clk;
    logic rst_n,start;
    logic [1:0] cfg_mode;
    logic [255:0] channel_bias,channel_multiplier;
    logic load_req,load_c_tile,load_done;
    logic [3:0] load_m_addr;
    logic fmap_wr_en,weight_wr_en,skip_wr_en,out_rd_en;
    logic [15:0] fmap_wr_addr,weight_wr_addr,out_rd_addr;
    logic [7:0] fmap_wr_data;
    logic [63:0] weight_wr_data;
    logic [3:0] skip_wr_addr;
    logic [255:0] skip_wr_data;
    logic [2:0] out_rd_lane_sel;
    logic signed [31:0] out_rd_data;
    logic out_rd_valid,out_rd_lane_valid,busy,done,any_overflow;
    fpga_system_top_p7b_downsample_tile dut (.*);

    logic signed [7:0] input_q[0:ELEMENTS-1], mid_actual[0:ELEMENTS-1];
    logic signed [7:0] chain_input[0:(CHAIN_MODE ? ELEMENTS : 1)-1];
    logic signed [7:0] final_actual[0:(CHAIN_MODE ? ELEMENTS : 1)-1];
    logic signed [7:0] weights[0:2*WEIGHTS-1], output_q[0:2*ELEMENTS-1];
    logic signed [31:0] prefix[0:2*ELEMENTS-1], accum[0:2*ELEMENTS-1];
    logic signed [31:0] biases[0:2*CHANNELS-1], multipliers[0:2*CHANNELS-1];
    bit seen_mid[0:ELEMENTS-1], seen_final[0:ELEMENTS-1];
    int layer,origin_y,origin_x,channel_base,job;
    int segments,reqs,feeds,act_loads,wgt_loads,acks,clears,raw_writes,post_writes,reads;
    int starts_seen,dones_seen,total_feeds,total_reads,total_pad,reads_in_layer[0:1];
    bit running,done_q,chain_done,vectors_ready;
    int chain_samples;
    string data_dir;

    function automatic bit exists(input string path);
        int fd;
        fd=$fopen(path,"r");
        if(fd!=0) $fclose(fd);
        return fd!=0;
    endfunction

    task automatic accept_chain_sample(input int index, input logic signed [7:0] sample);
        if (!CHAIN_MODE || !vectors_ready || index<0 || index>=ELEMENTS || index!=chain_samples)
            $fatal(1,"P7-D unexpected layer2.0 handoff index=%0d received=%0d",index,chain_samples);
        if ($isunknown(sample) || sample!==input_q[index])
            $fatal(1,"P7-D live layer2.0 differs from reference at HWC index %0d",index);
        chain_input[index]=sample;
        chain_samples++;
    endtask

    function automatic logic signed [7:0] block_input(input int index);
        return CHAIN_MODE ? chain_input[index] : input_q[index];
    endfunction

    function automatic logic signed [7:0] get_chain_sample(input int index);
        if (!CHAIN_MODE || !chain_done || index<0 || index>=ELEMENTS)
            $fatal(1,"P7-D layer2.1 DUT readback unavailable at index %0d",index);
        if (!seen_final[index]) $fatal(1,"P7-D missing layer2.1 DUT readback at %0d",index);
        return final_actual[index];
    endfunction

    function automatic bit selected(input int which,ty,tx,ng);
        if(!SMOKE_ONLY) return 1;
        // The two final patches need this union of conv1 tiles, with all channels.
        if(which==0) return ty<=2 && tx<=2;
        return (ty==0 && tx==0 && ng==0) || (ty==1 && tx==1 && ng==15);
    endfunction

    function automatic int hwc_index(input int m,n);
        return ((origin_y+m/TILE)*SIDE+origin_x+m%TILE)*CHANNELS+channel_base+n;
    endfunction

    function automatic logic signed [7:0] activation_at(input int m,ct,k);
        int y,x,c,i;
        y=origin_y+m/TILE+k/(3*64)-1;
        x=origin_x+m%TILE+(k/64)%3-1;
        c=ct*64+k%64;
        if(y<0 || y>=SIDE || x<0 || x>=SIDE) return 8'sd0;
        i=(y*SIDE+x)*CHANNELS+c;
        if(layer==0) return block_input(i);
        if(!seen_mid[i]) $fatal(1,"P7-D conv2 missing actual conv1 activation %0d",i);
        return mid_actual[i];
    endfunction

    function automatic logic signed [7:0] weight_at(input int ct,k,n);
        int ci;
        ci=(k/64)*CHANNELS+ct*64+k%64;
        return weights[layer*WEIGHTS+ci*CHANNELS+channel_base+n];
    endfunction

    function automatic logic signed [31:0] shortcut_at(input int m,n);
        if(layer==0) return 32'sd0;
        return int'($signed(block_input(hwc_index(m,n))));
    endfunction

    always @(posedge clk) if(rst_n) begin : monitor
        int m,ct,k,idx,y,x;
        logic signed [31:0] expect_acc;
        if($isunknown({busy,done,any_overflow}) || any_overflow!==1'b0)
            $fatal(1,"P7-D invalid status job=%0d",job);
        if(start) begin
            if(!running || busy || done) $fatal(1,"P7-D illegal start job=%0d",job);
            starts_seen++;
        end
        if(done) begin
            if(done_q || !running || segments!=SEGMENTS || raw_writes!=POSITIONS || post_writes!=POSITIONS)
                $fatal(1,"P7-D early or duplicate done job=%0d",job);
            dones_seen++;
        end
        done_q=done;

        m=segments/2; ct=segments%2;
        if(fmap_wr_en) begin
            if(!load_req || m>=POSITIONS || act_loads>=K || fmap_wr_addr!==16'(act_loads))
                $fatal(1,"P7-D activation preload order job=%0d",job);
            act_loads++;
        end
        if(weight_wr_en) begin
            if(!load_req || m>=POSITIONS || wgt_loads>=K || weight_wr_addr!==16'(wgt_loads))
                $fatal(1,"P7-D weight preload order job=%0d",job);
            wgt_loads++;
        end
        if(load_done) begin
            if(!load_req || acks!=segments || act_loads!=K || wgt_loads!=K ||
               load_m_addr!==4'(m) || load_c_tile!==1'(ct))
                $fatal(1,"P7-D bad window load acknowledgement job=%0d M=%0d C=%0d",job,m,ct);
            act_loads=0; wgt_loads=0; acks++;
        end
        if(dut.clear_pipe) begin
            if(dut.clear_acc!==(ct==0)) $fatal(1,"P7-D bad C-chunk clear policy job=%0d",job);
            clears++;
        end
        if(dut.pair_req_en) begin
            if(!running || m>=POSITIONS || dut.m_idx!==4'(m) || dut.c_idx!==1'(ct) || reqs>=PAIRS ||
               dut.fetch_k_base!==16'(2*reqs) || dut.u_activation.rd_addr!==16'(reqs) ||
               dut.u_weight.bank_rd_addr[0]!==16'(reqs) || dut.u_weight.bank_rd_addr[1]!==16'(reqs))
                $fatal(1,"P7-D K request order job=%0d M=%0d C=%0d",job,m,ct);
            reqs++;
        end
        if(dut.feed_valid) begin
            k=2*feeds;
            if(feeds>=PAIRS || dut.k_base!==16'(k) ||
               dut.act_rsp_valid!==2'b11 || dut.wgt_rsp_valid!==2'b11)
                $fatal(1,"P7-D invalid FEED job=%0d M=%0d C=%0d",job,m,ct);
            for(int p=0;p<2;p++) begin
                if(dut.act_pair_packed[p*8+:8]!==activation_at(m,ct,k+p))
                    $fatal(1,"P7-D activation mismatch job=%0d M=%0d C=%0d K=%0d",job,m,ct,k+p);
                y=origin_y+m/TILE+(k+p)/(3*64)-1;
                x=origin_x+m%TILE+((k+p)/64)%3-1;
                if(y<0 || y>=SIDE || x<0 || x>=SIDE) total_pad++;
                for(int n=0;n<LANES;n++)
                    if(dut.wgt_pair_packed[(p*LANES+n)*8+:8]!==weight_at(ct,k+p,n))
                        $fatal(1,"P7-D weight mismatch job=%0d M=%0d C=%0d K=%0d lane=%0d",job,m,ct,k+p,n);
            end
            feeds++; total_feeds++;
        end
        if(dut.k_done) begin
            if(reqs!=PAIRS || feeds!=PAIRS || dut.raw_valid)
                $fatal(1,"P7-D incorrect segment completion job=%0d M=%0d C=%0d",job,m,ct);
            for(int n=0;n<LANES;n++) begin
                idx=layer*ELEMENTS+hwc_index(m,n);
                expect_acc=(ct==0)?prefix[idx]:accum[idx];
                if(dut.k_result_packed[n*32+:32]!==expect_acc)
                    $fatal(1,"P7-D segment result mismatch job=%0d M=%0d C=%0d lane=%0d",job,m,ct,n);
            end
            segments++; reqs=0; feeds=0;
        end
        if(dut.raw_valid) begin
            if(raw_writes>=POSITIONS || dut.m_idx!==4'(raw_writes) || segments!=2*(raw_writes+1))
                $fatal(1,"P7-D output before both chunks job=%0d",job);
            for(int n=0;n<LANES;n++) begin
                idx=layer*ELEMENTS+hwc_index(raw_writes,n);
                if(dut.k_result_packed[n*32+:32]!==accum[idx] ||
                   dut.skip_mem[raw_writes][n*32+:32]!==shortcut_at(raw_writes,n))
                    $fatal(1,"P7-D INT32/shortcut mismatch job=%0d index=%0d",job,idx);
            end
            raw_writes++;
        end
        if(dut.post_valid[0]) begin
            if(dut.post_valid!==8'hff || post_writes>=POSITIONS || dut.m_idx!==4'(post_writes))
                $fatal(1,"P7-D invalid postprocess write job=%0d",job);
            for(int n=0;n<LANES;n++) begin
                idx=layer*ELEMENTS+hwc_index(post_writes,n);
                if(dut.post_data[n*32+:32]!==int'($signed(output_q[idx])))
                    $fatal(1,"P7-D postprocessing mismatch job=%0d index=%0d",job,idx);
            end
            post_writes++;
        end
    end

    task automatic load_segment(input int m,ct);
        int waited;
        waited=0;
        while(load_req!==1'b1 && waited<2000) begin @(posedge clk); #2; waited++; end
        if(load_req!==1'b1 || load_m_addr!==4'(m) || load_c_tile!==1'(ct))
            $fatal(1,"P7-D load request missing job=%0d M=%0d C=%0d",job,m,ct);
        for(int k=0;k<K;k++) begin
            @(negedge clk); fmap_wr_en=1; fmap_wr_addr=16'(k); fmap_wr_data=activation_at(m,ct,k);
        end
        @(negedge clk); fmap_wr_en=0;
        for(int k=0;k<K;k++) begin
            @(negedge clk); weight_wr_en=1; weight_wr_addr=16'(k);
            for(int n=0;n<LANES;n++) weight_wr_data[n*8+:8]=weight_at(ct,k,n);
        end
        @(negedge clk); weight_wr_en=0; load_done=1;
        @(negedge clk); load_done=0;
        if(load_req!==1'b0) $fatal(1,"P7-D load acknowledgement not consumed job=%0d",job);
    endtask

    task automatic read_tile;
        int idx,ref_idx;
        for(int m=0;m<POSITIONS;m++)
            for(int n=0;n<LANES;n++) begin
                @(negedge clk); out_rd_en=1; out_rd_addr=16'(m); out_rd_lane_sel=3'(n);
                @(posedge clk); #2;
                idx=hwc_index(m,n); ref_idx=layer*ELEMENTS+idx;
                if(out_rd_valid!==1'b1 || out_rd_lane_valid!==1'b1 || out_rd_data!==int'($signed(output_q[ref_idx])))
                    $fatal(1,"P7-D readback mismatch layer=%0d index=%0d got=%0d want=%0d",
                           layer,idx,out_rd_data,output_q[ref_idx]);
                if(layer==0) begin
                    if(seen_mid[idx]) $fatal(1,"P7-D duplicate conv1 output %0d",idx);
                    seen_mid[idx]=1; mid_actual[idx]=out_rd_data[7:0];
                end else begin
                    if(seen_final[idx]) $fatal(1,"P7-D duplicate conv2 output %0d",idx);
                    seen_final[idx]=1;
                    if (CHAIN_MODE) final_actual[idx]=out_rd_data[7:0];
                end
                reads++; total_reads++; reads_in_layer[layer]++;
            end
        @(negedge clk); out_rd_en=0;
        @(posedge clk); #2;
        if(out_rd_valid!==1'b0) $fatal(1,"P7-D stale readback valid");
    endtask

    task automatic run_tile;
        int waited,idx;
        @(negedge clk);
        if(busy || done || load_req) $fatal(1,"P7-D tile started before idle");
        segments=0; reqs=0; feeds=0; act_loads=0; wgt_loads=0; acks=0; clears=0;
        raw_writes=0; post_writes=0; reads=0;
        cfg_mode=2;
        for(int n=0;n<LANES;n++) begin
            idx=layer*CHANNELS+channel_base+n;
            channel_bias[n*32+:32]=biases[idx]; channel_multiplier[n*32+:32]=multipliers[idx];
        end
        for(int m=0;m<POSITIONS;m++) begin
            @(negedge clk); skip_wr_en=1; skip_wr_addr=4'(m);
            for(int n=0;n<LANES;n++) skip_wr_data[n*32+:32]=shortcut_at(m,n);
        end
        @(negedge clk); skip_wr_en=0;
        @(negedge clk); running=1; start=1;
        @(negedge clk); start=0; cfg_mode=3; channel_bias='x; channel_multiplier='x;
        for(int m=0;m<POSITIONS;m++)
            for(int ct=0;ct<2;ct++) load_segment(m,ct);
        waited=0;
        while(done!==1'b1 && waited<2000) begin @(posedge clk); #2; waited++; end
        if(done!==1'b1) $fatal(1,"P7-D tile timeout job=%0d",job);
        read_tile();
        if(segments!=SEGMENTS || acks!=SEGMENTS || clears!=SEGMENTS || raw_writes!=POSITIONS ||
           post_writes!=POSITIONS || reads!=POSITIONS*LANES || dones_seen!=job+1)
            $fatal(1,"P7-D tile coverage job=%0d",job);
        @(negedge clk); running=0; job++;
    endtask

    task automatic load_vectors;
        if (CHAIN_MODE) begin
            if (!$value$plusargs("P7L_LAYER21_DATA_DIR=%s",data_dir)) begin
                data_dir="../../../../../reference/p7l_layer2/layer2_1";
                if (!exists({data_dir,"/input.mem"})) data_dir="reference/p7l_layer2/layer2_1";
            end
        end else if(!$value$plusargs("P7D_LAYER21_DATA_DIR=%s",data_dir)) begin
            data_dir="../../../../../reference/p7d_layer2_1";
            if(!exists({data_dir,"/input.mem"})) data_dir="reference/p7d_layer2_1";
        end
        if(!exists({data_dir,"/input.mem"})) $fatal(1,"P7-D missing vectors in %s",data_dir);
        $readmemh({data_dir,"/input.mem"},input_q);
        $readmemh({data_dir,"/weights.mem"},weights);
        $readmemh({data_dir,"/biases.mem"},biases);
        $readmemh({data_dir,"/multipliers.mem"},multipliers);
        $readmemh({data_dir,"/prefix.mem"},prefix);
        $readmemh({data_dir,"/acc.mem"},accum);
        $readmemh({data_dir,"/output.mem"},output_q);
        for(int i=0;i<ELEMENTS;i++)
            if($isunknown(input_q[i]) || input_q[i]<0) $fatal(1,"P7-D invalid input at %0d",i);
        for(int i=0;i<2*WEIGHTS;i++)
            if($isunknown(weights[i])) $fatal(1,"P7-D missing weights at %0d",i);
        for(int i=0;i<2*CHANNELS;i++)
            if($isunknown({biases[i],multipliers[i]}) || multipliers[i]<=0)
                $fatal(1,"P7-D invalid bias/multiplier at %0d",i);
        for(int i=0;i<2*ELEMENTS;i++)
            if($isunknown({prefix[i],accum[i],output_q[i]}) || output_q[i]<0)
                $fatal(1,"P7-D invalid reference outputs at %0d",i);
        vectors_ready=1;
    endtask

    initial begin : stimulus
        int layer_jobs,expected_jobs,spatial,ng;
        bit seen_expected;
        rst_n=0; start=0; cfg_mode=0; channel_bias=0; channel_multiplier=0;
        fmap_wr_en=0; weight_wr_en=0; skip_wr_en=0; out_rd_en=0; load_done=0;
        fmap_wr_addr=0; weight_wr_addr=0; skip_wr_addr=0; out_rd_addr=0;
        fmap_wr_data=0; weight_wr_data=0; skip_wr_data=0; out_rd_lane_sel=0;
        layer=0; origin_y=0; origin_x=0; channel_base=0; job=0; running=0; done_q=0;
        segments=0; reqs=0; feeds=0; act_loads=0; wgt_loads=0; acks=0; clears=0;
        raw_writes=0; post_writes=0; reads=0;
        starts_seen=0; dones_seen=0; total_feeds=0; total_reads=0; total_pad=0;
        reads_in_layer[0]=0; reads_in_layer[1]=0;
        chain_samples=0; chain_done=0; vectors_ready=0;
        if (CHAIN_MODE && SMOKE_ONLY) $fatal(1,"P7-L layer2.1 requires full chain mode");
        load_vectors();
        if (CHAIN_MODE) begin
            $display("INFO: P7-D layer2.1 waiting for %0d actual layer2.0 outputs",ELEMENTS);
            wait (chain_samples==ELEMENTS);
        end else $display("INFO: P7-D layer2.1 uses the verified P7-C output reference, smoke=%0b",SMOKE_ONLY);
        repeat(4) @(negedge clk); rst_n=1;
        for(layer=0;layer<2;layer++) begin
            layer_jobs=0; expected_jobs=layer==0?FIRST_JOBS:LAST_JOBS;
            for(int ty=0;ty<7;ty++)
                for(int tx=0;tx<7;tx++)
                    for(int nt=0;nt<16;nt++) begin
                        if(!selected(layer,ty,tx,nt)) continue;
                        origin_y=ty*TILE; origin_x=tx*TILE; channel_base=nt*LANES;
                        run_tile(); layer_jobs++;
                        if(layer_jobs%32==0 || layer_jobs==1 || layer_jobs==expected_jobs)
                            $display("INFO: P7-D layer2.1.conv%0d checked %0d/%0d Tiles",
                                     layer+1,layer_jobs,expected_jobs);
                    end
            for(int i=0;i<ELEMENTS;i++) begin
                spatial=i/CHANNELS; ng=(i%CHANNELS)/LANES;
                seen_expected=selected(layer,spatial/SIDE/TILE,(spatial%SIDE)/TILE,ng);
                if((layer==0?seen_mid[i]:seen_final[i])!=seen_expected)
                    $fatal(1,"P7-D output coverage mismatch layer=%0d index=%0d",layer,i);
            end
            if(layer_jobs!=expected_jobs || reads_in_layer[layer]!=expected_jobs*POSITIONS*LANES)
                $fatal(1,"P7-D phase totals layer=%0d",layer);
            $display("LAYER PASS: P7-D layer2.1.conv%0d, %0d Tiles, %0d readbacks",
                     layer+1,layer_jobs,reads_in_layer[layer]);
        end
        if(starts_seen!=ALL_JOBS || dones_seen!=ALL_JOBS || job!=ALL_JOBS ||
           total_feeds!=ALL_JOBS*SEGMENTS*PAIRS || total_reads!=ALL_JOBS*POSITIONS*LANES ||
           total_pad!=PAD_ELEMENTS)
            $fatal(1,"P7-D block totals mismatch jobs=%0d feeds=%0d reads=%0d pad=%0d",job,total_feeds,total_reads,total_pad);
        if(SMOKE_ONLY)
            $display("PASS: P7-D layer2.1 smoke, %0d Tiles, 256/256 final INT8 outputs correct",job);
        else
            $display("PASS: P7-D layer2.1 full block, %0d Tiles, 100352/100352 final INT8 outputs correct",job);
        if (CHAIN_MODE) chain_done=1;
        else $finish;
    end
    initial begin
        if (CHAIN_MODE) wait (chain_samples==ELEMENTS);
        #2_000_000_000;
        if (!chain_done) $fatal(1,"P7-D global simulation timeout");
    end
endmodule
